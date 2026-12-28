import Foundation

struct Transaction: Codable, Identifiable {
    var id: String
    var revision: String
    var date: String
    var reportMonth: String
    var item: String
    var expense: Double
    var income: Double
    var description: String
    var category: String
    var source: String
    var opening: Bool
    var editable: Bool
    var canEdit: Bool { editable && !opening && ((expense > 0) != (income > 0)) && expense >= 0 && income >= 0 }
}
struct HouseholdEntry: Codable, Identifiable {
    var id: String
    var date: String
    var item: String
    var amount: Double
    var status: String
    var requestId: String
    var paidOn: String
    var revision: String
    var editable: Bool
}
struct Snapshot: Codable {
    var transactions: [Transaction] = []
    var household: [HouseholdEntry] = []
    var categories: [String] = []
    var requestId: String = ""
    var requestedCount: Int = 0
    var serverTime: String = ""
}
struct Mutation: Codable, Identifiable {
    var operationId = UUID().uuidString.lowercased()
    var action: String
    var targetId: String? = nil
    var revision: String? = nil
    var date: String? = nil
    var item: String? = nil
    var amount: Double? = nil
    var kind: String? = nil
    var description: String? = nil
    var category: String? = nil
    var id: String { operationId }
    var isHousehold: Bool { action.hasPrefix("app.household") }
    var isDelete: Bool { action == "app.delete" || action == "app.householdDelete" }
    var effectiveId: String { targetId ?? ((isHousehold ? "h:" : "p:") + operationId) }
    var label: String {
        if let item=item?.trimmingCharacters(in:.whitespacesAndNewlines), !item.isEmpty { return item }
        if isDelete { return isHousehold ? "Delete household expense" : "Delete transaction" }
        return isHousehold ? "Edit household expense" : "Edit transaction"
    }
    var body: [String:Any] {
        var b: [String:Any] = ["action":action,"operationId":operationId]
        b["id"] = targetId; b["revision"] = revision; b["date"] = date; b["item"] = item
        b["amount"] = amount; b["kind"] = kind; b["description"] = description; b["category"] = category
        return b
    }
}
enum SyncErrorKind: String, Equatable {
    case auth
    case network
    case conflict
    case rejected
    case server

    static func classify(_ message: String) -> SyncErrorKind {
        let s = message.lowercased()
        if s.contains("unauthorized") || s.contains("forbidden") || s.contains("api key") ||
            s.contains("invalid key") || s.contains("wrong key") ||
            s.range(of: "\\b40[13]\\b", options: .regularExpression) != nil ||
            s.contains("authentication") || s.contains("access denied") ||
            s.contains("not authorized") || s.contains("permission") {
            return .auth
        }
        if s.contains("conflict") || s.contains("changed or is protected") ||
            s.contains("already used") || s.contains("no longer empty") ||
            s.contains("duplicate transaction id") {
            return .conflict
        }
        if s.contains("protected formula") || s.contains("invalid category") ||
            s.contains("invalid date") || s.contains("invalid transaction") ||
            s.contains("invalid operation id") || s.contains("invalid amount") ||
            s.contains("outside the supported") || s.contains("unknown app action") ||
            s.contains("not confirmed") || s.contains("rejected") ||
            s.contains("unexpected sheet layout") || s.contains("setupexpenseapp") ||
            s.contains("expenses is missing") || s.contains("history is missing") {
            return .rejected
        }
        if s.contains("offline") || s.contains("internet") || s.contains("network") ||
            s.contains("timed out") || s.contains("timeout") || s.contains("connection") ||
            s.contains("connect to") || s.contains("could not reach") ||
            s.contains("dns") || s.contains("host") || s.contains("unreachable") ||
            s.contains("cannot find") || s.contains("resolve the server") {
            return .network
        }
        return .server
    }

    var userHint: String {
        switch self {
        case .auth:
            return "Check your Apps Script URL and API key in Settings."
        case .network:
            return "Changes stay saved on this device and will retry when online."
        case .conflict:
            return "Refresh and review the row in Google Sheets before discarding or re-entering."
        case .rejected:
            return "Review the entry or row formulas in Google Sheets before retrying."
        case .server:
            return "Try syncing again shortly. If it keeps failing, check the Apps Script deployment."
        }
    }
}
struct LocalState: Codable {
    var endpoint: String = ""
    var snapshot: Snapshot = Snapshot()
    var queue: [Mutation] = []
}
struct CategoryTotal: Identifiable {
    let name: String
    let amount: Double
    var id: String { name }
}
struct MonthTotal: Identifiable {
    let month: String
    let income: Double
    let expense: Double
    var id: String { month }
}
struct ItemSuggestion: Identifiable {
    let item: String
    let category: String?
    let count: Int
    let lastDate: String
    var id: String { LedgerMath.normalizedItem(item) }
}
struct SpendingComparison {
    let currentLabel: String
    let previousLabel: String
    let currentExpense: Double
    let previousExpense: Double
    let previousHasActivity: Bool
    let partial: Bool
    let excludedCount: Int
    var delta: Double { LedgerMath.money([currentExpense,-previousExpense]) }
    var percent: Double? { previousHasActivity && previousExpense > 0 ? delta / previousExpense * 100 : nil }
}
struct Payment: Identifiable {
    let id: String
    let date: String
    let amount: Double
    let count: Int
}
enum LedgerMath {
    static func money(_ values: [Double]) -> Double {
        values.reduce(Decimal.zero) { $0 + (Decimal(string:String(format:"%.2f",locale:Locale(identifier:"en_US_POSIX"),$1),locale:Locale(identifier:"en_US_POSIX")) ?? Decimal.zero) }.double
    }
    static func balance(_ rows: [Transaction]) -> Double {
        money(rows.filter{$0.source == "Expenses"}.flatMap{[$0.income,-$0.expense]})
    }
    static func period(_ rows: [Transaction], month: String) -> [Transaction] {
        rows.filter { !$0.opening && $0.reportMonth == month }
    }
    static func categoryName(_ row:Transaction)->String {
        row.category.isEmpty ? "Uncategorized" : row.category
    }
    static func categoryRows(_ rows:[Transaction], name:String)->[Transaction] {
        rows.filter{!$0.opening && $0.expense>0 && categoryName($0)==name}
            .sorted{($0.date,$0.id)>($1.date,$1.id)}
    }
    static func availableCategories(_ rows:[Transaction])->[String] {
        Set(rows.map(categoryName)).sorted {
            let cmp=$0.localizedCaseInsensitiveCompare($1)
            return cmp == .orderedSame ? $0 < $1 : cmp == .orderedAscending
        }
    }
    static func pendingIds(_ queue:[Mutation])->Set<String> {
        Set(queue.map(\.effectiveId))
    }
    static func categories(_ rows: [Transaction]) -> [CategoryTotal] {
        Dictionary(grouping:rows.filter{!$0.opening && $0.expense>0},by:categoryName)
            .map { CategoryTotal(name:$0.key,amount:money($0.value.map(\.expense))) }
            .sorted {$0.amount == $1.amount ? $0.name < $1.name : $0.amount > $1.amount}
    }
    static func normalizedItem(_ item:String)->String {
        item.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ").folding(options:[.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_IN"))
    }
    private struct SuggestionRecord {
        let item:String
        let category:String
        let date:String
    }
    private static func suggestions(_ records:[SuggestionRecord], query:String)->[ItemSuggestion] {
        let q=normalizedItem(query)
        guard q.count>=2 else{return []}
        let groups=Dictionary(grouping:records.filter{
            let name=normalizedItem($0.item)
            return !name.isEmpty && name != q && name.contains(q)
        },by:{normalizedItem($0.item)})
        return Array(groups.values.compactMap{group -> ItemSuggestion? in
            guard let latest=group.sorted(by:{
                if $0.date != $1.date{return $0.date>$1.date}
                return $0.item<$1.item
            }).first else{return nil}
            let categories=Set(group.map{$0.category.trimmingCharacters(in:.whitespacesAndNewlines)}
                .filter{!$0.isEmpty && $0 != "Starting Balance" && $0 != "Uncategorized"})
            return ItemSuggestion(item:latest.item.trimmingCharacters(in:.whitespacesAndNewlines),
                category:categories.count==1 ? categories.first:nil,count:group.count,lastDate:latest.date)
        }.sorted{a,b in
            let ap=normalizedItem(a.item).hasPrefix(q), bp=normalizedItem(b.item).hasPrefix(q)
            if ap != bp{return ap}
            if a.count != b.count{return a.count>b.count}
            if a.lastDate != b.lastDate{return a.lastDate>b.lastDate}
            return a.id<b.id
        }.prefix(4))
    }
    static func itemSuggestions(_ rows:[Transaction],query:String,kind:String)->[ItemSuggestion] {
        suggestions(rows.filter{!$0.opening && (kind=="income" ? $0.income>0 && $0.expense==0 : $0.expense>0 && $0.income==0)}
            .map{SuggestionRecord(item:$0.item,category:$0.category,date:$0.date)},query:query)
    }
    static func householdSuggestions(_ rows:[HouseholdEntry],query:String)->[ItemSuggestion] {
        suggestions(rows.map{SuggestionRecord(item:$0.item,category:"",date:$0.date)},query:query)
    }
    static func spendingComparison(_ rows:[Transaction],month:String,today:String=LedgerDate.today())->SpendingComparison? {
        guard let first=LedgerDate.parse(month+"-01",format:"yyyy-MM-dd"),let now=LedgerDate.parse(today,format:"yyyy-MM-dd"),
              LedgerDate.format(first,format:"yyyy-MM-dd")==month+"-01",LedgerDate.format(now,format:"yyyy-MM-dd")==today,
              month<=String(today.prefix(7)) else{return nil}
        var cal=Calendar(identifier:.gregorian);cal.timeZone=TimeZone(identifier:"Asia/Kolkata")!
        guard let prev=cal.date(byAdding:.month,value:-1,to:first),
              let prevDays=cal.range(of:.day,in:.month,for:prev)?.count else{return nil}
        let previousMonth=LedgerDate.format(prev,format:"yyyy-MM")
        let currentRows=period(rows,month:month), previousRows=period(rows,month:previousMonth)
        let partial=month==String(today.prefix(7))
        let day=min(cal.component(.day,from:now),prevDays)
        func end(_ m:String)->String{m+String(format:"-%02d",day)}
        func comparable(_ rs:[Transaction],_ m:String)->[Transaction] {
            guard partial else{return rs}
            return rs.filter{r in
                guard r.date>=m+"-01",r.date<=end(m),let d=LedgerDate.parse(r.date,format:"yyyy-MM-dd") else{return false}
                return LedgerDate.format(d,format:"yyyy-MM-dd")==r.date
            }
        }
        func unavailable(_ rs:[Transaction],_ m:String)->Int {
            guard partial else{return 0}
            return rs.filter{r in
                guard r.date.hasPrefix(m+"-"),let d=LedgerDate.parse(r.date,format:"yyyy-MM-dd") else{return true}
                return LedgerDate.format(d,format:"yyyy-MM-dd") != r.date
            }.count
        }
        let a=comparable(currentRows,month),b=comparable(previousRows,previousMonth)
        func label(_ m:String)->String {
            guard partial,let d=LedgerDate.parse(end(m),format:"yyyy-MM-dd") else{return LedgerDate.monthLabel(m)}
            return "1–"+LedgerDate.format(d,format:"d MMM yyyy")
        }
        return SpendingComparison(currentLabel:label(month),previousLabel:label(previousMonth),
            currentExpense:money(a.map(\.expense)),previousExpense:money(b.map(\.expense)),
            previousHasActivity:!b.isEmpty,partial:partial,
            excludedCount:unavailable(currentRows,month)+unavailable(previousRows,previousMonth))
    }
    static func months(_ rows:[Transaction], year:String)->[MonthTotal] {
        (1...12).map { i in
            let m = year + String(format:"-%02d",i)
            let rs = period(rows,month:m)
            return MonthTotal(month:m,income:money(rs.map(\.income)),expense:money(rs.map(\.expense)))
        }
    }
    static func payments(_ rows:[HouseholdEntry])->[Payment] {
        Dictionary(grouping:rows.filter{$0.status == "Paid" && !$0.requestId.isEmpty},by:\.requestId)
            .map { Payment(id:$0.key,date:$0.value.map(\.paidOn).max() ?? "",amount:money($0.value.map(\.amount)),count:$0.value.count) }
            .sorted {$0.date > $1.date}
    }
    static func projected(_ state: LocalState) -> Snapshot {
        var s = state.snapshot
        for m in state.queue {
            if m.isHousehold {
                s.household.removeAll{$0.id == m.effectiveId}
                if !m.isDelete, let item=m.item,let date=m.date,let amount=m.amount {
                    s.household.append(HouseholdEntry(id:m.effectiveId,date:date,item:item,amount:amount,status:"Pending",requestId:"",paidOn:"",revision:"",editable:false))
                }
            } else {
                s.transactions.removeAll{$0.id == m.effectiveId}
                if !m.isDelete, let item=m.item,let date=m.date,let amount=m.amount {
                    s.transactions.append(Transaction(id:m.effectiveId,revision:"",date:date,reportMonth:String(date.prefix(7)),item:item,expense:m.kind=="expense" ? amount:0,income:m.kind=="income" ? amount:0,description:m.description ?? "",category:m.category ?? "",source:"Expenses",opening:false,editable:false))
                }
            }
        }
        return s
    }
}
private extension Decimal {
    var double: Double { NSDecimalNumber(decimal:self).doubleValue }
}
enum LedgerDate {
    private static let lock = NSLock()
    private static var formatters: [String: DateFormatter] = [:]
    private static let istTimeZone = TimeZone(identifier: "Asia/Kolkata")!
    private static let isoWithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static func cachedFormatter(_ format: String) -> DateFormatter {
        if let cached = formatters[format] { return cached }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = istTimeZone
        f.dateFormat = format
        formatters[format] = f
        return f
    }
    static func format(_ date: Date, format: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        return cachedFormatter(format).string(from: date)
    }
    static func parse(_ raw: String, format: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return cachedFormatter(format).date(from: raw)
    }
    static func parseISO(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return isoWithFractional.date(from: trimmed) ?? isoBasic.date(from: trimmed)
    }
    static func today() -> String { format(Date(), format: "yyyy-MM-dd") }
    static func month() -> String { String(today().prefix(7)) }
    static func pretty(_ date: String) -> String {
        guard let d = parse(date, format: "yyyy-MM-dd") else { return "Date unavailable" }
        return format(d, format: "dd MMM yyyy")
    }
    static func monthLabel(_ month: String) -> String {
        guard let d = parse(month + "-01", format: "yyyy-MM-dd") else { return month }
        return format(d, format: "MMMM yyyy")
    }
    static func shortMonthLabel(_ month: String) -> String {
        guard let d = parse(month + "-01", format: "yyyy-MM-dd"),
              format(d, format: "yyyy-MM") == month else { return month }
        return format(d, format: "MMM")
    }
    static func lastSynced(_ iso: String, today: String = LedgerDate.today()) -> String? {
        guard let date = parseISO(iso) else { return nil }
        let day = format(date, format: "yyyy-MM-dd")
        let time = format(date, format: "h:mm a")
        if day == today {
            return "Today, \(time)"
        }
        if String(day.prefix(4)) == String(today.prefix(4)) {
            return "\(format(date, format: "d MMM")), \(time)"
        }
        return "\(format(date, format: "d MMM yyyy")), \(time)"
    }
}
private enum CurrencyFormatterCache {
    static let lock = NSLock()
    static let inr: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.locale = Locale(identifier: "en_IN")
        f.currencyCode = "INR"
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = 2
        return f
    }()
}
func inr(_ value: Double) -> String {
    CurrencyFormatterCache.lock.lock()
    defer { CurrencyFormatterCache.lock.unlock() }
    return CurrencyFormatterCache.inr.string(from: NSNumber(value: value)) ?? "₹0"
}
