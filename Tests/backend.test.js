// Mock Apps Script + Sheets for deterministic tests. No live financial data.
const vm=require('node:vm'), fs=require('node:fs'), assert=require('node:assert/strict'), crypto=require('node:crypto');
const calls=[];
const sheet={getSheetId:()=>1,getMaxRows:()=>100,getRange:()=>({getFormulas:()=>[[]]})};
const receipt={getSheetId:()=>2,getDataRange:()=>({getValues:()=>[['Operation ID','Action','Digest','Created UTC']]})};
const tabs={'Expenses':sheet,'History':sheet,'Household Expenses':sheet,'App Sync Receipts':receipt};
const values={
  "'Expenses'!A1:H":[['Date','Item','Expenses','Income','Remaining','Description','Category','Transaction ID'],[46384,'Lunch',100,'',900,'','Food','T1']],
  "'History'!A1:O":[['Date (recorded / derived)','Item','Expenses','Income','Original balance','Description','Category','Payment method','Source tab','Source row','Reporting month','Date quality','Record type','Original date entry','Source category'],[46384,'Archive',20,'','','','Food','','','',46384,'derived','Transaction'],[46384,'Carry',0,1000,'','','','','','',46384,'derived','Carryover']]
};
const ctx={console,SHEET_ID:'FAKE',HH_SHEET:'Household Expenses',CATEGORY_RULES:{Food:['lunch']},
  Utilities:{DigestAlgorithm:{SHA_256:'sha256'},Charset:{UTF_8:'utf8'},computeDigest:(_,v)=>[...crypto.createHash('sha256').update(v).digest()],formatDate:d=>d.toISOString().slice(0,10)},
  SpreadsheetApp:{openById:()=>({getSheetByName:n=>tabs[n]})},
  Sheets:{Spreadsheets:{Values:{get:(_,r)=>({values:values[r]})},batchUpdate:({requests})=>calls.push(requests)}},
  LockService:{getScriptLock:()=>({waitLock(){},releaseLock(){}})},
  ContentService:{MimeType:{JSON:'json'},createTextOutput:s=>({setMimeType:()=>JSON.parse(s)})},
  authorizeExpense_:p=>{if(p.api_key!=='fake')throw Error('Unauthorized')},
  occupied_:v=>v!==null&&v!==undefined&&v!=='',
  parseExpense_:p=>({item:p.item,amount:p.amount,description:p.description||''}),
  classifyExpense_:()=> 'Food',numberCell_:v=>({userEnteredValue:{numberValue:v}}),textCell_:v=>v?{userEnteredValue:{stringValue:v}}:{},
  cells_:(sid,row,col,vals,fields='userEnteredValue')=>({updateCells:{start:{sheetId:sid,rowIndex:row-1,columnIndex:col-1},rows:[{values:vals}],fields}}),
  hhRead_:()=>[],hhStatus_:()=>({request_id:'',requested_count:0}),hhCents_:n=>Math.round(n*100)
};
vm.createContext(ctx);vm.runInContext(fs.readFileSync('Backend/ExpenseAppAPI.gs','utf8'),ctx);
const run=p=>ctx.expenseAppPost_({api_key:'fake',...p});
assert.equal(run({action:'app.snapshot'}).transactions.length,2);
assert.equal(run({action:'app.snapshot',api_key:'bad'}).ok,false);
assert.throws(()=>ctx.eaSerial_('2026-02-30'));
const op='edecba41-1414-4321-9999-123456789abc';
const add={action:'app.add',operationId:op,item:'Dinner',date:'2026-12-28',kind:'expense',amount:40,category:''};
assert.equal(run(add).ok,true);
assert.equal(calls.length,1);
assert.equal(calls[0].at(-1).appendCells.sheetId,2);
assert(calls[0].filter(x=>x.updateCells).every(x=>x.updateCells.start.columnIndex!==4));
const digest=ctx.eaHash_([add.action,'','',add.date,add.item,add.amount,add.kind,'','']);
receipt.getDataRange=()=>({getValues:()=>[['Operation ID','Action','Digest','Created UTC'],[op,add.action,digest,'']]});
assert.equal(run(add).message,'Already saved');
assert.equal(calls.length,1);
assert.equal(run({...add,amount:41}).ok,false);
assert.equal(calls.length,1);
assert.equal(run({action:'app.delete',operationId:'edecba41-1414-4321-9999-123456789abd',id:'p:T1',revision:'stale'}).ok,false);
const snapshot=run({action:'app.snapshot'});
const row=snapshot.transactions.find(t=>t.id==='p:T1');
assert.equal(run({action:'app.delete',operationId:'edecba41-1414-4321-9999-123456789abd',id:row.id,revision:row.revision}).ok,true);
assert.equal(calls.length,2);
assert(calls[1].filter(x=>x.updateCells).every(x=>x.updateCells.start.columnIndex!==4));
console.log('Backend auth, snapshot, history, atomic receipts, retries and conflict checks passed');
