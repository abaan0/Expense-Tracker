import Foundation
func tx(_ id:String,_ source:String,_ month:String,_ expense:Double,_ income:Double,_ opening:Bool=false)->Transaction {
    Transaction(id:id,revision:"r",date:month+"-01",reportMonth:month,item:id,expense:expense,income:income,description:"",category:"Food",source:source,opening:opening,editable:true)
}
let rows=[tx("start","Expenses","2026-12",0,1000,true),tx("salary","Expenses","2026-12",0,500),tx("lunch","Expenses","2026-12",125.55,0),tx("archive","History","2026-12",20,0),tx("old","History","2026-11",25,0)]
precondition(LedgerMath.balance(rows)==1374.45)
let month=LedgerMath.period(rows,month:"2026-12")
precondition(month.count==3)
precondition(LedgerMath.money(month.map(\.expense))==145.55)
precondition(LedgerMath.money(month.map(\.income))==500)
precondition(LedgerMath.categories(month).first?.amount==145.55)
precondition(LedgerMath.months(rows,year:"2026").count==12)
var state=LocalState()
state.snapshot.transactions=rows
let op=Mutation(action:"app.add",date:"2026-12-28",item:"Coffee",amount:10,kind:"expense")
state.queue=[op]
precondition(LedgerMath.balance(LedgerMath.projected(state).transactions)==1364.45)
precondition(LedgerMath.projected(state).transactions.count==6)
state.queue=[Mutation(action:"app.delete",targetId:"lunch",revision:"r")]
precondition(LedgerMath.balance(LedgerMath.projected(state).transactions)==1500)
let data=try JSONEncoder().encode(state)
let roundTrip=try JSONDecoder().decode(LocalState.self,from:data)
precondition(roundTrip.queue.count==1 && roundTrip.queue[0].targetId=="lunch")
precondition(LedgerMath.money([0.1,0.2])==0.3)
let h=[HouseholdEntry(id:"1",date:"2026-12-01",item:"A",amount:20,status:"Paid",requestId:"R",paidOn:"2026-12-02",revision:"",editable:false),HouseholdEntry(id:"2",date:"2026-12-01",item:"B",amount:30,status:"Paid",requestId:"R",paidOn:"2026-12-02",revision:"",editable:false)]
precondition(LedgerMath.payments(h).first?.amount==50)
print("Ledger calculations and offline projection passed")

// Suggestions are local, type-specific, normalized and exclude opening balances.
var p1=tx("p1","Expenses","2026-12",400,0);p1.item="Petrol";p1.category="Transportation"
var p2=p1;p2.id="p2";p2.item=" petrol ";p2.date="2026-12-09"
var p3=p1;p3.id="p3";p3.item="pet supplies";p3.category="Household"
var p4=p1;p4.id="p4";p4.item="Petrol refund";p4.expense=0;p4.income=100
var p5=p1;p5.id="p5";p5.item="pet opening";p5.opening=true
let suggestions=LedgerMath.itemSuggestions([p1,p2,p3,p4,p5],query:" PET ",kind:"expense")
precondition(suggestions.count==2 && suggestions.first?.id=="petrol")
precondition(suggestions.first?.category=="Transportation" && suggestions.first?.count==2)
precondition(LedgerMath.itemSuggestions([p1,p2],query:"petrol",kind:"expense").isEmpty)
precondition(LedgerMath.itemSuggestions([p1,p4],query:"pet",kind:"income").first?.id=="petrol refund")
var conflict=p2;conflict.category="Other"
precondition(LedgerMath.itemSuggestions([p1,conflict],query:"pet",kind:"expense").first?.category==nil)
precondition(LedgerMath.itemSuggestions([p1],query:"p",kind:"expense").isEmpty)
var household=h[0];household.item="Laundry"
precondition(LedgerMath.householdSuggestions([household],query:"lau").first?.item=="Laundry")

// A category detail matches its aggregate and excludes income, and opening rows.
var uncategorized=p1;uncategorized.id="u";uncategorized.category=""
let detailRows=LedgerMath.categoryRows([p1,p2,p3,p4,p5,uncategorized],name:"Transportation")
precondition(detailRows.count==2)
precondition(LedgerMath.money(detailRows.map(\.expense))==LedgerMath.categories([p1,p2,p3,p4,p5,uncategorized]).first{$0.name=="Transportation"}?.amount)
precondition(LedgerMath.categoryRows([uncategorized],name:"Uncategorized").count==1)

// Month-to-date comparison covers the same day count, even across year boundaries.
var jan=tx("jan","Expenses","2027-01",100,0);jan.date="2027-01-02"
var lateJan=jan;lateJan.id="lateJan";lateJan.expense=500;lateJan.date="2027-01-20"
var dec=tx("dec","History","2026-12",50,0);dec.date="2026-12-03"
var lateDec=dec;lateDec.id="lateDec";lateDec.expense=800;lateDec.date="2026-12-25"
var undated=dec;undated.id="undated";undated.date="";undated.expense=9
let comparison=LedgerMath.spendingComparison([jan,lateJan,dec,lateDec,undated],month:"2027-01",today:"2027-01-10")!
precondition(comparison.currentExpense==100 && comparison.previousExpense==50)
precondition(comparison.delta==50 && comparison.percent==100 && comparison.excludedCount==1)
let historical=LedgerMath.spendingComparison([jan,lateJan,dec,lateDec],month:"2027-01",today:"2027-02-01")!
precondition(!historical.partial && historical.currentExpense==600 && historical.previousExpense==850)
let absent=LedgerMath.spendingComparison([jan],month:"2027-01",today:"2027-01-10")!
precondition(!absent.previousHasActivity && absent.percent==nil)
var march=tx("march","Expenses","2027-03",10,0);march.date="2027-03-29"
var feb=tx("feb","Expenses","2027-02",10,0);feb.date="2027-02-28"
let shortMonth=LedgerMath.spendingComparison([march,feb],month:"2027-03",today:"2027-03-30")!
precondition(shortMonth.currentExpense==0 && shortMonth.previousExpense==10)
print("Item suggestions, category drill-down and comparable month periods passed")
