
const {chromium}=require('playwright');
const fs=require('fs');const assert=require('node:assert/strict');
(async()=>{
const browser=await chromium.launch({headless:true,args:['--no-sandbox']});
for(const viewport of [{width:1280,height:800},{width:390,height:844}]){
 const page=await browser.newPage({viewport});let errors=[];page.on('pageerror',e=>errors.push(e.message));
 await page.setContent('<html><head></head><body><button id="bbCancelArchiveBtn" hidden>Cancelled Invoices</button></body></html>');
 await page.evaluate(()=>{
  window.__calls=[];window.__approved=true;window.__blocked=false;window.__reloads=0;
  window.loadInvoices=async()=>{window.__reloads++};
  window.BBHistoryAdapter={rpc:async(name,args)=>{window.__calls.push({name,args});
   if(name.endsWith('cancel_access_v1'))return {canCancel:window.__approved,canView:true};
   if(name.endsWith('cancel_preview_v1'))return {invoiceId:'ID-1',invoiceNo:'INV-7',customer:'Test Customer',invoiceDate:'2026-12-20',location:'PP-01',batchId:'BAT-001',batchStatus:'Open',currency:'USD',grandTotal:5,amountPaid:0,outstanding:5,stockQty:2,stockMoves:[{productName:'Test product',qty:2,bucket:'BATCH_PENDING',location:'PP-01',expiry:null}],payments:[],walletReleases:[],blockers:window.__blocked?['Closed cash collection']:[],eligibleForReview:!window.__blocked,previewToken:'TOKEN'};
   if(name.endsWith('cancel_invoice_v1'))return {success:true,invoiceId:args.p_invoice_id,invoiceNo:'INV-7'};
   if(name.endsWith('cancelled_list_v1'))return {success:true,invoices:[{invoiceId:'ID-1',invoiceNo:'INV-7',customer:'Test Customer',invoiceDate:'2026-12-20',locationCode:'PP-01',cancelledAt:'2026-12-23T03:00:00Z'}]};
   if(name.endsWith('cancelled_detail_v1'))return {invoiceId:'ID-1',invoiceNo:'INV-7',invoice:{customer_name_snapshot:'Test Customer',invoice_date:'2026-12-20',grand_total:5,currency:'USD'},lines:[{product_name_snapshot:'Test product',qty:2,unit_price:2.5,line_total:5}],payments:[],stockMovements:[],effects:{stockQty:2},reason:'Correction'};
   throw Error('Unexpected RPC '+name);
  }};
 });
 await page.addScriptTag({path:require('node:path').join(__dirname,'../invoice-history-cancellation-v1.js')});
 await page.evaluate(()=>window.BBInvoiceCancellation.refreshAccess());
 assert(await page.locator('#bbCancelArchiveBtn').isVisible());assert(await page.evaluate(()=>window.BBInvoiceCancellation.canCancel()));
 await page.evaluate(()=>window.BBInvoiceCancellation.start('INV-7','ID-1'));
 assert(await page.locator('#bbCancelSubmit').isDisabled());
 await page.locator('#bbCancelReason').fill('Wrong invoice');
 await page.locator('#bbCancelNumber').fill('INV-8');assert(await page.locator('#bbCancelSubmit').isDisabled());
 await page.locator('#bbCancelNumber').fill('INV-7');assert(await page.locator('#bbCancelSubmit').isEnabled());
 const bounds=await page.locator('#bbCancelDialog').boundingBox();assert(bounds.x>=0&&bounds.x+bounds.width<=viewport.width+1&&bounds.y>=0);
 await page.locator('#bbCancelSubmit').click();await page.getByText('Invoice INV-7 cancelled.').waitFor();
 assert.equal(await page.evaluate(()=>window.__reloads),1);
 let call=await page.evaluate(()=>window.__calls.find(x=>x.name.endsWith('cancel_invoice_v1')));
 assert.equal(call.args.p_invoice_id,'ID-1');assert.equal(call.args.p_preview_token,'TOKEN');assert.equal(call.args.p_confirm_invoice_no,'INV-7');
 await page.locator('#bbCancelView').click();await page.getByText('Original items').waitFor();assert(await page.getByText('Test product').isVisible());
 await page.locator('#bbArchiveBack').click();await page.getByText('Test Customer',{exact:true}).waitFor();await page.locator('#bbCancelClose').click();
 await page.evaluate(()=>{window.__blocked=true;return window.BBInvoiceCancellation.start('INV-7','ID-1')});
 assert(await page.getByText('Cancellation blocked').isVisible());assert.equal(await page.locator('#bbCancelSubmit').count(),0);
 await page.locator('#bbCancelBack').click();
 await page.evaluate(()=>{window.__approved=false;return window.BBInvoiceCancellation.refreshAccess()});
 assert(!(await page.evaluate(()=>window.BBInvoiceCancellation.canCancel())));
 assert.deepEqual(errors,[]);
 console.log('PASS',viewport.width+'x'+viewport.height,'permission gating, exact ID preview, confirmation, archive, blocker, responsive dialog');
 await page.close();
}
await browser.close();
})().catch(e=>{console.error(e);process.exit(1)});
