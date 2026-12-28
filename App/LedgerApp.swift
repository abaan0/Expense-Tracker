import SwiftUI
import Charts
import UIKit

@main struct LedgerApp: App {
    @StateObject private var store=LedgerStore()
    var body:some Scene { WindowGroup { RootView().environmentObject(store).tint(.teal) } }
}
struct RootView:View {
    @EnvironmentObject var store:LedgerStore
    @Environment(\.scenePhase) var phase
    @State private var settings=false
    @State private var editor:EditTarget?
    @State private var month=LedgerDate.month()
    var body:some View {
        TabView {
            NavigationStack {
                Dashboard(month:$month,add:{editor = .personal(nil)},settings:{settings=true})
            }.tabItem{Label("Home",systemImage:"house")}
            NavigationStack {
                TransactionsView(month:$month,edit:{editor = .personal($0)},add:{editor = .personal(nil)})
            }.tabItem{Label("History",systemImage:"list.bullet.rectangle")}
            NavigationStack {
                AnalyticsView(month:$month)
            }.tabItem{Label("Analytics",systemImage:"chart.bar.xaxis")}
            NavigationStack {
                HouseholdView(edit:{editor = .household($0)},add:{editor = .household(nil)},settings:{settings=true})
            }.tabItem{Label("Household",systemImage:"person.2")}
        }
        .sheet(isPresented:$settings){NavigationStack{SettingsView()}}
        .sheet(item:$editor){target in NavigationStack{TransactionEditor(target:target)}}
        .task(id:phase) {
            guard phase == .active else{return}
            while !Task.isCancelled {
                await store.sync()
                do {try await Task.sleep(nanoseconds:60_000_000_000)} catch {break}
            }
        }
    }
}
enum EditTarget:Identifiable {
    case personal(Transaction?)
    case household(HouseholdEntry?)
    var id:String {
        switch self {case .personal(let t):return t?.id ?? "new-personal";case .household(let t):return t?.id ?? "new-household"}
    }
    var household:Bool { if case .household=self{return true};return false }
}
struct MonthNavigation:View {
    @Binding var month:String
    var body:some View {
        HStack {
            Button{shift(-1)}label:{Image(systemName:"chevron.left").frame(width:36,height:36)}.accessibilityLabel("Previous month")
            Spacer()
            Text(LedgerDate.monthLabel(month)).font(.headline)
            Spacer()
            Button{shift(1)}label:{Image(systemName:"chevron.right").frame(width:36,height:36)}.accessibilityLabel("Next month")
                .disabled(month>=LedgerDate.month())
        }.buttonStyle(.borderless)
    }
    func shift(_ n:Int){
        var cal=Calendar(identifier:.gregorian);cal.timeZone=TimeZone(identifier:"Asia/Kolkata")!
        if let d=LedgerDate.parse(month+"-01",format:"yyyy-MM-dd"),let target=cal.date(byAdding:.month,value:n,to:d){month=LedgerDate.format(target,format:"yyyy-MM")}
    }
}
struct Panel<Content:View>:View {
    let content:Content
    init(@ViewBuilder content:()->Content){self.content=content()}
    var body:some View {
        VStack(alignment:.leading,spacing:14){content}
            .padding(18).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:20))
    }
}
struct SyncBadge:View {
    let text:String
    let color:Color
    var body:some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal,7)
            .padding(.vertical,2)
            .background(color.opacity(0.14),in:Capsule())
    }
}
struct SyncIndicator:View {
    @EnvironmentObject var store:LedgerStore
    var openSettings:(()->Void)?=nil
    var body:some View {
        VStack(alignment:.leading,spacing:6){
            HStack(spacing:6){
                if store.syncing {ProgressView().controlSize(.small)}
                else {Image(systemName:store.online ? (store.queued>0 || !store.error.isEmpty ? "clock" : "checkmark.icloud") : "wifi.slash")}
                VStack(alignment:.leading,spacing:2){
                    Text(!store.configured ? "Not connected":store.syncing ? "Syncing…" : store.queued>0 ? "\(store.queued) waiting to sync" : !store.online ? "Offline · cached data" : !store.error.isEmpty ? "Sync needs attention" : store.snapshot.serverTime.isEmpty ? "Waiting for first sync" : "Synced")
                    if store.configured,let lastSynced=LedgerDate.lastSynced(store.snapshot.serverTime) {
                        Text("Last synced: \(lastSynced)").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if store.configured {Button("Refresh"){Task{await store.sync(force:true)}}.disabled(store.syncing || !store.online)}
            }.font(.caption).foregroundStyle(.secondary)
            if !store.error.isEmpty {
                Text(store.error).font(.caption).foregroundStyle(.red)
                if let hint=store.errorKind?.userHint {
                    Text(hint).font(.caption2).foregroundStyle(.secondary)
                }
            }
            if let openSettings,(store.queued>0 || store.errorKind == .auth) {
                Button("Review in Settings",action:openSettings).font(.caption.weight(.semibold))
            }
        }
    }
}
struct Dashboard:View {
    @EnvironmentObject var store:LedgerStore
    @Binding var month:String
    let add:()->Void
    let settings:()->Void
    var rows:[Transaction]{LedgerMath.period(store.snapshot.transactions,month:month)}
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                SyncIndicator(openSettings:settings)
                if !store.configured {
                    Panel {
                        Image(systemName:"link.circle.fill").font(.system(size:38)).foregroundStyle(.teal)
                        Text("Connect your tracker").font(.title2.bold())
                        Text("Link your existing Google Sheets to see your balance and transactions. No data is uploaded to GitHub.").foregroundStyle(.secondary)
                        Button("Connection settings",action:settings).buttonStyle(.borderedProminent)
                    }
                } else {
                    Panel {
                        Text("Current personal balance").font(.subheadline).foregroundStyle(.secondary)
                        Text(inr(LedgerMath.balance(store.snapshot.transactions))).font(.system(size:38,weight:.bold,design:.rounded)).foregroundStyle(.teal).minimumScaleFactor(0.6).lineLimit(1)
                        Text("Across the active Expenses ledger").font(.caption).foregroundStyle(.secondary)
                    }
                    Panel {
                        MonthNavigation(month:$month)
                        HStack {
                            Metric(title:"Income",amount:LedgerMath.money(rows.map(\.income)),color:.teal)
                            Spacer()
                            Metric(title:"Spent",amount:LedgerMath.money(rows.map(\.expense)),color:.primary)
                        }
                        Divider()
                        HStack {
                            Text("Net cash flow").foregroundStyle(.secondary)
                            Spacer()
                            let net=LedgerMath.money(rows.flatMap{[$0.income,-$0.expense]})
                            Text(inr(net)).fontWeight(.semibold).foregroundStyle(net>=0 ? Color.teal : Color.red)
                        }.font(.subheadline)
                    }
                    if let comparison=LedgerMath.spendingComparison(store.snapshot.transactions,month:month) {
                        Panel {SpendingComparisonView(comparison:comparison)}
                    }
                    Panel {
                        Text("Spending by category").font(.headline)
                        CategoryBars(rows:rows,limit:5,month:month)
                    }
                    Panel {
                        HStack{Text("Recent activity").font(.headline);Spacer();Text(LedgerDate.monthLabel(month)).font(.caption).foregroundStyle(.secondary)}
                        let recent=rows.sorted{($0.date,$0.id)>($1.date,$1.id)}.prefix(5)
                        if recent.isEmpty{Text("No transactions in this month.").foregroundStyle(.secondary)}
                        ForEach(Array(recent)){t in TransactionRow(t:t)}
                    }
                }
            }.padding(16)
        }
        .background(Color(uiColor:.systemGroupedBackground))
        .safeAreaInset(edge:.bottom,spacing:0) {
            if store.configured {PinnedAddButton(title:"Add transaction",action:add)}
        }
        .navigationTitle("Overview")
        .toolbar{ToolbarItem(placement:.navigationBarTrailing){Button(action:settings){Image(systemName:"gearshape").accessibilityLabel("Settings")}}}
        .refreshable{await store.sync(force:true)}
    }
}
// Insets reserve scrollable space instead of covering the final row.
private struct PinnedAddButton:View {
    let title:String
    let action:()->Void
    var body:some View {
        Button(action:action) {
            Label(title,systemImage:"plus")
                .font(.headline)
                .frame(maxWidth:.infinity)
                .padding(.vertical,8)
        }
        .buttonStyle(.borderedProminent)
        .padding(.horizontal,16)
        .padding(.vertical,8)
        .frame(maxWidth:.infinity)
        .background(.bar)
    }
}
struct Metric:View {
    let title:String;let amount:Double;let color:Color
    var body: some View {VStack(alignment:.leading,spacing:5){Text(title).font(.caption).foregroundStyle(.secondary);Text(inr(amount)).font(.title2.bold()).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)}}
}
struct TransactionRow:View {
    @EnvironmentObject var store:LedgerStore
    let t:Transaction
    var body:some View {
        HStack(spacing:12) {
            Image(systemName:t.expense>0 && t.income==0 ? "arrow.up.right":"arrow.down.left")
                .font(.system(size:17,weight:.semibold))
                .foregroundStyle(t.income>0 ? Color.teal:Color.secondary)
                .frame(width:40,height:40).background(Color(uiColor:.tertiarySystemFill),in:RoundedRectangle(cornerRadius:12))
            VStack(alignment:.leading,spacing:4){
                Text(t.item.isEmpty ? "Untitled":t.item).font(.subheadline.weight(.medium)).lineLimit(2)
                Text((t.category.isEmpty ? "Uncategorized":t.category)+" · "+LedgerDate.pretty(t.date))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                if t.source=="History" || store.isPending(t.id) {
                    HStack(spacing:6){
                        if t.source=="History" {Text("Archive").font(.caption2).foregroundStyle(.secondary)}
                        if store.isFailedRow(t.id) {SyncBadge(text:"Sync failed",color:.red)}
                        else if store.isPending(t.id) {SyncBadge(text:"Pending sync",color:.orange)}
                    }
                }
            }
            Spacer()
            VStack(alignment:.trailing,spacing:4){
                if t.expense != 0 {Text(inr(-t.expense)).foregroundStyle(.primary)}
                if t.income != 0 {Text(t.income>=0 ? "+"+inr(t.income):inr(t.income)).foregroundStyle(.teal)}
            }.font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}
struct SpendingComparisonView:View {
    let comparison:SpendingComparison
    var body:some View {
        Text("Spending vs previous month").font(.headline)
        HStack(alignment:.top) {
            Metric(title:comparison.currentLabel,amount:comparison.currentExpense,color:.primary)
            Spacer()
            Metric(title:comparison.previousLabel,amount:comparison.previousExpense,color:.secondary)
        }
        Divider()
        if !comparison.previousHasActivity {
            Text("No recorded activity in the previous period.").font(.caption).foregroundStyle(.secondary)
        } else {
            let delta=comparison.delta
            HStack(alignment:.firstTextBaseline) {
                Label(delta==0 ? "No change" : inr(abs(delta))+(delta>0 ? " more spent" : " less spent"),
                      systemImage:delta==0 ? "equal" : delta>0 ? "arrow.up.right" : "arrow.down.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(delta>0 ? Color.red : delta<0 ? Color.teal : Color.secondary)
                Spacer(minLength:8)
                if let percent=comparison.percent {
                    Text(String(format:"%+.1f%%",percent)).font(.subheadline.weight(.semibold)).foregroundStyle(delta>0 ? Color.red : delta<0 ? Color.teal : Color.secondary)
                }
            }
        }
        if comparison.partial {
            Text("Same number of days in both months.").font(.caption).foregroundStyle(.secondary)
        }
        if comparison.excludedCount>0 {
            Text("\(comparison.excludedCount) entries without a reliable date were excluded from this comparison.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
struct CategoryBars:View {
    let rows:[Transaction]
    let limit:Int?
    let month:String
    @State private var selected:CategoryTotal?
    var body:some View {
        let all=LedgerMath.categories(rows)
        let categories=Array(all.prefix(limit ?? all.count))
        let total=LedgerMath.money(all.map(\.amount))
        VStack(alignment:.leading,spacing:14) {
            if categories.isEmpty {Text("No expenses in this period.").font(.subheadline).foregroundStyle(.secondary)}
            ForEach(categories){c in
                Button{selected=c}label:{
                    VStack(alignment:.leading,spacing:6){
                        HStack{
                            Text(c.name).font(.subheadline)
                            Spacer()
                            Text(inr(c.amount)).font(.subheadline.weight(.semibold))
                            Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        GeometryReader{geo in
                            ZStack(alignment:.leading){
                                Capsule().fill(Color(uiColor:.tertiarySystemFill))
                                Capsule().fill(Color.teal).frame(width:geo.size.width*CGFloat(total>0 ? min(max(c.amount/total,0),1):0))
                            }
                        }.frame(height:6)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(c.name+", "+inr(c.amount))
                    .accessibilityHint("Show individual expenses")
            }
        }
        .sheet(item:$selected){category in
            NavigationStack{
                CategoryDetailView(name:category.name,month:month,rows:LedgerMath.categoryRows(rows,name:category.name))
            }
        }
    }
}
private struct CategoryDetailView:View {
    @Environment(\.dismiss) private var dismiss
    let name:String
    let month:String
    let rows:[Transaction]
    var body:some View {
        List {
            Section {
                VStack(alignment:.leading,spacing:6){
                    Text(LedgerDate.monthLabel(month)).font(.subheadline).foregroundStyle(.secondary)
                    Text(inr(LedgerMath.money(rows.map(\.expense)))).font(.largeTitle.bold()).foregroundStyle(.teal)
                    Text("\(rows.count) expenses").font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical,6)
            }
            Section("Transactions") {
                ForEach(rows){t in TransactionRow(t:t)}
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar{ToolbarItem(placement:.confirmationAction){Button("Done"){dismiss()}}}
    }
}
struct TransactionsView:View {
    @EnvironmentObject var store:LedgerStore
    @Binding var month:String
    let edit:(Transaction)->Void
    let add:()->Void
    @State private var search=""
    @State private var all=false
    @State private var filter="All"
    @State private var categoryFilter=""
    @State private var detail:Transaction?
    var availableCategories:[String]{
        let scoped=store.snapshot.transactions.filter{all || $0.reportMonth==month}
        var list=LedgerMath.availableCategories(scoped)
        if !categoryFilter.isEmpty && !list.contains(categoryFilter) {
            list.append(categoryFilter)
            list.sort {
                let cmp=$0.localizedCaseInsensitiveCompare($1)
                return cmp == .orderedSame ? $0 < $1 : cmp == .orderedAscending
            }
        }
        return list
    }
    var hasActiveFilters:Bool { all || filter != "All" || !categoryFilter.isEmpty || !search.isEmpty }
    var filtered:[Transaction]{
        store.snapshot.transactions.filter{t in
            (all || t.reportMonth==month) &&
            (filter=="All" || filter=="Expenses" && t.expense>0 || filter=="Income" && t.income>0) &&
            (categoryFilter.isEmpty || LedgerMath.categoryName(t)==categoryFilter) &&
            (search.isEmpty || [t.item,t.category,t.description].contains{ $0.localizedCaseInsensitiveContains(search) })
        }.sorted {($0.date,$0.id)>($1.date,$1.id)}
    }
    var body:some View {
        List {
            Section {
                Toggle("All dates (including archive)",isOn:$all)
                if !all{MonthNavigation(month:$month)}
                Picker("Type",selection:$filter){ForEach(["All","Expenses","Income"],id:\.self){Text($0)}}.pickerStyle(.segmented)
                Picker("Category",selection:$categoryFilter){
                    Text("All categories").tag("")
                    ForEach(availableCategories,id:\.self){c in Text(c).tag(c)}
                }.pickerStyle(.menu)
                if hasActiveFilters {
                    Button("Reset filters"){all=false;filter="All";categoryFilter="";search=""}
                }
            }
            Section("\(filtered.count) transactions") {
                if filtered.isEmpty{Text("No matching transactions.").foregroundStyle(.secondary)}
                ForEach(filtered){t in
                    Button{if t.canEdit{edit(t)}else{detail=t}}label:{TransactionRow(t:t)}.buttonStyle(.plain)
                }
            }
        }
        .navigationTitle("Transactions")
        .searchable(text:$search,prompt:"Find an item or category")
        .toolbar{ToolbarItem(placement:.navigationBarTrailing){Button(action:add){Image(systemName:"plus")}.accessibilityLabel("Add transaction").disabled(!store.configured)}}
        .refreshable{await store.sync(force:true)}
        .sheet(item:$detail){t in
            NavigationStack{
                List{
                    Section("Transaction"){
                        LabeledContent("Item",value:t.item)
                        LabeledContent("Date",value:LedgerDate.pretty(t.date))
                        LabeledContent("Expense",value:inr(t.expense))
                        LabeledContent("Income",value:inr(t.income))
                        LabeledContent("Category",value:t.category)
                        LabeledContent("Description",value:t.description)
                        LabeledContent("Source",value:t.source)
                        if store.isFailedRow(t.id) {
                            LabeledContent("Sync"){SyncBadge(text:"Sync failed",color:.red)}
                        } else if store.isPending(t.id) {
                            LabeledContent("Sync"){SyncBadge(text:"Pending sync",color:.orange)}
                        }
                    }
                    Text("Archived, opening-balance, unusual, or unsynced entries are protected from changes.").font(.footnote).foregroundStyle(.secondary)
                }
                .navigationTitle("Details")
                .toolbar{ToolbarItem(placement:.confirmationAction){Button("Done"){detail=nil}}}
            }
        }
    }
}
struct AnalyticsView:View {
    @EnvironmentObject var store:LedgerStore
    @Binding var month:String
    var rows:[Transaction]{LedgerMath.period(store.snapshot.transactions,month:month)}
    var body:some View {
        ScrollView {
            VStack(spacing:16){
                Panel {
                    MonthNavigation(month:$month)
                    HStack{Metric(title:"Income",amount:LedgerMath.money(rows.map(\.income)),color:.teal);Spacer();Metric(title:"Spent",amount:LedgerMath.money(rows.map(\.expense)),color:.primary)}
                    Text("\(rows.count) transactions").foregroundStyle(.secondary).font(.caption)
                }
                Panel {
                    Text("Income vs spending · "+String(month.prefix(4))).font(.headline)
                    Chart(LedgerMath.months(store.snapshot.transactions,year:String(month.prefix(4)))) {m in
                        BarMark(x:.value("Month",LedgerDate.shortMonthLabel(m.month)),y:.value("Amount",m.income)).foregroundStyle(by:.value("Type","Income")).position(by:.value("Type","Income"))
                        BarMark(x:.value("Month",LedgerDate.shortMonthLabel(m.month)),y:.value("Amount",m.expense)).foregroundStyle(by:.value("Type","Spent")).position(by:.value("Type","Spent"))
                    }
                    .chartForegroundStyleScale(["Income":Color.teal,"Spent":Color.orange])
                    .chartXAxis{AxisMarks(values:.automatic){_ in AxisValueLabel().font(.caption2)}}
                    .frame(height:220)
                    Text("Opening balances and historical carryovers excluded. Older months may be incomplete.").font(.caption).foregroundStyle(.secondary)
                }
                if let comparison=LedgerMath.spendingComparison(store.snapshot.transactions,month:month) {
                    Panel {SpendingComparisonView(comparison:comparison)}
                }
                Panel {Text("Categories").font(.headline);CategoryBars(rows:rows,limit:nil,month:month)}
                let missing=store.snapshot.transactions.filter{!$0.opening && $0.reportMonth.isEmpty}.count
                if missing>0{Text("\(missing) transactions have no reporting month. Find them in All dates; they are excluded from monthly charts.").font(.caption).foregroundStyle(.secondary)}
            }.padding(16)
        }.background(Color(uiColor:.systemGroupedBackground)).navigationTitle("Analytics").refreshable{await store.sync(force:true)}
    }
}
struct HouseholdView:View {
    @EnvironmentObject var store:LedgerStore
    let edit:(HouseholdEntry)->Void
    let add:()->Void
    let settings:()->Void
    @State private var showPaid=false
    @State private var confirm=false
    @State private var selectedRequest=""
    @State private var selectedAmount=""
    @State private var message=""
    var entries:[HouseholdEntry]{store.snapshot.household}
    var unpaid:[HouseholdEntry]{entries.filter{$0.status != "Paid"}.sorted{$0.date>$1.date}}
    var requested:[HouseholdEntry]{entries.filter{$0.status=="Requested" && $0.requestId==store.snapshot.requestId}}
    var canRequest:Bool{store.configured && store.online && !store.syncing && store.queued==0}
    var body:some View {
        List {
            Section {
                VStack(alignment:.leading,spacing:8){
                    Text("Pending reimbursement").font(.subheadline).foregroundStyle(.secondary)
                    Text(inr(LedgerMath.money(unpaid.map(\.amount)))).font(.system(size:36,weight:.bold,design:.rounded)).foregroundStyle(.teal)
                    HStack{Text("\(unpaid.count) unpaid expenses");Spacer();Text("Requested: "+inr(LedgerMath.money(requested.map(\.amount))))}.font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical,12)
                Button {
                    Task {
                        if let result=await store.householdAction("household.summary") {
                            if let text=result.summary{UIPasteboard.general.string=text;message="WhatsApp summary copied. Paste it in WhatsApp."}
                            else{message=result.message ?? "No unpaid expenses."}
                        }
                    }
                } label:{Label("Copy WhatsApp summary",systemImage:"doc.on.doc")}.disabled(!canRequest || unpaid.isEmpty)
                Button {
                    selectedRequest=store.snapshot.requestId
                    selectedAmount=inr(LedgerMath.money(requested.map(\.amount)))
                    confirm=true
                } label:{Label("Mark requested amount as paid",systemImage:"checkmark.circle")}.disabled(!canRequest || store.snapshot.requestId.isEmpty || requested.isEmpty)
                if !message.isEmpty{Text(message).font(.footnote).foregroundStyle(.secondary)}
                if !canRequest{Text("Sync before creating or settling a payment request.").font(.caption).foregroundStyle(.secondary)}
            }
            Section("Unpaid expenses"){
                if unpaid.isEmpty{Text("Nothing pending.").foregroundStyle(.secondary)}
                ForEach(unpaid){h in
                    Button {edit(h)} label:{HouseholdRow(h:h)}.buttonStyle(.plain).disabled(!h.editable)
                }
            }
            Section("Payment history"){
                let payments=LedgerMath.payments(entries)
                if payments.isEmpty{Text("No payments yet.").foregroundStyle(.secondary)}
                ForEach(payments){p in
                    HStack{
                        VStack(alignment:.leading){Text(LedgerDate.pretty(p.date));Text("\(p.count) expenses").font(.caption).foregroundStyle(.secondary)}
                        Spacer();Text(inr(p.amount)).fontWeight(.semibold).foregroundStyle(.teal)
                    }
                }
                Toggle("Show individual paid expenses",isOn:$showPaid)
                if showPaid {ForEach(entries.filter{$0.status=="Paid"}.sorted{$0.date>$1.date}){HouseholdRow(h:$0)}}
            }
            Section{SyncIndicator(openSettings:settings)}
        }
        .safeAreaInset(edge:.bottom,spacing:0) {
            if store.configured {PinnedAddButton(title:"Add household expense",action:add)}
        }
        .navigationTitle("Household")
        .refreshable{await store.sync(force:true)}
        .alert("Mark \(selectedAmount) as paid?",isPresented:$confirm){
            Button("Cancel",role:.cancel){}
            Button("Confirm payment"){Task{if let result=await store.householdAction("household.settle",requestID:selectedRequest){message=result.message ?? "Payment confirmed"}}}
        }message:{Text("Only the confirmed request is settled. New expenses remain pending.")}
    }
}
struct HouseholdRow:View {
    @EnvironmentObject var store:LedgerStore
    let h:HouseholdEntry
    var body:some View{
        HStack{
            VStack(alignment:.leading,spacing:5){
                Text(h.item).font(.subheadline.weight(.medium))
                Text(LedgerDate.pretty(h.date)+" · "+h.status).font(.caption).foregroundStyle(.secondary)
                if store.isFailedRow(h.id) {SyncBadge(text:"Sync failed",color:.red)}
                else if store.isPending(h.id) {SyncBadge(text:"Pending sync",color:.orange)}
            }
            Spacer();Text(inr(h.amount)).font(.subheadline.weight(.semibold))
        }
    }
}
