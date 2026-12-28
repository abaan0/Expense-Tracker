import SwiftUI

struct TransactionEditor:View {
    @EnvironmentObject var store:LedgerStore
    @Environment(\.dismiss) var dismiss
    let target:EditTarget
    @State private var date:Date
    @State private var item:String
    @State private var amount:String
    @FocusState private var amountFocused:Bool
    @FocusState private var itemFocused:Bool
    @State private var suggestedItem:String?
    @State private var suggestedCategory:String?
    @State private var kind:String
    @State private var category:String
    @State private var description:String
    @State private var confirmDelete=false
    @State private var validation=""
    init(target:EditTarget) {
        self.target=target
        var d="", i="", a=0.0, k="expense", c="", desc=""
        switch target {
        case .personal(let t):
            if let t {d=t.date;i=t.item;k=t.income>0 ? "income":"expense";a=t.income>0 ? t.income:t.expense;c=t.category;desc=t.description}
        case .household(let h):
            if let h {d=h.date;i=h.item;a=h.amount}
        }
        _date=State(initialValue:LedgerDate.parse(d,format:"yyyy-MM-dd") ?? Date())
        _item=State(initialValue:i);_amount=State(initialValue:a>0 ? String(format:"%.2f",locale:Locale(identifier:"en_US_POSIX"),a):"")
        _kind=State(initialValue:k);_category=State(initialValue:c);_description=State(initialValue:desc)
    }
    var existing:Bool {switch target{case .personal(let t):return t != nil;case .household(let h):return h != nil}}
    var itemSuggestions:[ItemSuggestion] {
        guard !existing,itemFocused else{return []}
        if target.household{return LedgerMath.householdSuggestions(store.snapshot.household,query:item)}
        return LedgerMath.itemSuggestions(store.snapshot.transactions,query:item,kind:kind)
    }
    private func chooseSuggestion(_ suggestion:ItemSuggestion) {
        item=suggestion.item
        if !target.household,category.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
           let known=suggestion.category {
            category=known
            suggestedItem=LedgerMath.normalizedItem(suggestion.item)
            suggestedCategory=known
        }
        itemFocused=false
    }
    private func clearSuggestionCategory() {
        if let suggestedCategory,category==suggestedCategory {category=""}
        suggestedItem=nil
        suggestedCategory=nil
    }
    var body: some View {
        Form {
            if !target.household {
                Section {Picker("Type",selection:$kind){Text("Expense").tag("expense");Text("Income").tag("income")}.pickerStyle(.segmented)}
            }
            Section("Details") {
                HStack {Text("₹").font(.title2);TextField("0.00",text:$amount).font(.title2.bold()).keyboardType(.decimalPad).focused($amountFocused)}
                TextField("Item",text:$item).textInputAutocapitalization(.sentences).focused($itemFocused)
                ForEach(itemSuggestions){suggestion in
                    Button{chooseSuggestion(suggestion)}label:{
                        HStack {
                            Image(systemName:"clock.arrow.circlepath").foregroundStyle(.secondary)
                            VStack(alignment:.leading,spacing:3) {
                                Text(suggestion.item).foregroundStyle(.primary)
                                if let category=suggestion.category {
                                    Text(category).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName:"arrow.up.left").font(.caption).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                }
                DatePicker("Date",selection:$date,displayedComponents:.date)
                    .environment(\.timeZone,TimeZone(identifier:"Asia/Kolkata")!)
            }
            if !target.household {
                Section("Category") {
                    TextField(kind=="expense" ? "Auto categorize if blank":"Category (optional)",text:$category)
                    Menu {
                        Button("Automatic / uncategorized"){suggestedCategory=nil;suggestedItem=nil;category=""}
                        ForEach(store.snapshot.categories,id:\.self){c in Button(c){suggestedCategory=nil;suggestedItem=nil;category=c}}
                    } label:{Label("Choose existing category",systemImage:"list.bullet")}
                }
                Section("Description") {TextField("Optional notes",text:$description,axis:.vertical).lineLimit(2...5)}
            }
            Section {
                Button {save()} label:{
                    Text(existing ? "Save changes":"Add "+(target.household ? "expense":"transaction")).frame(maxWidth:.infinity,alignment:.center).fontWeight(.semibold)
                }
                if existing {Button("Delete transaction",role:.destructive){confirmDelete=true}}
                if !validation.isEmpty{Text(validation).foregroundStyle(.red).font(.caption)}
            } footer:{Text("Changes are saved on this device first and synchronized with Google Sheets when online.")}
        }
        .navigationTitle(existing ? "Edit transaction":target.household ? "Household expense":"New transaction")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of:item){value in
            if let suggestedItem,LedgerMath.normalizedItem(value) != suggestedItem {clearSuggestionCategory()}
        }
        .onChange(of:kind){_ in clearSuggestionCategory()}
        .task {
            guard !existing else {return}
            // Wait for the new sheet to appear before requesting the keyboard.
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else {return}
            amountFocused=true
        }
        .toolbar{ToolbarItem(placement:.cancellationAction){Button("Cancel"){dismiss()}}}
        .alert("Delete this transaction?",isPresented:$confirmDelete){
            Button("Cancel",role:.cancel){}
            Button("Delete",role:.destructive){remove()}
        }message:{Text("The transaction will also be removed from Google Sheets when synchronized.")}
    }
    func save(){
        let trimmed=item.trimmingCharacters(in:.whitespacesAndNewlines)
        let raw=amount.trimmingCharacters(in:.whitespacesAndNewlines)
        let trimmedCategory=category.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !trimmed.isEmpty,trimmed.count<=500 else{validation="Enter an item name (up to 500 characters).";return}
        guard raw.range(of:"^[0-9]+(\\.[0-9]{1,2})?$",options:.regularExpression) != nil,
              let value=Double(raw),value.isFinite,value>0,value<=90_000_000_000 else{validation="Enter a positive amount with up to two decimal places.";return}
        guard trimmedCategory.count<=150,trimmedCategory != "Starting Balance",description.count<=5000 else{validation="Invalid category or description.";return}
        let dt=LedgerDate.format(date,format:"yyyy-MM-dd")
        let op:Mutation
        switch target {
        case .personal(let t):
            op=Mutation(action:t==nil ? "app.add":"app.edit",targetId:t?.id,revision:t?.revision,date:dt,item:trimmed,amount:value,kind:kind,description:description,category:trimmedCategory)
        case .household(let h):
            op=Mutation(action:h==nil ? "app.householdAdd":"app.householdEdit",targetId:h?.id,revision:h?.revision,date:dt,item:trimmed,amount:value)
        }
        if store.enqueue(op){dismiss()}
        else{validation=store.error.isEmpty ? "Could not save transaction." : store.error}
    }
    func remove(){
        let op:Mutation
        switch target {
        case .personal(let t):guard let t else{return};op=Mutation(action:"app.delete",targetId:t.id,revision:t.revision)
        case .household(let h):guard let h else{return};op=Mutation(action:"app.householdDelete",targetId:h.id,revision:h.revision)
        }
        if store.enqueue(op){dismiss()}
        else{validation=store.error.isEmpty ? "Could not queue deletion." : store.error}
    }
}
struct SettingsView:View {
    @EnvironmentObject var store:LedgerStore
    @Environment(\.dismiss) var dismiss
    @State private var address=""
    @State private var key=""
    @State private var loaded=false
    @State private var discardID:String?
    @State private var showDiscard=false
    private var appVersion:String {
        let info=Bundle.main.infoDictionary
        let short=info?["CFBundleShortVersionString"] as? String ?? "Unknown"
        if let build=info?["CFBundleVersion"] as? String,!build.isEmpty {
            return "\(short) (\(build))"
        }
        return short
    }
    var body:some View{
        Form {
            Section {
                TextField("Apps Script /exec URL",text:$address).keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Existing 64-character API key",text:$key).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(store.configured ? "Test and update connection":"Connect"){
                    Task{await store.connect(url:address,apiKey:key);if store.error.isEmpty{key=""}}
                }.disabled(store.syncing || address.isEmpty || key.isEmpty || (store.queued>0 && address.trimmingCharacters(in:.whitespacesAndNewlines) != store.endpoint))
                if store.configured {Label("Connected",systemImage:"checkmark.circle").foregroundStyle(.teal)}
            } header:{Text("Google Sheets connection")} footer:{Text("Enter the web app URL and key from your own Apps Script deployment. The key is stored in Keychain, not the source repository.")}
            Section("Synchronization"){
                SyncIndicator()
                if !store.notice.isEmpty{Text(store.notice).font(.footnote).foregroundStyle(.secondary)}
                Button("Sync now"){Task{await store.sync(force:true)}}.disabled(!store.configured || store.syncing || !store.online)
            }
            if !store.state.queue.isEmpty {
                Section("Pending operations"){
                    ForEach(store.state.queue){m in
                        let failed=store.failedOperationId==m.id
                        HStack(alignment:.top){
                            VStack(alignment:.leading,spacing:4){
                                HStack(spacing:6){
                                    Text(m.label).font(.subheadline.weight(.medium))
                                    SyncBadge(text:failed ? "Failed" : "Queued",color:failed ? .red : .orange)
                                }
                                Text(m.action).font(.caption).foregroundStyle(.secondary)
                                if failed && !store.error.isEmpty {
                                    Text(store.error).font(.caption2).foregroundStyle(.red)
                                }
                            }
                            Spacer()
                            Button(role:.destructive){discardID=m.id;showDiscard=true}label:{Image(systemName:"trash")}.buttonStyle(.borderless).disabled(store.syncing)
                        }
                    }
                    Text("Review the actual sheet before discarding a failed operation. A lost response may mean it already succeeded.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("About"){
                LabeledContent("Version",value:appVersion)
                Text("Appearance follows your iPhone. Local cache and queue are kept on this device. Sync resumes when the app is active; iOS may suspend it while closed.").font(.footnote).foregroundStyle(.secondary)
                Text("LiveContainer guest apps share the host sandbox; use only apps you trust.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Settings")
        .toolbar{ToolbarItem(placement:.confirmationAction){Button("Done"){dismiss()}}}
        .onAppear{if !loaded{address=store.endpoint;loaded=true}}
        .alert("Discard local operation?",isPresented:$showDiscard){
            Button("Cancel",role:.cancel){}
            Button("Discard",role:.destructive){if let id=discardID{store.discard(id)}}
        }message:{Text("This only removes the queued retry. It does not undo any changes already saved to Sheets.")}
    }
}
