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
}
@MainActor final class LedgerStore: ObservableObject {
    @Published private(set) var state=LocalState()
    @Published private(set) var syncing=false
    @Published private(set) var online=true
    @Published var notice=""
    @Published var error=""
    @Published var storageFailed=false
    private let monitor=NWPathMonitor()
    private let file:URL
    private var key=Secret.read()
    var snapshot:Snapshot { LedgerMath.projected(state) }
    var configured:Bool { !state.endpoint.isEmpty && !key.isEmpty }
    var endpoint:String { state.endpoint }
    var queued:Int { state.queue.count }
    init() {
        let dir=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first!.appendingPathComponent("Ledger",isDirectory:true)
        file=dir.appendingPathComponent("ledger.json")
        do {
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            if FileManager.default.fileExists(atPath:file.path) { state=try JSONDecoder().decode(LocalState.self,from:Data(contentsOf:file)) }
        } catch { storageFailed=true; self.error="Local cache could not be opened. No data was overwritten." }
        monitor.pathUpdateHandler={ [weak self] path in
            let available=path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else{return}; self.online=available
                if available { await self.sync() }
            }
        }
        monitor.start(queue:DispatchQueue(label:"LedgerNetwork"))
    }
    deinit { monitor.cancel() }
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
            error="Enter the script.google.com /exec URL and your existing 64-character API key.";return
        }
        guard state.queue.isEmpty else {error="Sync or review all queued operations before changing the connection.";return}
        syncing=true; defer{syncing=false}
        do {
            let response=try await self.request(["action":"app.snapshot"],endpoint:candidate,key:secret)
            guard let snap=response.snapshot else{throw LedgerError.invalid("Expected app snapshot. Check the Apps Script deployment.")}
            try Secret.save(secret)
            var next=LocalState(); next.endpoint=candidate; next.snapshot=snap
            try persist(next); key=secret; notice="Connected"; error=""
        } catch {self.error=error.localizedDescription}
    }
    static func validURL(_ raw:String)->Bool {
        guard let u=URLComponents(string:raw),u.scheme=="https",u.host=="script.google.com",u.user==nil,u.password==nil,u.port==nil,u.query==nil,u.fragment==nil else{return false}
        return u.path.hasPrefix("/macros/s/") && u.path.hasSuffix("/exec")
    }
    private func request(_ body:[String:Any],endpoint:String,key:String)async throws->APIEnvelope {
        guard Self.validURL(endpoint),let url=URL(string:endpoint)else{throw LedgerError.invalid("Invalid endpoint.")}
        var payload=body; payload["api_key"]=key
        var req=URLRequest(url:url); req.httpMethod="POST"; req.timeoutInterval=35
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.httpBody=try JSONSerialization.data(withJSONObject:payload)
        let (data,res)=try await URLSession.shared.data(for:req)
        guard let http=res as? HTTPURLResponse,(200..<300).contains(http.statusCode) else{throw LedgerError.invalid("Server request failed.")}
        let parsed:APIEnvelope
        do {parsed=try JSONDecoder().decode(APIEnvelope.self,from:data)}
        catch {throw LedgerError.invalid("Unexpected server response. Verify the app API was installed and redeployed.")}
        guard parsed.ok else{throw LedgerError.invalid(parsed.message ?? "Operation not confirmed.")}
        return parsed
    }
    func enqueue(_ op:Mutation)->Bool {
        guard configured else{error="Connect your Google Sheet first.";return false}
        do {
            var next=state; next.queue.append(op); try persist(next)
            notice=online ? "Saved on device · syncing" : "Saved offline"
            Task {await sync()}; return true
        } catch {self.error=error.localizedDescription;return false}
    }
    func sync()async {
        guard configured,online,!syncing,!storageFailed else{return}
        syncing=true;defer{syncing=false}
        do {
            while let operation=state.queue.first {
                _=try await request(operation.body,endpoint:state.endpoint,key:key)
                let result=try await request(["action":"app.snapshot"],endpoint:state.endpoint,key:key)
                guard let snap=result.snapshot else{throw LedgerError.invalid("Could not refresh after write. Safe to retry.")}
                var next=state; next.snapshot=snap
                // Remove only the successfully acknowledged operation; additions made while awaiting remain queued.
                next.queue.removeAll{$0.id==operation.id}; try persist(next)
            }
            let result=try await request(["action":"app.snapshot"],endpoint:state.endpoint,key:key)
            guard let snap=result.snapshot else{throw LedgerError.invalid("Missing snapshot.")}
            var next=state;next.snapshot=snap;try persist(next)
            error=""; notice="Up to date"
        } catch {self.error=error.localizedDescription}
    }
    func discard(_ id:String) {
        guard !syncing else{return}
        do {var next=state;next.queue.removeAll{$0.id==id};try persist(next);Task{await sync()}}
        catch {self.error=error.localizedDescription}
    }
    func householdAction(_ action:String,requestID:String?=nil) async ->APIEnvelope? {
        guard configured,online,!syncing,state.queue.isEmpty else{error="Connect and sync pending changes first.";return nil}
        syncing=true;defer{syncing=false}
        do {
            var b:[String:Any]=["action":action];b["request_id"]=requestID
            let result=try await request(b,endpoint:state.endpoint,key:key)
            // The operation can succeed even if refreshing fails. Do not report it unsaved.
            do {
                let updated=try await request(["action":"app.snapshot"],endpoint:state.endpoint,key:key)
                if let snap=updated.snapshot {var next=state;next.snapshot=snap;try persist(next)}
                else {throw LedgerError.invalid("Refresh returned no snapshot.")}
                self.error=""
            } catch {self.error="Operation confirmed, but refresh failed. Refresh before making another payment."}
            notice=result.message ?? "Done";return result
        } catch {self.error=error.localizedDescription;return nil}
    }
}
