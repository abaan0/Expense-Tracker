// Add this file to the EXISTING Apps Script project. No changes to existing routes.
const EA_RECEIPTS = 'App Sync Receipts';
function setupExpenseAppV1() {
  const lock = LockService.getScriptLock(); lock.waitLock(10000);
  try {
    const ss = SpreadsheetApp.openById(SHEET_ID);
    eaPersonal_(ss); eaHistory_(ss); hhRead_(ss.getSheetByName(HH_SHEET));
    let s = ss.getSheetByName(EA_RECEIPTS);
    if (!s) { s = ss.insertSheet(EA_RECEIPTS); s.getRange(1,1,1,4).setValues([['Operation ID','Action','Digest','Created UTC']]); s.setFrozenRows(1); }
    eaReceipts_(s); if (!s.isSheetHidden()) s.hideSheet();
  } finally { lock.releaseLock(); }
}
function eaJson_(obj) { return ContentService.createTextOutput(JSON.stringify(obj)).setMimeType(ContentService.MimeType.JSON); }
function eaHash_(v) {
  return Utilities.computeDigest(Utilities.DigestAlgorithm.SHA_256, JSON.stringify(v), Utilities.Charset.UTF_8)
    .map(x => ('0'+(x&255).toString(16)).slice(-2)).join('');
}
function eaDate_(v) {
  if (typeof v === 'number' && Number.isFinite(v) && v > 0) {
    return Utilities.formatDate(new Date(Math.floor(v-25569)*86400000),'UTC','yyyy-MM-dd');
  }
  if (typeof v === 'string' && /^\d{4}-\d\d-\d\d$/.test(v)) return v;
  return '';
}
function eaSerial_(s) {
  if (typeof s !== 'string' || !/^\d{4}-\d\d-\d\d$/.test(s)) throw new Error('Invalid date.');
  const d = new Date(s+'T00:00:00Z');
  if (!Number.isFinite(d.getTime()) || d.toISOString().slice(0,10)!==s) throw new Error('Invalid date.');
  return d.getTime()/86400000+25569;
}
function eaNum_(v) { return typeof v === 'number' && Number.isFinite(v) ? v : 0; }
function eaText_(v) { return v == null ? '' : String(v); }
function eaValues_(name, columns) {
  return Sheets.Spreadsheets.Values.get(SHEET_ID, "'"+name+"'!A1:"+columns, {
    valueRenderOption:'UNFORMATTED_VALUE',dateTimeRenderOption:'SERIAL_NUMBER'
  }).values || [];
}
function eaHeaders_(actual, expected) {
  if (!expected.every((v,i)=>actual?.[i]===v)) throw new Error('Unexpected sheet layout. No changes made.');
}
function eaPersonal_(ss) {
  const sheet=ss.getSheetByName('Expenses');
  if (!sheet) throw new Error('Expenses is missing.');
  const v=eaValues_('Expenses','H');
  eaHeaders_(v[0],['Date','Item','Expenses','Income','Remaining','Description','Category','Transaction ID']);
  const rows=[], ids=new Set(); let last=1;
  v.slice(1).forEach((a,i)=>{
    const [date,item,expense,income,_,description,category,rawId]=a;
    if ([date,item,expense,income,description,category,rawId].some(occupied_)) last=i+2;
    if (!occupied_(item) && !occupied_(expense) && !occupied_(income)) return;
    const raw=eaText_(rawId); if(raw && ids.has(raw)) throw new Error('Duplicate transaction ID in Expenses.'); if(raw) ids.add(raw);
    const revision=eaHash_([date,item,expense,income,description,category,raw]);
    rows.push({id:raw?'p:'+raw:'legacy:'+(i+2),row:i+2,revision,raw,
      date:eaDate_(date),reportMonth:eaDate_(date).slice(0,7),
      item:eaText_(item),expense:eaNum_(expense),income:eaNum_(income),
      description:eaText_(description),category:eaText_(category),source:'Expenses',
      opening:eaText_(category)==='Starting Balance',editable:eaText_(category)!=='Starting Balance' &&
        typeof item==='string' && typeof date==='number' && (!occupied_(expense)||typeof expense==='number') &&
        (!occupied_(income)||typeof income==='number')});
  });
  return {sheet,rows,last};
}
function eaHistory_(ss) {
  if (!ss.getSheetByName('History')) throw new Error('History is missing.');
  const v=eaValues_('History','O');
  eaHeaders_(v[0],['Date (recorded / derived)','Item','Expenses','Income','Original balance','Description','Category','Payment method','Source tab','Source row','Reporting month','Date quality','Record type','Original date entry','Source category']);
  return v.slice(1).flatMap((a,i)=>a[12]==='Transaction'?[{
    id:'history:'+(i+2),revision:eaHash_(a),date:eaDate_(a[0]),reportMonth:eaDate_(a[10]).slice(0,7),
    item:eaText_(a[1]),expense:eaNum_(a[2]),income:eaNum_(a[3]),description:eaText_(a[5]),
    category:eaText_(a[6]),source:'History',opening:false,editable:false
  }]:[]);
}
function eaHousehold_(rows) {
  return rows.map(r=>({id:r.id?'h:'+r.id:'hlegacy:'+r.row,date:eaDate_(r.date),item:r.item,
    amount:r.cents/100,status:r.status,requestId:eaText_(r.requestId),paidOn:eaDate_(r.paidOn),
    revision:eaHash_([r.date,r.item,r.cents,r.status,r.id,r.requestId]),editable:r.status==='Pending'}));
}
function eaReceipts_(sheet) {
  if (!sheet) throw new Error('Run setupExpenseAppV1 first.');
  const v=sheet.getDataRange().getValues();
  eaHeaders_(v[0],['Operation ID','Action','Digest','Created UTC']); return v.slice(1);
}
function eaUUID_(x) {
  if(typeof x!=='string'||! /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(x)) throw new Error('Invalid operation ID.');
  return x.toLowerCase();
}
function eaDateCell_(s) {
  const c=numberCell_(eaSerial_(s)); c.userEnteredFormat={numberFormat:{type:'DATE',pattern:'dd mmm yyyy'}}; return c;
}
function eaWrite_(requests,receipt,p,digest) {
  requests.push({appendCells:{sheetId:receipt.getSheetId(),rows:[{values:[
    textCell_(p.operationId),textCell_(p.action),textCell_(digest),textCell_(new Date().toISOString())
  ]}],fields:'userEnteredValue'}});
  Sheets.Spreadsheets.batchUpdate({requests},SHEET_ID);
}
function eaGrow_(sheet,row,requests) {
  if(row>sheet.getMaxRows()) requests.push({appendDimension:{sheetId:sheet.getSheetId(),dimension:'ROWS',length:row-sheet.getMaxRows()}});
}
function eaPersonalRequests_(ledger,p,requests) {
  const sheet=ledger.sheet,sid=sheet.getSheetId();
  let target=null,row;
  if(p.action!=='app.add') {
    target=ledger.rows.find(r=>r.id===p.id);
    if(!target || target.revision!==p.revision || !target.editable) throw new Error('Conflict: transaction changed or is protected. Refresh and review.');
    row=target.row;
  } else { row=ledger.last+1; eaGrow_(sheet,row,requests); }
  // Never touch the running balance in E. On a NEW, unused row only, the existing
  // date template =IF(Bn="","",TODAY()) may be replaced by the chosen fixed date,
  // as the existing Shortcut does. Never replace any other formula.
  const range = row<=sheet.getMaxRows() ? sheet.getRange(row,1,1,8) : null;
  const existingFormulas = range ? range.getFormulas()[0] : [];
  const existingValues = range && p.action==='app.add' ? range.getValues()[0] : [];
  const transactionColumns = [0,1,2,3,5,6,7];
  const isNew = p.action==='app.add';
  if (isNew && transactionColumns.some(i=>occupied_(existingValues[i]))) {
    throw new Error('Conflict: new transaction row is no longer empty. Refresh and retry.');
  }
  const dateTemplate = '=IF(B'+row+'="","",TODAY())';
  const replaceDateTemplate = isNew && existingFormulas[0] === dateTemplate &&
    !transactionColumns.some(i=>occupied_(existingValues[i]));
  if (transactionColumns.some(i=>existingFormulas[i] && !(i===0 && replaceDateTemplate))) {
    throw new Error('Protected formula in transaction row. Edit in Sheets instead.');
  }
  if(p.action==='app.delete') {
    // Clear only transaction fields, never the array formula in E or other columns.
    requests.push(cells_(sid,row,1,[{},{},{},{}]),cells_(sid,row,6,[{},{},{}])); return;
  }
  const d=parseExpense_(p);
  if(d.amount<=0 || d.amount>90000000000) throw new Error('Amount is outside the supported positive range.');
  if(!['expense','income'].includes(p.kind)) throw new Error('Invalid transaction kind.');
  let category=eaText_(p.category).trim();
  if(category.length>150 || category==='Starting Balance') throw new Error('Invalid category.');
  if(!category && p.kind==='expense') category=classifyExpense_(d.item,ledger.rows.map(r=>({...r,expense:r.expense||undefined})));
  const expense=p.kind==='expense'?numberCell_(d.amount):{};
  const income=p.kind==='income'?numberCell_(d.amount):{};
  requests.push(cells_(sid,row,1,[eaDateCell_(p.date)],'userEnteredValue,userEnteredFormat.numberFormat'),
    cells_(sid,row,2,[textCell_(d.item),expense,income]),
    cells_(sid,row,6,[textCell_(d.description),textCell_(category),textCell_(target?.raw || p.operationId)]));
}
function eaHouseRequests_(sheet,rows,p,requests) {
  const sid=sheet.getSheetId();
  let row,target;
  if(p.action==='app.householdAdd') { row=rows.length?Math.max(...rows.map(r=>r.row))+1:2; eaGrow_(sheet,row,requests); }
  else {
    target=rows.find(r=>(r.id?'h:'+r.id:'hlegacy:'+r.row)===p.id);
    if(!target || target.status!=='Pending' || eaHousehold_([target])[0].revision!==p.revision) throw new Error('Conflict: only unchanged pending household expenses can be edited or deleted.');
    row=target.row;
  }
  const range = row<=sheet.getMaxRows() ? sheet.getRange(row,1,1,10) : null;
  const existingFormulas = range ? range.getFormulas()[0] : [];
  if(p.action==='app.householdAdd' && range && range.getValues()[0].some(occupied_)) {
    throw new Error('Conflict: new household row is no longer empty. Refresh and retry.');
  }
  if(existingFormulas.some(Boolean)) throw new Error('Protected formula in household row.');
  if(p.action==='app.householdDelete') {
    requests.push(cells_(sid,row,1,Array.from({length:10},()=>({})))); return;
  }
  const d=parseExpense_(p), cents=hhCents_(d.amount);
  requests.push(cells_(sid,row,1,[eaDateCell_(p.date)],'userEnteredValue,userEnteredFormat.numberFormat'),
    cells_(sid,row,2,[textCell_(d.item.replace(/\s+/g,' ')),numberCell_(cents/100),textCell_('Pending')]),
    cells_(sid,row,6,[textCell_(target?.id||p.operationId)]));
}
function expenseAppPost_(p) {
  const lock=LockService.getScriptLock(); let locked=false;
  try {
    authorizeExpense_(p);
    lock.waitLock(10000); locked=true;
    const ss=SpreadsheetApp.openById(SHEET_ID);
    const sheet=ss.getSheetByName(HH_SHEET);
    if(p.action==='app.snapshot') {
      const personal=eaPersonal_(ss), history=eaHistory_(ss), hh=hhRead_(sheet), status=hhStatus_(hh);
      return eaJson_({ok:true,transactions:[...personal.rows,...history],household:eaHousehold_(hh),
        categories:[...new Set([...Object.keys(CATEGORY_RULES),...personal.rows.map(r=>r.category),...history.map(r=>r.category)].filter(x=>x&&x!=='Starting Balance'))].sort(),
        requestId:status.request_id,requestedCount:status.requested_count,serverTime:new Date().toISOString()});
    }
    const allowed=['app.add','app.edit','app.delete','app.householdAdd','app.householdEdit','app.householdDelete'];
    if(!allowed.includes(p.action)) throw new Error('Unknown app action.');
    p.operationId=eaUUID_(p.operationId);
    // Hash only operation inputs, never authentication secrets.
    const digest=eaHash_([p.action,p.id||'',p.revision||'',p.date||'',p.item||'',p.amount??null,p.kind||'',p.description||'',p.category||'']);
    const receipt=ss.getSheetByName(EA_RECEIPTS), prior=eaReceipts_(receipt).find(r=>r[0]===p.operationId);
    if(prior) {
      if(prior[1]!==p.action||prior[2]!==digest) throw new Error('Conflict: operation ID already used.');
      return eaJson_({ok:true,message:'Already saved'});
    }
    const requests=[];
    if(p.action.startsWith('app.household')) eaHouseRequests_(sheet,hhRead_(sheet),p,requests);
    else eaPersonalRequests_(eaPersonal_(ss),p,requests);
    eaWrite_(requests,receipt,p,digest);
    return eaJson_({ok:true,message:'Saved'});
  } catch(e) { return eaJson_({ok:false,message:String(e.message||e)}); }
  finally { if(locked) lock.releaseLock(); }
}
