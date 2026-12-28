import Foundation
import SwiftUI
import Security
import Network

enum LedgerError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case .invalid(let s)=self {return s}; return nil }
}
struct APIEnvelope: Decodable {
    let ok: Bool
    let message: String?
    let transactions: [Transaction]?
    let household: [HouseholdEntry]?
    let categories: [String]?
    let requestId: String?
    let requestedCount: Int?
    let serverTime: String?
    let summary: String?
    let request_id: String?
    let requested_total: String?
    var snapshot: Snapshot? {
        guard let transactions,let household,let categories,let requestId,let requestedCount,let serverTime else{return nil}
        return Snapshot(transactions:transactions,household:household,categories:categories,requestId:requestId,requestedCount:requestedCount,serverTime:serverTime)
    }
}
enum Secret {
    static let service="com.abaan.ledger.api"
    static var query:[String:Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:"key"] }
    static func read()->String {
        var q=query; q[kSecReturnData as String]=true; q[kSecMatchLimit as String]=kSecMatchLimitOne
        var r:CFTypeRef?; guard SecItemCopyMatching(q as CFDictionary,&r)==errSecSuccess,let data=r as? Data else{return ""}
        return String(data:data,encoding:.utf8) ?? ""
    }
    static func save(_ value:String)throws {
        let data=Data(value.utf8)
        let result=SecItemUpdate(query as CFDictionary,[kSecValueData as String:data] as CFDictionary)
        if result==errSecItemNotFound {
            var q=query; q[kSecValueData as String]=data; q[kSecAttrAccessible as String]=kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(q as CFDictionary,nil)==errSecSuccess else {throw LedgerError.invalid("Could not save key in Keychain. Check LiveContainer configuration.")}
        } else if result != errSecSuccess {throw LedgerError.invalid("Keychain update failed.")}
    }
    static func delete() throws {
        let result=SecItemDelete(query as CFDictionary)
        guard result==errSecSuccess || result==errSecItemNotFound else {
            throw LedgerError.invalid("Keychain deletion failed.")
        }
    }
}
private struct RequestFailure: LocalizedError {
    let message: String
    let kind: SyncErrorKind
    let transient: Bool
    var errorDescription: String? { message }
}
@MainActor final class LedgerStore: ObservableObject {
    @Published private(set) var state=LocalState()
    @Published private(set) var syncing=false
    @Published private(set) var online=true
    @Published var notice=""
    @Published var error=""
    @Published private(set) var errorKind:SyncErrorKind?=nil
    @Published private(set) var failedOperationId:String?=nil
    @Published var storageFailed=false
    private let monitor=NWPathMonitor()
    private let session:URLSession
    private let file:URL
    private var key=Secret.read()
    private var previousOnline:Bool?
    private var lastEmptySyncAt:Date?
    var snapshot:Snapshot { LedgerMath.projected(state) }
    var configured:Bool { !state.endpoint.isEmpty && !key.isEmpty }
    var endpoint:String { state.endpoint }
    var queued:Int { state.queue.count }
    var pendingIds:Set<String> { LedgerMath.pendingIds(state.queue) }
    func isPending(_ id:String)->Bool { pendingIds.contains(id) }
    func isFailedRow(_ id:String)->Bool {
        guard let failedOperationId else{return false}
        return state.queue.contains{$0.id==failedOperationId && $0.effectiveId==id}
    }
    init() {
        let config=URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest=35
        config.timeoutIntervalForResource=45
        config.waitsForConnectivity=false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session=URLSession(configuration:config)
        let dir=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first!.appendingPathComponent("Ledger",isDirectory:true)
        file=dir.appendingPathComponent("ledger.json")
        do {
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            if FileManager.default.fileExists(atPath:file.path) { state=try JSONDecoder().decode(LocalState.self,from:Data(contentsOf:file)) }
        } catch { storageFailed=true; self.error="Local cache could not be opened. No data was overwritten." }
        monitor.pathUpdateHandler={ [weak self] path in
            let available=path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else{return}
                let previous=self.previousOnline
                self.previousOnline=available
                self.online=available
                if previous==false && available { await self.sync() }
            }
        }
        monitor.start(queue:DispatchQueue(label:"LedgerNetwork"))
    }
    deinit {
        monitor.cancel()
        session.invalidateAndCancel()
    }
    private func setError(_ message:String,kind:SyncErrorKind?=nil,operationId:String?=nil) {
        error=message
        errorKind=message.isEmpty ? nil : (kind ?? SyncErrorKind.classify(message))
        failedOperationId=message.isEmpty ? nil : operationId
    }
    private func clearError() {
        error=""
        errorKind=nil
        failedOperationId=nil
    }
    private func persist(_ next:LocalState)throws {
        guard !storageFailed else {throw LedgerError.invalid("Local storage is unavailable.")}
        let data=try JSONEncoder().encode(next)
        try data.write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        state=next
    }
    func connect(url:String,apiKey:String) async {
        guard !syncing else{return}
        let candidate=url.trimmingCharacters(in:.whitespacesAndNewlines)
        let secret=apiKey.trimmingCharacters(in:.whitespacesAndNewlines)
        guard Self.validURL(candidate), secret.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else {
            setError("Enter the script.google.com /exec URL and your existing 64-character API key.");return
        }
        guard !storageFailed else {
            setError("Local storage is unavailable. No changes were saved.");return
        }
        guard state.queue.isEmpty || candidate==state.endpoint else {
            setError("Sync or review all queued operations before changing the connection URL.");return
        }
        syncing=true
        var resumeQueue=false
        defer {
            syncing=false
            if resumeQueue {Task {await self.sync(force:true)}}
        }
        let previousKey=key
        do {
            let response=try await self.request(["action":"app.snapshot"],endpoint:candidate,key:secret,idempotent:true)
            guard let snap=response.snapshot else{throw RequestFailure(message:"Expected app snapshot. Check the Apps Script deployment.",kind:.server,transient:false)}
            // The network await allows a new local entry to be saved. Never move
            // pending entries to a different deployment or drop them on reconnect.
            guard state.queue.isEmpty || candidate==state.endpoint else {
                throw LedgerError.invalid("New operations are waiting to sync. Finish syncing before changing the connection URL.")
            }
            guard !storageFailed else {throw LedgerError.invalid("Local storage is unavailable. No changes were saved.")}
            try Secret.save(secret)
            var next=candidate==state.endpoint ? state : LocalState()
            next.endpoint=candidate; next.snapshot=snap
            do {
                try persist(next)
            } catch {
                let persistError=error
                do {
                    if previousKey.isEmpty {try Secret.delete()}
                    else {try Secret.save(previousKey)}
                } catch {
                    storageFailed=true
                    throw LedgerError.invalid("Could not save the connection or restore the previous key. Queued data was kept. Reopen Ledger and reconnect before entering more transactions.")
                }
                throw persistError
            }
            key=secret
            lastEmptySyncAt=next.queue.isEmpty ? Date() : nil
            resumeQueue = !next.queue.isEmpty
            notice="Connected"
            clearError()
        } catch {
            let kind=(error as? RequestFailure)?.kind
            setError(error.localizedDescription,kind:kind)
        }
    }
    static func validURL(_ raw:String)->Bool {
        guard let u=URLComponents(string:raw),u.scheme=="https",u.host=="script.google.com",u.user==nil,u.password==nil,u.port==nil,u.query==nil,u.fragment==nil else{return false}
        return u.path.hasPrefix("/macros/s/") && u.path.hasSuffix("/exec")
    }
    private static func mapURLError(_ err:URLError)->RequestFailure {
        switch err.code {
        case .notConnectedToInternet,.dataNotAllowed:
            return RequestFailure(message:"No internet connection. Changes stay saved on this device.",kind:.network,transient:false)
        case .networkConnectionLost:
            return RequestFailure(message:"Network connection was lost during sync.",kind:.network,transient:true)
        case .timedOut:
            return RequestFailure(message:"Request timed out. The server may be busy or slow.",kind:.network,transient:true)
        case .cannotConnectToHost:
            return RequestFailure(message:"Could not connect to the server.",kind:.network,transient:true)
        case .dnsLookupFailed:
            return RequestFailure(message:"Could not resolve the server address (DNS lookup failed).",kind:.network,transient:true)
        case .cannotFindHost:
            return RequestFailure(message:"Could not find the server host.",kind:.network,transient:false)
        case .secureConnectionFailed,.serverCertificateUntrusted,.serverCertificateHasBadDate,.serverCertificateHasUnknownRoot,.serverCertificateNotYetValid:
            return RequestFailure(message:"Secure connection to Google failed.",kind:.network,transient:false)
        case .cancelled:
            return RequestFailure(message:"Request was cancelled.",kind:.network,transient:false)
        default:
            return RequestFailure(message:"Network error: \(err.localizedDescription)",kind:.network,transient:false)
        }
    }
    private static func mapHTTPStatus(_ code:Int)->RequestFailure {
        switch code {
        case 401:
            return RequestFailure(message:"Authentication failed (HTTP 401). Check your API key in Settings.",kind:.auth,transient:false)
        case 403:
            return RequestFailure(message:"Access denied (HTTP 403). Check your Apps Script deployment and API key.",kind:.auth,transient:false)
        case 429:
            return RequestFailure(message:"Too many requests (HTTP 429). Wait a moment and try again.",kind:.server,transient:true)
        case 502,503,504:
            return RequestFailure(message:"Server temporarily unavailable (HTTP \(code)). Try again shortly.",kind:.server,transient:true)
        case 500...599:
            return RequestFailure(message:"Server error (HTTP \(code)). Try again shortly.",kind:.server,transient:false)
        default:
            return RequestFailure(message:"Server request failed (HTTP \(code)).",kind:.server,transient:false)
        }
    }
    private func performRequest(_ body:[String:Any],endpoint:String,key:String)async throws->APIEnvelope {
        guard Self.validURL(endpoint),let url=URL(string:endpoint)else{throw RequestFailure(message:"Invalid endpoint.",kind:.rejected,transient:false)}
        var payload=body; payload["api_key"]=key
        var req=URLRequest(url:url); req.httpMethod="POST"; req.timeoutInterval=35
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.httpBody=try JSONSerialization.data(withJSONObject:payload)
        let data:Data
        let res:URLResponse
        do {
            (data,res)=try await session.data(for:req)
        } catch let urlError as URLError {
            throw Self.mapURLError(urlError)
        }
        guard let http=res as? HTTPURLResponse else {
            throw RequestFailure(message:"Server request failed.",kind:.server,transient:false)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.mapHTTPStatus(http.statusCode)
        }
        let parsed:APIEnvelope
        do {parsed=try JSONDecoder().decode(APIEnvelope.self,from:data)}
        catch {throw RequestFailure(message:"Unexpected server response. Verify the app API was installed and redeployed.",kind:.server,transient:false)}
        guard parsed.ok else {
            let msg=parsed.message ?? "Operation not confirmed."
            throw RequestFailure(message:msg,kind:SyncErrorKind.classify(msg),transient:false)
        }
        return parsed
    }
    private func request(_ body:[String:Any],endpoint:String,key:String,idempotent:Bool)async throws->APIEnvelope {
        let attempts=idempotent ? 2 : 1
        var lastError:Error?
        for attempt in 1...attempts {
            do {
                return try await performRequest(body,endpoint:endpoint,key:key)
            } catch let failure as RequestFailure where failure.transient && attempt<attempts {
                lastError=failure
                try await Task.sleep(nanoseconds:800_000_000)
            } catch {
                throw error
            }
        }
        throw lastError ?? RequestFailure(message:"Server request failed.",kind:.server,transient:false)
    }
    func enqueue(_ op:Mutation)->Bool {
        guard configured else{setError("Connect your Google Sheet first.");return false}
        do {
            var next=state; next.queue.append(op); try persist(next)
            notice=online ? "Saved on device · syncing" : "Saved offline"
            Task {await sync(force:true)}; return true
        } catch {setError(error.localizedDescription);return false}
    }
    func sync(force:Bool=false)async {
        guard configured,online,!syncing,!storageFailed else{return}
        if !force {
            if let kind=errorKind, kind == .conflict || kind == .rejected || kind == .auth {return}
            if state.queue.isEmpty, let last=lastEmptySyncAt, Date().timeIntervalSince(last)<15 {return}
        }
        syncing=true
        var resumeQueue=false
        defer {
            syncing=false
            if resumeQueue {Task {await self.sync(force:true)}}
        }
        var acknowledgedIds:Set<String>=[]
        var currentOperation:Mutation?
        do {
            let pending=state.queue
            for operation in pending {
                currentOperation=operation
                _=try await request(operation.body,endpoint:state.endpoint,key:key,idempotent:true)
                acknowledgedIds.insert(operation.id)
            }
            currentOperation=nil
            let result=try await request(["action":"app.snapshot"],endpoint:state.endpoint,key:key,idempotent:true)
            guard let snap=result.snapshot else{throw RequestFailure(message:"Missing snapshot.",kind:.server,transient:false)}
            var next=state; next.snapshot=snap
            // Remove only acknowledged operations; additions made while awaiting remain queued.
            next.queue.removeAll{acknowledgedIds.contains($0.id)}
            try persist(next)
            lastEmptySyncAt=next.queue.isEmpty ? Date() : nil
            resumeQueue = !next.queue.isEmpty
            clearError(); notice=resumeQueue ? "Saved on device · syncing" : "Up to date"
        } catch {
            let rawMessage=error.localizedDescription
            let kind=(error as? RequestFailure)?.kind ?? SyncErrorKind.classify(rawMessage)
            let failingOp=currentOperation
            let displayMessage=failingOp.map{"\($0.label): \(rawMessage)"} ?? rawMessage
            if !acknowledgedIds.isEmpty || kind == .conflict {
                if let result=try? await request(["action":"app.snapshot"],endpoint:state.endpoint,key:key,idempotent:true),
                   let snap=result.snapshot {
                    var next=state; next.snapshot=snap
                    next.queue.removeAll{acknowledgedIds.contains($0.id)}
                    try? persist(next)
                }
            }
            setError(displayMessage,kind:kind,operationId:failingOp?.id)
        }
    }
    func discard(_ id:String) {
        guard !syncing else{return}
        do {
            var next=state;next.queue.removeAll{$0.id==id};try persist(next)
            if failedOperationId==id {clearError()}
            Task{await sync(force:true)}
        } catch {setError(error.localizedDescription)}
    }
    func householdAction(_ action:String,requestID:String?=nil) async ->APIEnvelope? {
        guard configured,online,!syncing,state.queue.isEmpty else{setError("Connect and sync pending changes first.");return nil}
        syncing=true;defer{syncing=false}
        do {
            var b:[String:Any]=["action":action];b["request_id"]=requestID
            // Legacy household actions have no operationId receipt; never auto-retry them.
            let result=try await request(b,endpoint:state.endpoint,key:key,idempotent:false)
            // The operation can succeed even if refreshing fails. Do not report it unsaved.
            do {
                let updated=try await request(["action":"app.snapshot"],endpoint:state.endpoint,key:key,idempotent:true)
                if let snap=updated.snapshot {
                    var next=state;next.snapshot=snap;try persist(next)
                    lastEmptySyncAt=Date()
                } else {throw RequestFailure(message:"Refresh returned no snapshot.",kind:.server,transient:false)}
                clearError()
            } catch {setError("Operation confirmed, but refresh failed. Refresh before making another payment.",kind:(error as? RequestFailure)?.kind)}
            notice=result.message ?? "Done";return result
        } catch {setError(error.localizedDescription,kind:(error as? RequestFailure)?.kind);return nil}
    }
}
