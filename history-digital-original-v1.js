/* BIG BROTHER — invoice history: credit-only, duplicate-safe digital originals. */
(function(){
'use strict';
const HOST='https://sjfhlaclgmkwwofzstok.supabase.co';
const KEY='sb_publishable_w762jR65CWwlO30fKQsYOw_6L9grx8S';
const BUCKET='bb-real-invoices';
const api=()=>window.BBHistoryAdapter||window.BBHistoryMobileAdapter||window.BBHistoryAllAdapter;
let active=null,serial=0,busy=false,archiveBusy=false;
const button=()=>document.getElementById('bbSaveDigitalOriginal');
const badge=()=>document.getElementById('bbDigitalOriginalBadge');
function eligibleLocal(invoice){
 return invoice&&String(invoice.paymentMethod||'').trim().toLowerCase()==='credit'&&Number(invoice.outstanding||0)>0&&invoice.invoiceId;
}
function showStatus(value){
 const b=badge();if(!b)return;
 b.textContent=value||'';b.hidden=!value;
}
async function refresh(invoice){
 active=invoice||null;
 ensureArchiveButton(invoice);
 const request=++serial,btn=button();
 if(!btn)return;
 btn.hidden=true;btn.disabled=true;showStatus('');
 if(!eligibleLocal(invoice))return;
 try{
  const check=await api().rpc('bb_real_invoice_digital_status',
   {p_invoice_id:String(invoice.invoiceId)});
  if(request!==serial||active?.invoiceId!==invoice.invoiceId)return;
  if(check.hasImage){
   showStatus(check.source==='history_capture'?'✅ Digital Original Saved':'✅ Invoice Picture Already Uploaded');
  }else if(check.eligible){
   btn.hidden=false;btn.disabled=busy;
  }
 }catch(e){if(request===serial){console.warn('Original status:',e);showStatus('Invoice image status unavailable. Try reopening this invoice.')}}
}
async function auth(){
 const a=api();
 if(a?.ensureSession){
  const s=await a.ensureSession();
  if(!s?.access_token)throw Error('Please sign in again.');
  return s.access_token;
 }
 // Digital Original must not depend on every History adapter exporting
 // ensureSession. Read the same signed-in BIG BROTHER session directly.
 let s=null;
 try{s=JSON.parse(localStorage.getItem('BB_SUPABASE_DEV_SESSION_V1')||'null')}catch(_){}
 if(!s?.access_token)throw Error('Please sign in again.');
 // RPC calls already refresh expired sessions. If needed, make one harmless
 // authenticated RPC first, then re-read the refreshed session.
 if(s.expires_at&&Number(s.expires_at)<Math.floor(Date.now()/1000)+30){
  await a.rpc('bb_real_invoice_digital_status',{p_invoice_id:String(active?.invoiceId||'')});
  try{s=JSON.parse(localStorage.getItem('BB_SUPABASE_DEV_SESSION_V1')||'null')}catch(_){}
 }
 if(!s?.access_token)throw Error('Please sign in again.');
 return s.access_token;
}
async function storageRequest(path,blob){
 const token=await auth();
 const response=await fetch(HOST+path,{
  method:'POST',
  headers:{apikey:KEY,Authorization:'Bearer '+token,'Content-Type':'image/png','x-upsert':'false'},
  body:blob
 });
 const data=await response.json().catch(()=>({}));
 if(!response.ok)throw Error(data.message||data.error||'Private invoice image upload failed');
}
async function deleteOrphan(path,id){
 try{
  const status=await api().rpc('bb_real_invoice_digital_status',{p_invoice_id:id});
  if(status.hasImage)return; // Never delete a registered image even if the response was interrupted.
  const token=await auth();
  await fetch(HOST+'/storage/v1/object/'+BUCKET+'/'+path,{
   method:'DELETE',headers:{apikey:KEY,Authorization:'Bearer '+token}
  });
 }catch(error){console.warn('Unregistered temporary image cleanup:',error)}
}
async function save(){
 if(busy||!active||!eligibleLocal(active))return;
 const btn=button(),invoiceId=String(active.invoiceId);
 busy=true;btn.disabled=true;const original=btn.textContent;
 btn.textContent='⏳ Checking invoice…';
 let uploadedPath='';
 try{
  // Never use stale cached image or status to override an existing paper picture.
  const freshStatus=await api().rpc('bb_real_invoice_digital_status',{p_invoice_id:invoiceId});
  if(!freshStatus.eligible){
   if(active?.invoiceId===invoiceId)await refresh(active);
   throw Error(freshStatus.hasImage?'This invoice already has a picture. Digital save is blocked.':'Only unpaid credit invoices can have a Digital Original.');
  }
  // Capture the server's latest actual invoice, rather than any stale device preview.
  const result=await api().rpc('bb_sales_history_detail_by_id',{p_invoice_id:invoiceId});
  const invoice=result?.invoice;
  if(!invoice||String(invoice.invoiceId)!==invoiceId||!eligibleLocal(invoice)){
   throw Error('Invoice has changed. Reopen its latest credit invoice detail.');
  }
  // Existing Invoice History renderer and image generator are the only image source.
  if(active?.invoiceId!==invoiceId||!document.getElementById('detailModal')?.classList.contains('show'))
   throw Error('Invoice preview is no longer open.');
  window.renderDetail(invoice);
  const digitalMessage='Save this CREDIT invoice preview as its Digital Original?\n\nUse this only when there is NO paper invoice. After saving, it will leave Pending Scan. An existing paper photo can never be overwritten here.';
  const digitalOk=window.bbConfirm
   ? await window.bbConfirm(digitalMessage,{title:'Save Digital Original',okText:'Save Digital Original',cancelText:'Cancel'})
   : window.confirm(digitalMessage);
  if(!digitalOk)return;
  btn.textContent='⏳ Capturing invoice…';
  const blob=await window.createHistoryInvoiceImage();
  if(blob.type!=='image/png'||!blob.size)throw Error('Could not create the invoice PNG.');
  const path=invoiceId+'/'+crypto.randomUUID()+'.png';
  btn.textContent='⏳ Uploading securely…';
  await storageRequest('/storage/v1/object/'+BUCKET+'/'+path,blob);
  uploadedPath=path;
  const saved=await api().rpc('bb_real_invoice_register_digital',
   {p_invoice_id:invoiceId,p_storage_path:path});
  if(!saved?.success)throw Error('Could not register the digital original.');
  uploadedPath='';
  ++serial; // Ignore any status check started before the successful registration.
  if(active?.invoiceId===invoiceId){
   btn.hidden=true;
   showStatus('✅ Digital Original Saved');
  }
 }catch(error){
  if(uploadedPath)await deleteOrphan(uploadedPath,invoiceId);
  alert(error.message||'Could not save the Digital Original.');
  if(active?.invoiceId===invoiceId)await refresh(active);
 }finally{
  busy=false;
  if(btn){btn.textContent=original;btn.disabled=false}
 }
}

// Digital archive is separate from "Save as Digital Original". Never register
// this file in bb_real_invoice_files or affect Pending for Scan.
function ensureArchiveButton(invoice){
 const anchor=button();
 if(!anchor)return;
 let btn=document.getElementById('bbArchiveSanghaPng');
 if(!btn){
  btn=document.createElement('button');
  btn.type='button';btn.id='bbArchiveSanghaPng';
  btn.className='history-action-btn history-save-btn';
  btn.textContent='📎 Archive PNG for Sangha';
  btn.addEventListener('click',archiveHistory);
  anchor.insertAdjacentElement('afterend',btn);
 }
 btn.hidden=!invoice?.invoiceId;
 btn.style.display=btn.hidden?'none':'';
 btn.disabled=archiveBusy;
}
async function archiveRequest(invoice,action,image,revision){
 const access=await auth();
 const form=new FormData();
 form.append('invoice_id',String(invoice.invoiceId));
 form.append('source','history');form.append('action',action);
 const metadata={invoiceNo:invoice.invoiceNo,invoiceDate:invoice.invoiceDate,customer:invoice.customer,currency:invoice.currency,grandTotal:invoice.grandTotal,amountPaid:invoice.amountPaid,outstanding:invoice.outstanding};
 form.append('metadata',JSON.stringify(metadata));
 if(revision)form.append('revision',revision);
 if(image)form.append('image',image,'invoice.png');
 const res=await fetch(HOST+'/functions/v1/bb-invoice-png-archive',{method:'POST',headers:{apikey:KEY,Authorization:'Bearer '+access},body:form,signal:AbortSignal.timeout(25000)});
 const result=await res.json().catch(()=>({}));
 if(!res.ok||result.success!==true)throw Error(result.message||'Invoice PNG archive failed');
 return result;
}
async function joinPages(pages){
 if(!Array.isArray(pages)||!pages.length||pages.some(b=>!(b instanceof Blob)||b.type!=='image/png'||!b.size))throw Error('No invoice PNG available');
 if(pages.length===1)return pages[0]; // preserve the exact source bytes
 const bitmaps=[];
 try{
  for(const page of pages)bitmaps.push(await createImageBitmap(page));
  const width=Math.max(...bitmaps.map(b=>b.width)),height=bitmaps.reduce((n,b)=>n+b.height,0);
  if(width*height>50000000)throw Error('Invoice is too large to join into one PNG');
  const canvas=document.createElement('canvas');canvas.width=width;canvas.height=height;
  const ctx=canvas.getContext('2d');ctx.fillStyle='#fff';ctx.fillRect(0,0,width,height);
  let y=0;for(const image of bitmaps){ctx.drawImage(image,0,y);y+=image.height;}
  // All pages are copied at their original pixel dimensions. PNG is lossless.
  return await new Promise((ok,fail)=>canvas.toBlob(b=>b?ok(b):fail(Error('Could not export PNG')),'image/png'));
 }finally{for(const image of bitmaps)image.close();}
}
async function archiveHistory(){
 if(archiveBusy||!active?.invoiceId)return;
 const id=String(active.invoiceId),btn=document.getElementById('bbArchiveSanghaPng');
 archiveBusy=true;if(btn){btn.disabled=true;btn.textContent='⏳ Archiving PNG…'}
 try{
  const result=await api().rpc('bb_sales_history_detail_by_id',{p_invoice_id:id});
  const invoice=result?.invoice;
  if(!invoice||String(invoice.invoiceId)!==id||String(active?.invoiceId)!==id)throw Error('Invoice changed. Reopen the correct preview.');
  const prepared=await archiveRequest(invoice,'prepare');
  if(!prepared.revision)throw Error('Invoice revision unavailable');
  if(String(active?.invoiceId)!==id||!document.getElementById('detailModal')?.classList.contains('show'))throw Error('Preview is no longer open');
  window.renderDetail(invoice);
  if(typeof window.createHistoryInvoiceImages!=='function')throw Error('Invoice History image renderer unavailable');
  const pages=await window.createHistoryInvoiceImages();
  const image=await joinPages(pages);
  if(image.size>16777216)throw Error('Invoice PNG exceeds 16 MiB');
  if(String(active?.invoiceId)!==id)throw Error('Invoice selection changed');
  await archiveRequest(invoice,'archive',image,prepared.revision);
  if(btn&&String(active?.invoiceId)===id)btn.textContent='✅ PNG archived — return to Sangha';
  const message='Saved the original-quality digital PNG. Return to Sangha and tap Get saved PNG. This did not change the real invoice or Pending for Scan.';
  if(window.bbAlert)await window.bbAlert(message,{title:'PNG Archived'});else window.alert(message);
 }catch(e){window.alert(e?.message||'Could not archive the digital invoice.');if(btn)btn.textContent='📎 Archive PNG for Sangha';}
 finally{archiveBusy=false;if(btn)btn.disabled=false;}
}
window.BBDigitalOriginal={refresh,save};
// Attach only AFTER the core history page has initialized. A failure in this
// optional feature must never stop the invoice list or the normal preview.
function attachToHistory(){
 const original=window.renderDetail;
 if(typeof original!=='function'||original.__bbDigitalWrapped)return false;
 const wrapped=function(invoice){
  const result=original.apply(this,arguments);
  Promise.resolve().then(()=>refresh(invoice)).catch(e=>console.warn('Digital Original:',e));
  return result;
 };
 wrapped.__bbDigitalWrapped=true;
 window.renderDetail=wrapped;
 return true;
}
if(!attachToHistory()){
 document.addEventListener('DOMContentLoaded',attachToHistory,{once:true});
}

})();