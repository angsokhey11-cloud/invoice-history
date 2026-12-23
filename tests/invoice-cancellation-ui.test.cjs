
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const els=new Map(), calls=[];let approved=true,blocked=false,reloads=0,alerted='';
class E {
 constructor(tag='div'){this.tag=tag;this.open=false;this.hidden=false;this.disabled=false;this.value='';this.dataset={};this.children=[];this._html='';this._text='';this._rows=[]}
 set id(i){this._id=i;els.set(i,this)}get id(){return this._id}
 set innerHTML(h){this._html=h;this._text='';this._rows=[];for(const m of h.matchAll(/<([a-z][a-z0-9]*)\b([^>]*?)\bid="([^"]+)"([^>]*)>/gi)){const e=new E(m[1]);e.id=m[3];const props=m[2]+m[4];e.hidden=/\bhidden\b/.test(props);e.disabled=/\bdisabled\b/.test(props)}
 for(const m of h.matchAll(/data-bb-row="(\d+)"/g)){const e=new E('button');e.dataset.bbRow=m[1];this._rows.push(e)}}
 get innerHTML(){return this._html}
 set textContent(t){this._text=String(t)}get textContent(){return this._text}
 appendChild(e){this.children.push(e)}
 setAttribute(){}addEventListener(){}
 showModal(){this.open=true}close(){this.open=false}
 querySelectorAll(q){return q==='[data-bb-row]'?this._rows:[]}
}
const archiveBtn=new E('button');archiveBtn.id='bbCancelArchiveBtn';archiveBtn.hidden=true;
const document={head:new E('head'),body:new E('body'),createElement:t=>new E(t),getElementById:i=>els.get(i)||null};
const adapter={rpc:async(name,args)=>{calls.push({name,args});
 if(name.endsWith('cancel_access_v1'))return{canCancel:approved,canView:true};
 if(name.endsWith('cancel_preview_v1'))return{invoiceId:'ID-1',invoiceNo:'INV-7',customer:'Test Customer',invoiceDate:'2026-12-20',location:'PP-01',batchId:'BAT-1',batchStatus:'Open',currency:'USD',grandTotal:5,amountPaid:0,outstanding:5,stockQty:2,originalPhotoCount:2,stockMoves:[{productName:'Test product',qty:2,bucket:'BATCH_PENDING',location:'PP-01'}],payments:[],walletReleases:[],blockers:blocked?['Closed cash collection']:[],eligibleForReview:!blocked,previewToken:'TOKEN'};
 if(name.endsWith('cancel_invoice_v1'))return{success:true,invoiceId:args.p_invoice_id,invoiceNo:'INV-7'};
 if(name.endsWith('cancelled_list_v1'))return{success:true,invoices:[{invoiceId:'ID-1',invoiceNo:'INV-7',customer:'Test Customer',invoiceDate:'2026-12-20',locationCode:'PP-01',cancelledAt:'2026-12-23T03:00:00Z'}]};
 if(name.endsWith('cancelled_detail_v1'))return{invoiceId:'ID-1',invoiceNo:'INV-7',invoice:{customer_name_snapshot:'Test Customer',grand_total:5,currency:'USD'},lines:[{product_name_snapshot:'Test product',qty:2,unit_price:2.5,line_total:5}],stockMovements:[],payments:[],effects:{stockQty:2},photoCleanup:{total:2,pending:1,deleted:1},reason:'Correction'};
 throw Error('Unexpected RPC '+name);
}};
const window={BBHistoryAdapter:adapter};const ctx={window,document,console,URLSearchParams,location:{search:''},alert:t=>alerted=t,loadInvoices:async()=>{reloads++},removeHistoryDetailCache:()=>{}};
vm.runInNewContext(fs.readFileSync(require('node:path').join(__dirname,'../invoice-history-cancellation-v1.js'),'utf8'),ctx);
(async()=>{
 const api=window.BBInvoiceCancellation;await api.refreshAccess();assert(api.canCancel());assert(!archiveBtn.hidden);
 await api.start('INV-7','ID-1');assert.match(els.get('bbCancelBody').innerHTML,/permanently deleted from storage/);let submit=els.get('bbCancelSubmit');assert(submit.disabled);
 els.get('bbCancelReason').value='Wrong product';els.get('bbCancelReason').oninput();
 els.get('bbCancelNumber').value='INV-8';els.get('bbCancelNumber').oninput();assert(submit.disabled);
 els.get('bbCancelNumber').value='INV-7';els.get('bbCancelNumber').oninput();assert(!submit.disabled);
 await submit.onclick();assert.match(els.get('bbCancelBody').innerHTML,/Invoice INV-7 cancelled/);assert.match(els.get('bbCancelBody').innerHTML,/Original photo removal is queued/);
 const call=calls.find(x=>x.name.endsWith('cancel_invoice_v1'));assert.equal(call.args.p_invoice_id,'ID-1');assert.equal(call.args.p_preview_token,'TOKEN');assert.equal(call.args.p_confirm_invoice_no,'INV-7');assert.equal(reloads,1);
 await els.get('bbCancelView').onclick();assert.match(els.get('bbCancelBody').innerHTML,/Original items/);assert.match(els.get('bbCancelBody').innerHTML,/Test product/);assert.match(els.get('bbCancelBody').innerHTML,/Pending storage cleanup/);
 await els.get('bbArchiveBack').onclick();assert.match(els.get('bbArchiveResults').innerHTML,/Test Customer/);els.get('bbCancelClose').onclick();
 blocked=true;await api.start('INV-7','ID-1');assert.match(els.get('bbCancelBody').innerHTML,/Cancellation blocked/);assert.doesNotMatch(els.get('bbCancelBody').innerHTML,/id="bbCancelSubmit"/);
 els.get('bbCancelBack').onclick();approved=false;await api.refreshAccess();assert(!api.canCancel());await api.start('INV-7','ID-1');assert.match(alerted,/permission is required/);
 console.log('PASS DOM simulation: permission gating, immutable ID, confirmation, archive, blocked cancellation, refresh');
})().catch(e=>{console.error(e);process.exit(1)});
