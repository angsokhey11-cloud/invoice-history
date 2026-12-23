
(function(){
  'use strict';
  const $=id=>document.getElementById(id);
  const esc=v=>String(v??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const fmt=v=>Number(v||0).toLocaleString('en-US',{maximumFractionDigits:6});
  const date=v=>{if(!v)return '—';const d=new Date(String(v).slice(0,10)+'T00:00:00Z');if(!Number.isFinite(+d))return '—';return new Intl.DateTimeFormat('en-GB',{day:'2-digit',month:'short',year:'numeric',timeZone:'UTC'}).format(d).replace(/ /g,'-')};
  const moment=v=>{const d=new Date(v);return Number.isFinite(+d)?new Intl.DateTimeFormat('en-GB',{day:'2-digit',month:'short',year:'numeric',hour:'2-digit',minute:'2-digit',hour12:false,timeZone:'Asia/Phnom_Penh'}).format(d):'—'};
  const bucket=v=>({'BATCH_PENDING':'Batch · Purchased','BATCH_ZERO_COST':'Batch · Zero-cost','WAREHOUSE_GOOD':'Warehouse · Purchased','WAREHOUSE_ZERO_COST':'Warehouse · Zero-cost'}[v]||String(v||'—'));
  function adapter(){const a=window.BBHistoryAdapter||window.BBHistoryAllAdapter||window.BBHistoryMobileAdapter;if(!a?.rpc)throw Error('Invoice History connection is not ready.');return a}
  const rpc=(name,args)=>adapter().rpc(name,args);
  let panel=null, busy=false, serial=0, canCancel=false;
  async function refreshAccess(){try{const p=await rpc('bb_sales_history_cancel_access_v1',{});canCancel=p?.canCancel===true;const b=$('bbCancelArchiveBtn');if(b)b.hidden=p?.canView!==true;}catch(e){canCancel=false;const b=$('bbCancelArchiveBtn');if(b)b.hidden=true;console.warn('Cancellation access check:',e)}}
  const style=document.createElement('style');
  style.textContent=`
    #bbCancelDialog{border:1px solid #d1deec;border-radius:13px;padding:0;width:min(760px,calc(100vw - 24px));max-height:calc(100dvh - 24px);color:#18324e;background:#fff;box-shadow:0 16px 60px #0b28454d;overflow:auto;font-family:Arial,"Noto Sans Khmer",sans-serif}
    #bbCancelDialog::backdrop{background:#172f486f}
    #bbCancelDialog header{position:sticky;top:0;z-index:2;background:#f3f7fb;display:flex;align-items:center;justify-content:space-between;gap:14px;padding:14px 17px;border-bottom:1px solid #dce5ee}
    #bbCancelDialog h2{font-size:18px;color:#194978;margin:0}
    #bbCancelDialog h3{font-size:14px;margin:16px 0 8px;color:#194978}
    #bbCancelDialog .body{padding:14px 17px 18px}
    #bbCancelDialog .kv{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:10px 18px;padding:12px;background:#f6f9fc;border:1px solid #e1e7ee;border-radius:8px}
    #bbCancelDialog .kv b{font-size:12px;display:block;color:#62758b;margin-bottom:3px}
    #bbCancelDialog .kv span{overflow-wrap:anywhere;font-size:14px}
    #bbCancelDialog .tablebox{overflow-x:auto;border:1px solid #e1e7ee;border-radius:7px}
    #bbCancelDialog table{width:100%;border-collapse:collapse;font-size:12px;background:white}
    #bbCancelDialog th{white-space:nowrap;background:#edf3f9;text-align:left;color:#51667e}
    #bbCancelDialog td,#bbCancelDialog th{padding:8px;border-bottom:1px solid #e1e7ee}
    #bbCancelDialog td.num{text-align:right;font-variant-numeric:tabular-nums}
    #bbCancelDialog .actions{display:flex;justify-content:flex-end;flex-wrap:wrap;gap:8px;margin-top:14px}
    #bbCancelDialog button{font:inherit;font-size:13px;border:1px solid #c9d7e5;border-radius:7px;background:#fff;color:#194978;padding:8px 12px;cursor:pointer}
    #bbCancelDialog button.danger{background:#bd303b;border-color:#bd303b;color:white;font-weight:bold}
    #bbCancelDialog button:disabled{opacity:.5;cursor:not-allowed}
    #bbCancelDialog button.link{background:#eef5fc;color:#174578;border-color:#c6d9ec}
    #bbCancelDialog .warning{background:#fff1f1;color:#9c2530;border:1px solid #f1ced2;padding:10px 12px;border-radius:7px;margin:10px 0;white-space:pre-line;font-size:13px}
    #bbCancelDialog .ok{background:#f0f8f2;border:1px solid #c9e6ce;color:#22603b;padding:10px;border-radius:7px;font-size:13px}
    #bbCancelDialog label{display:block;color:#4b6079;font-size:12px;font-weight:bold;margin:12px 0 5px}
    #bbCancelDialog input,#bbCancelDialog textarea{box-sizing:border-box;width:100%;font:inherit;font-size:14px;border:1px solid #c9d7e5;border-radius:7px;padding:9px 10px;background:#fff;color:#18324e}
    #bbCancelDialog .small{color:#687b90;font-size:12px;line-height:1.4;margin:6px 0}
    #bbCancelArchiveBtn[hidden]{display:none!important}#bbCancelDialog [hidden]{display:none!important}#bbCancelArchiveBtn{padding:7px 10px;font-size:12px;white-space:nowrap}
    @media(max-width:580px){#bbCancelDialog{width:calc(100vw - 12px);max-height:calc(100dvh - 12px)}#bbCancelDialog .body{padding:11px}#bbCancelDialog header{padding:11px}#bbCancelDialog h2{font-size:15px}#bbCancelDialog .kv{gap:8px;padding:9px}#bbCancelDialog .kv span{font-size:12px}#bbCancelDialog td,#bbCancelDialog th{padding:7px 5px;font-size:11px}}
  `;
  document.head.appendChild(style);
  function open(title){
    if(!panel){
      panel=document.createElement('dialog');panel.id='bbCancelDialog';panel.setAttribute('aria-labelledby','bbCancelTitle');
      panel.innerHTML='<header><h2 id="bbCancelTitle"></h2><button type="button" id="bbCancelClose" aria-label="Close">Close</button></header><div class="body" id="bbCancelBody"></div>';
      document.body.appendChild(panel);
      $('bbCancelClose').onclick=()=>{if(!busy){++serial;panel.close()}};
      panel.addEventListener('cancel',e=>{if(busy)e.preventDefault();else ++serial});
    }
    $('bbCancelTitle').textContent=title;
    $('bbCancelBody').textContent='Loading…';
    if(!panel.open)panel.showModal();
    return ++serial;
  }
  function error(e){$('bbCancelBody').innerHTML='<div class="warning" role="alert">'+esc(e?.message||e)+'</div>'}
  function kv(pairs){return '<div class="kv">'+pairs.map(([k,v])=>'<div><b>'+esc(k)+'</b><span>'+esc(v??'—')+'</span></div>').join('')+'</div>'}
  function table(head,rows){
    if(!rows.length)return '<p class="small">None</p>';
    return '<div class="tablebox"><table><thead><tr>'+head.map(x=>'<th>'+esc(x)+'</th>').join('')+'</tr></thead><tbody>'+
      rows.map(r=>'<tr>'+r.map(v=>'<td>'+esc(v)+'</td>').join('')+'</tr>').join('')+'</tbody></table></div>';
  }
  function stockRows(moves,archive=false){return (moves||[]).map(x=>[x.productName||x.product_name_snapshot||x.productCode||x.product_code,fmt(x.qty),bucket(x.bucket||x.from_bucket),x.location||x.from_location_code||'—',date(x.expiry||x.expiry_date)])}
  async function start(invoiceNo,invoiceId){
    if(busy)return;
    if(!canCancel){await refreshAccess();if(!canCancel){alert('Invoice History Cancel permission is required.');return}}
    if(!invoiceId){alert('A verified invoice ID is required. Refresh Invoice History and try again.');return}
    if(new URLSearchParams(location.search).get('workspace')==='1'){alert('Cancel invoices from Invoice History.');return}
    const token=open('Cancel Invoice');
    try{
      const p=await rpc('bb_sales_history_cancel_preview_v1',{p_invoice_id:String(invoiceId)});
      if(token!==serial||!panel.open)return;
      if(String(p.invoiceId)!==String(invoiceId)||String(p.invoiceNo)!==String(invoiceNo))throw Error('Invoice identity changed. Refresh Invoice History.');
      const blockers=Array.isArray(p.blockers)?p.blockers:[];
      const can=p.eligibleForReview===true&&blockers.length===0&&!!p.previewToken;
      const currency=String(p.currency||'');
      let body=kv([
        ['Invoice no.',p.invoiceNo],['Customer',p.customer],['Date',date(p.invoiceDate)],['Location',p.location],
        ['Stock destination',p.batchId?String(p.batchId)+' · '+String(p.batchStatus||''):'Original warehouse'],
        ['Invoice total',currency+' '+fmt(p.grandTotal)],['Payment to reverse',currency+' '+fmt(p.amountPaid)],['A/R to remove',currency+' '+fmt(p.outstanding)]
      ]);
      body+='<h3>Restore stock · '+esc(fmt(p.stockQty))+'</h3>'+table(['Product','Qty','Original source','Location','Expiry'],stockRows(p.stockMoves));
      body+='<h3>Reverse original payments</h3>'+table(['Method','Amount','Bank transaction'],(p.payments||[]).map(x=>[x.method,String(x.currency||'')+' '+fmt(x.amount),x.transactionId||'—']));
      if((p.walletReleases||[]).length)body+='<h3>Restore verified bank balance</h3>'+table(['Receipt','Release amount'],p.walletReleases.map(x=>[x.transactionId,x.currency+' '+fmt(x.amount)]));
      if(blockers.length)body+='<div class="warning" role="alert"><b>Cancellation blocked</b><br>'+blockers.map(esc).join('<br>')+'</div>';
      if(can){
        if(Number(p.originalPhotoCount)>0)body+='<div class="warning"><b>Original invoice photo</b><br>'+esc(fmt(p.originalPhotoCount))+' original or previous scan file(s) will be permanently deleted from storage after cancellation succeeds. Verification and file metadata remain in the cancellation audit.</div>';
        body+='<div class="ok">The original transaction data will be preserved in Cancelled Invoices. Its active stock and payment postings will be reversed, and the paper number can be reused. Any unsubmitted cash posting will be removed from expected collection; this does not itself transfer physical money.</div>'+
          '<label for="bbCancelReason">Cancellation reason</label><textarea id="bbCancelReason" rows="3" maxlength="500" placeholder="Why was this invoice incorrect?"></textarea>'+
          '<label for="bbCancelNumber">Type the invoice number to confirm</label><input id="bbCancelNumber" placeholder="'+esc(p.invoiceNo)+'" autocomplete="off">'+
          '<div id="bbCancelError" role="alert" class="warning" hidden></div>'+
          '<div class="actions"><button type="button" id="bbCancelBack">Back</button><button type="button" class="danger" id="bbCancelSubmit" disabled>Cancel Invoice</button></div>';
      }else body+='<div class="actions"><button type="button" id="bbCancelBack">Close</button></div>';
      $('bbCancelBody').innerHTML=body;
      $('bbCancelBack').onclick=()=>{if(!busy){++serial;panel.close()}};
      if(!can)return;
      const update=()=>{$('bbCancelSubmit').disabled=busy||$('bbCancelReason').value.trim().length<3||$('bbCancelNumber').value.trim().toLowerCase()!==String(p.invoiceNo).trim().toLowerCase()};
      $('bbCancelReason').oninput=update;$('bbCancelNumber').oninput=update;
      $('bbCancelSubmit').onclick=async()=>{
        if(busy||$('bbCancelSubmit').disabled)return;
        busy=true;update();$('bbCancelClose').disabled=true;$('bbCancelBack').disabled=true;$('bbCancelSubmit').textContent='Cancelling…';
        const args={p_invoice_id:String(invoiceId),p_preview_token:p.previewToken,p_confirm_invoice_no:$('bbCancelNumber').value.trim(),p_reason:$('bbCancelReason').value.trim()};
        try{
          const result=await rpc('bb_sales_history_cancel_invoice_v1',args);
          if(!result?.success||String(result.invoiceId)!==String(invoiceId))throw Error('Cancellation was not confirmed. Check Cancelled Invoices before retrying.');
          try{if(typeof removeHistoryDetailCache==='function')removeHistoryDetailCache(invoiceNo,invoiceId)}catch(_){}
          $('bbCancelBody').innerHTML='<div class="ok"><b>Invoice '+esc(invoiceNo)+' cancelled.</b><br>Original stock and payment evidence is preserved. The invoice number is available for a replacement.'+(Number(result.effects?.originalPhotoCount??p.originalPhotoCount)>0?' Original photo removal is queued; check Cancelled Invoice for cleanup status.':'')+'</div><div class="actions"><button type="button" id="bbCancelDone">Done</button><button type="button" class="link" id="bbCancelView">View Cancelled Invoice</button></div>';
          $('bbCancelDone').onclick=()=>panel.close();$('bbCancelView').onclick=()=>detail(invoiceId);
          try{if(typeof loadInvoices==='function')await loadInvoices({force:true})}catch(e){console.warn('Invoice History refresh after cancellation:',e)}
        }catch(e){
          const msg=$('bbCancelError');if(msg){msg.hidden=false;msg.textContent=e.message||'Cancellation failed. No success was confirmed.'}
          if($('bbCancelSubmit')){$('bbCancelSubmit').textContent='Cancel Invoice';$('bbCancelBack').disabled=false}
        }finally{
          busy=false;$('bbCancelClose').disabled=false;if($('bbCancelSubmit'))update();
        }
      };
    }catch(e){if(token===serial&&panel.open)error(e)}
  }
  async function history(search='',offset=0){
    if(busy)return;
    const token=open('Cancelled Invoices');
    $('bbCancelBody').innerHTML='<label for="bbArchiveSearch">Invoice number or customer</label><div style="display:flex;gap:8px"><input id="bbArchiveSearch" placeholder="Search cancelled history"><button type="button" id="bbArchiveGo">Search</button></div><div id="bbArchiveResults" style="margin-top:12px">Loading…</div>';
    $('bbArchiveSearch').value=search;
    $('bbArchiveGo').onclick=()=>history($('bbArchiveSearch').value.trim(),0);
    $('bbArchiveSearch').onkeydown=e=>{if(e.key==='Enter'){$('bbArchiveGo').click()}};
    try{
      const data=await rpc('bb_sales_history_cancelled_list_v1',{p_query:search,p_limit:50,p_offset:offset});
      if(token!==serial||!panel.open)return;
      const rows=Array.isArray(data.invoices)?data.invoices:[];
      if(!rows.length){$('bbArchiveResults').innerHTML='<p class="small">No cancelled invoices found.</p>';return}
      $('bbArchiveResults').innerHTML='<div class="tablebox"><table><thead><tr><th>Invoice no.</th><th>Customer</th><th>Date</th><th>Location</th><th>Cancelled</th><th>View</th></tr></thead><tbody>'+
        rows.map((r,n)=>'<tr><td>'+esc(r.invoiceNo)+'</td><td>'+esc(r.customer)+'</td><td>'+esc(date(r.invoiceDate))+'</td><td>'+esc(r.locationCode)+'</td><td>'+esc(moment(r.cancelledAt))+'</td><td><button type="button" class="link" data-bb-row="'+n+'">View</button></td></tr>').join('')+'</tbody></table></div>'+
        '<div class="actions">'+(offset>0?'<button id="bbArchivePrev" type="button">Previous</button>':'')+(rows.length===50?'<button id="bbArchiveNext" type="button">Next 50</button>':'')+'</div>';
      $('bbArchiveResults').querySelectorAll('[data-bb-row]').forEach(b=>b.onclick=()=>detail(rows[Number(b.dataset.bbRow)].invoiceId,search,offset));
      if($('bbArchivePrev'))$('bbArchivePrev').onclick=()=>history(search,Math.max(0,offset-50));
      if($('bbArchiveNext'))$('bbArchiveNext').onclick=()=>history(search,offset+50);
    }catch(e){if(token===serial&&panel.open)$('bbArchiveResults').innerHTML='<div class="warning" role="alert">'+esc(e.message||e)+'</div>'}
  }
  async function detail(invoiceId,search='',offset=0){
    if(busy)return;
    const token=open('Cancelled Invoice · Read-only');
    try{
      const d=await rpc('bb_sales_history_cancelled_detail_v1',{p_invoice_id:String(invoiceId)});
      if(token!==serial||!panel.open)return;
      const i=d.invoice||{};
      $('bbCancelBody').innerHTML='<div class="warning">CANCELLED · This invoice no longer affects active balances.</div>'+
        kv([['Invoice no.',d.invoiceNo],['Original system ID',d.invoiceId],['Customer',i.customer_name_snapshot],['Invoice date',date(i.invoice_date)],['Batch',i.batch_number||i.batch_id||'Direct sale'],['Location',i.location_code],['Original total',String(i.currency||'')+' '+fmt(i.grand_total)],['Original outstanding',String(i.currency||'')+' '+fmt(i.outstanding)],['Cancelled',moment(d.cancelledAt)],['Cancelled by',d.cancelledBy],['Reason',d.reason],['Original note',i.note||'—']])+
        '<h3>Original items</h3>'+table(['Product','Qty','Unit price','Total'],(d.lines||[]).map(l=>[l.product_name_snapshot||l.display_product_code,fmt(l.qty),fmt(l.unit_price),fmt(l.line_total)]))+
        '<h3>Original payments</h3>'+table(['Method','Amount','Bank reference'],(d.payments||[]).map(p=>[p.payment_method,String(p.currency||'')+' '+fmt(p.amount),p.transaction_id||'—']))+
        '<h3>Stock restored to original sources</h3>'+table(['Product','Qty','Original source','Location','Expiry'],stockRows(d.stockMovements,true))+
        '<h3>Cancellation record</h3>'+kv([['Stock movement',d.effects?.stockMovementId],['Stock restored',fmt(d.effects?.stockQty)],['A/R removed',String(i.currency||'')+' '+fmt(d.effects?.outstandingRemoved)]])+
        (Number(d.photoCleanup?.total)>0?'<h3>Original invoice photo cleanup</h3>'+kv([['Permanently deleted',fmt(d.photoCleanup.deleted)+' / '+fmt(d.photoCleanup.total)],['Status',Number(d.photoCleanup.pending)>0?'Pending storage cleanup · automatic retry':'Complete · original photos deleted']])+'<p class="small">Verification and file metadata are retained in the audit.</p>':'')+
        '<div class="actions"><button id="bbArchiveBack" type="button">Back to Cancelled Invoices</button></div>';
      $('bbArchiveBack').onclick=()=>history(search,offset);
    }catch(e){if(token===serial&&panel.open)error(e)}
  }
  window.BBInvoiceCancellation={start,history,detail,refreshAccess,canCancel:()=>canCancel};
})();
