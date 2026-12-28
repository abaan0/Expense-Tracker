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
