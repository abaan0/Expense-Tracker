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
    var body: [String:Any] {
        var b: [String:Any] = ["action":action,"operationId":operationId]
        b["id"] = targetId; b["revision"] = revision; b["date"] = date; b["item"] = item
        b["amount"] = amount; b["kind"] = kind; b["description"] = description; b["category"] = category
        return b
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
    static func categories(_ rows: [Transaction]) -> [CategoryTotal] {
        Dictionary(grouping:rows.filter{$0.expense>0},by:{$0.category.isEmpty ? "Uncategorized":$0.category})
            .map { CategoryTotal(name:$0.key,amount:money($0.value.map(\.expense))) }
            .sorted {$0.amount == $1.amount ? $0.name < $1.name : $0.amount > $1.amount}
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
    static func formatter(_ format:String)->DateFormatter {
        let f=DateFormatter(); f.locale=Locale(identifier:"en_US_POSIX"); f.calendar=Calendar(identifier:.gregorian)
        f.timeZone=TimeZone(identifier:"Asia/Kolkata"); f.dateFormat=format; return f
    }
    static func today()->String { formatter("yyyy-MM-dd").string(from:Date()) }
    static func month()->String { String(today().prefix(7)) }
    static func pretty(_ date:String)->String {
        guard let d=formatter("yyyy-MM-dd").date(from:date) else {return "Date unavailable"}
        return formatter("dd MMM yyyy").string(from:d)
    }
    static func monthLabel(_ month:String)->String {
        guard let d=formatter("yyyy-MM-dd").date(from:month+"-01") else {return month}
        return formatter("MMMM yyyy").string(from:d)
    }
}
func inr(_ value:Double)->String {
    let f=NumberFormatter(); f.numberStyle = .currency; f.locale=Locale(identifier:"en_IN"); f.currencyCode="INR"
    f.minimumFractionDigits=0; f.maximumFractionDigits=2
    return f.string(from:NSNumber(value:value)) ?? "₹0"
}
