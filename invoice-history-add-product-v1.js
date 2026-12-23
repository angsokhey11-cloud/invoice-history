/* BIG BROTHER — shared Invoice History editor product picker.
   Data stays in the existing draft and authorized catalog/update RPCs. */
(function(){
'use strict';
if(window.BBHistoryEditProducts)return;
const EPS=0.000001;
const $=id=>document.getElementById(id);
const clean=v=>String(v??'').trim();
const num=v=>Number.isFinite(Number(v))?Number(v):0;
const esc=v=>clean(v).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#039;'}[c]));
const norm=v=>clean(v).normalize('NFKC').toLowerCase().replace(/[\s\-_.]/g,'');
const codeOf=item=>clean(item?.exactProductCode||item?.productCode);
const isService=p=>clean(p?.itemType).toUpperCase()==='SERVICE'||p?.trackStock===false||clean(p?.trackStock).toLowerCase()==='false';
const svg=paths=>'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">'+paths+'</svg>';
const trash=svg('<path d="M3 6h18M9 6V3h6v3M6 6l1 15h10l1-15M10 10v7m4-7v7"/>');
const undo=svg('<path d="M9 5 3 11l6 6M3 11h11a6 6 0 0 1 6 6"/>');
let catalog=[],catalogInvoiceId='',catalogCustomerId='',serial=0,inFlight=null,loading=false;
let draftInvoice=null,drafts=new WeakMap(),removedQty=new WeakMap();
let selected=null,active=0,shown=[],open=false,adding=false;
const adapter=()=>window.BBHistoryAdapter||window.BBHistoryAllAdapter||window.BBHistoryMobileAdapter;
const invoice=()=>typeof currentEditInvoice!=='undefined'?currentEditInvoice:null;
const currency=()=>clean($('editCurrency')?.value||invoice()?.currency||'USD').toUpperCase();
function rpc(name,args){const a=adapter();if(typeof a?.rpc!=='function')throw Error('Invoice History connection is unavailable.');return a.rpc(name,args)}
function customerId(){
 try{if(typeof window.syncEditCustomerSelection==='function')return clean(window.syncEditCustomerSelection());}catch(_){}
 return clean($('editCustomer')?.dataset?.customerId||invoice()?.customerId);
}
function setOpen(next){open=next;const list=$('editAddProductPicker');if(list)list.hidden=!open;$('editAddProductSearch')?.setAttribute('aria-expanded',String(open));if(!open)$('editAddProductSearch')?.removeAttribute('aria-activedescendant')}
function formatQty(n){return num(n).toLocaleString('en-US',{maximumFractionDigits:6})}
function draft(item){return drafts.get(item)||{qty:Math.max(0,num(item.qty)),price:Math.max(0,num(item.price??item.unitPrice))}}
function syncRows(){
 (invoice()?.items||[]).forEach((item,i)=>{
  const row=$('editItemsBody')?.querySelector('tr[data-edit-index="'+i+'"]');
  if(row)drafts.set(item,{qty:Math.max(0,num(row.querySelector('.edit-item-qty')?.value)),price:Math.max(0,num(row.querySelector('.edit-item-price')?.value))});
 });
}
function available(){
 syncRows();
 const used=new Set((invoice()?.items||[]).filter(x=>draft(x).qty>EPS).map(codeOf));
 const rows=catalog.filter(p=>!used.has(clean(p.productCode))&&(isService(p)||num(p.availableQty)>EPS));
 // Same company-managed order as Invoice Generator. Retain stable catalog order until the helper is ready.
 if(window.BBProductOrder?.compare)rows.sort(window.BBProductOrder.compare);
 return rows;
}
function priceFor(p){return currency()==='KHR'?num(p.priceKHR):num(p.priceUSD)}
function clearSelection(){selected=null;const p=$('editAddProductPrice');if(p)p.value=''}
function resetPicker(){selected=null;active=0;const q=$('editAddProductSearch');if(q)q.value='';const qty=$('editAddProductQty');if(qty)qty.value='1';const price=$('editAddProductPrice');if(price)price.value='';setOpen(false)}
function highlight(scroll=false){
 const list=$('editAddProductPicker');
 if(!list)return;
 [...list.querySelectorAll('[role=option]')].forEach((el,i)=>{const yes=i===active;el.classList.toggle('active',yes);el.setAttribute('aria-selected',String(yes));if(yes&&open){$('editAddProductSearch').setAttribute('aria-activedescendant',el.id);if(scroll)el.scrollIntoView({block:'nearest'})}});
}
function refreshPicker(reset=false){
 const list=$('editAddProductPicker'),label=$('editAddProductStockLabel'),input=$('editAddProductSearch');
 if(!list||!input)return;
 const rows=available(),q=norm(input.value);
 if(label)label.textContent=loading?'Loading…':rows.length+' available';
 shown=rows.filter(p=>!q||norm(p.productName).includes(q)||norm(p.productCode).includes(q)||norm(p.barcode).includes(q));
 if(reset)active=0;active=Math.min(active,Math.max(0,shown.length-1));
 list.innerHTML=shown.length?shown.map((p,i)=>'<button type="button" role="option" id="bbEditOption'+i+'" aria-selected="false" tabindex="-1" data-product-index="'+i+'" class="edit-picker-option"><span class="edit-picker-name">'+esc(p.productName||p.productCode)+'<small>'+esc([p.productCode,p.unit].filter(Boolean).join(' · '))+'</small></span><span class="edit-picker-stock">'+(isService(p)?'Service':esc(formatQty(p.availableQty))+' available')+'</span></button>').join(''):'<div class="edit-picker-empty">'+(loading?'Loading eligible products…':'No matching available products')+'</div>';
 highlight();
}
function choose(product){
 if(!product||!available().some(p=>clean(p.productCode)===clean(product.productCode)))return;
 selected=product;
 $('editAddProductSearch').value=clean(product.productName)||clean(product.productCode);
 $('editAddProductPrice').value=String(priceFor(product));
 setOpen(false);
 $('editAddProductQty').focus();$('editAddProductQty').select();
}
function exactProduct(value){
 const q=clean(value).toLowerCase(),rows=available();
 if(selected&&rows.some(x=>clean(x.productCode)===clean(selected.productCode))&&q===clean(selected.productName||selected.productCode).toLowerCase())return rows.find(x=>clean(x.productCode)===clean(selected.productCode));
 const matches=rows.filter(p=>[p.productCode,p.productName,p.barcode].some(v=>clean(v)&&clean(v).toLowerCase()===q));
 return matches.length===1?matches[0]:null;
}
function injectStyle(){
 if($('bbHistoryAddProductStyle'))return;
 const style=document.createElement('style');style.id='bbHistoryAddProductStyle';
 style.textContent=`
.edit-add-product{background:#f1f6fb;border:1px solid #cddfed;border-radius:8px;padding:10px}
.edit-add-product-title{display:flex;justify-content:space-between;align-items:center;gap:8px;color:#17457a;font-weight:700;font-size:12px;margin-bottom:7px}
.edit-add-product-title span:last-child{font-size:11px;font-weight:500;color:#5d7489}
.edit-add-product-row{display:grid;grid-template-columns:minmax(160px,1fr) minmax(65px,90px) minmax(85px,120px) auto;gap:8px;align-items:end}
.edit-add-field{min-width:0}
.edit-add-field label{display:block;margin-bottom:4px;color:#53697e;font-size:11px;font-weight:700}
.edit-add-field input{width:100%;min-width:0;box-sizing:border-box;border:1px solid #c6d7e6;border-radius:7px;padding:8px;font:inherit;font-size:13px;background:#fff}
.edit-add-field input:focus{outline:2px solid #b6d5f5;border-color:#5b9bd6}
.edit-add-field #editAddProductQty{text-align:center}
.edit-add-field #editAddProductPrice{text-align:right}
.edit-search-wrap{position:relative}
.edit-search-wrap input{padding-left:32px;padding-right:29px}
.edit-search-wrap>svg{position:absolute;left:9px;top:50%;width:15px;height:15px;transform:translateY(-50%);color:#597b9d;pointer-events:none}
.edit-picker-toggle{position:absolute;right:2px;top:2px;bottom:2px;border:0;background:transparent;border-radius:5px;color:#34658e;display:grid;place-items:center;width:25px;cursor:pointer}
.edit-picker-toggle svg,.edit-add-button svg{width:15px;height:15px}
.edit-picker-list[hidden]{display:none!important}
.edit-picker-list{grid-column:1/-1;grid-row:2;max-height:176px;overflow:auto;border:1px solid #c4d7e9;border-radius:7px;background:#fff;scrollbar-width:thin}
.edit-picker-option{display:flex;align-items:center;justify-content:space-between;text-align:left;gap:10px;width:100%;min-height:44px;padding:6px 9px;border:0;border-bottom:1px solid #e9eff5;background:white;color:#183d62;cursor:pointer;font:inherit;font-size:12px}
.edit-picker-option:last-child{border-bottom:0}.edit-picker-option.active,.edit-picker-option:hover{background:#e6f1fc}
.edit-picker-name{font-weight:600;min-width:0;overflow-wrap:anywhere}.edit-picker-name small{display:block;font-size:10px;color:#718499;font-weight:400;margin-top:2px}
.edit-picker-stock{white-space:nowrap;color:#18764f;font-size:11px;font-variant-numeric:tabular-nums;flex:none}
.edit-picker-empty{padding:12px;color:#6a7e92;font-size:12px}
.edit-add-button{height:35px;display:flex;gap:5px;align-items:center;justify-content:center;border:0;background:#17457a;color:white;border-radius:7px;padding:0 12px;font-size:12px;font-weight:700;cursor:pointer;white-space:nowrap}
.edit-add-button:disabled{opacity:.55;cursor:not-allowed}
.edit-add-help{margin-top:6px;color:#637c92;font-size:11px;line-height:1.35;min-height:14px}
.edit-action-col{text-align:center}
.edit-row-action{display:inline-flex;align-items:center;justify-content:center;width:29px;height:29px;border:1px solid #f0d4d8;border-radius:6px;background:#fff1f2;color:#b63b45;cursor:pointer;padding:4px}
.edit-row-action svg{width:16px;height:16px}
.edit-row-action.restore{background:#e9f4ff;color:#2164a1;border-color:#ccdef4}
.edit-added-badge{display:inline-block;margin-left:5px;padding:1px 4px;border-radius:4px;font-size:9px;line-height:1.4;background:#dbf2e4;color:#256745;vertical-align:middle;font-weight:600}
.edit-added-badge[hidden]{display:none!important}
.edit-removed-row .edit-added-badge{background:#f7dce0;color:#9a343e}
@media(max-width:720px){.edit-add-product{padding:8px}.edit-add-product-row{grid-template-columns:minmax(0,1fr) minmax(0,1.3fr) auto;gap:6px}.edit-add-product-main{grid-column:1/-1}.edit-picker-list{grid-row:2}.edit-add-field input{font-size:12px;padding:7px}.edit-search-wrap input{padding-left:30px;padding-right:28px}.edit-picker-option{font-size:11px;gap:6px}.edit-picker-stock{font-size:10px}.edit-add-button{height:32px;padding:0 8px}.edit-row-action{width:25px;height:25px}}
`;
 document.head.appendChild(style);
}
function ensureUi(){
 injectStyle();if($('editAddProductBox'))return;
 const wrap=document.querySelector('#editModal .edit-items-wrap');if(!wrap)return;
 const box=document.createElement('div');box.id='editAddProductBox';box.className='edit-add-product';
 box.innerHTML='<div class="edit-add-product-title"><span>Add Product</span><span id="editAddProductStockLabel"></span></div>'+
 '<div class="edit-add-product-row"><div class="edit-add-field edit-add-product-main"><label for="editAddProductSearch">Product name</label><div class="edit-search-wrap">'+svg('<circle cx="10.5" cy="10.5" r="6.5"/><path d="m16 16 5 5"/>')+'<input id="editAddProductSearch" role="combobox" aria-autocomplete="list" aria-expanded="false" aria-controls="editAddProductPicker" autocomplete="off" placeholder="Search name, code or barcode"><button class="edit-picker-toggle" type="button" aria-label="Show available products">'+svg('<path d="m6 9 6 6 6-6"/>')+'</button></div></div>'+
 '<div id="editAddProductPicker" class="edit-picker-list" role="listbox" aria-label="Available products" hidden></div>'+
 '<div class="edit-add-field"><label for="editAddProductQty">Qty</label><input id="editAddProductQty" type="number" min="0" step="0.01" inputmode="decimal" value="1"></div>'+
 '<div class="edit-add-field"><label for="editAddProductPrice">Unit Price</label><input id="editAddProductPrice" type="number" min="0" step="0.0001" inputmode="decimal"></div>'+
 '<button id="editAddProductBtn" class="edit-add-button" type="button">'+svg('<path d="M12 5v14M5 12h14"/>')+'Add</button></div>'+
 '<div id="editAddProductHelp" class="edit-add-help" role="status"></div>';
 // On desktop keep the picker below the single compact entry row.
 wrap.parentNode.insertBefore(box,wrap);
 const q=$('editAddProductSearch'),list=$('editAddProductPicker');
 q.addEventListener('focus',()=>{if(!selected){setOpen(true);refreshPicker(true)}});
 q.addEventListener('click',()=>{if(!selected&&!open){setOpen(true);refreshPicker(true)}});
 q.addEventListener('input',()=>{clearSelection();setOpen(true);refreshPicker(true)});
 q.addEventListener('keydown',e=>{
  if(e.key==='Escape'&&open){e.preventDefault();e.stopPropagation();setOpen(false);return}
  if(e.key==='ArrowDown'||e.key==='ArrowUp'){
   e.preventDefault();if(!open){setOpen(true);refreshPicker(true)}else if(shown.length)active=(active+(e.key==='ArrowDown'?1:-1)+shown.length)%shown.length;
   highlight(true);
  }else if(e.key==='Enter'&&open){e.preventDefault();e.stopPropagation();if(shown[active])choose(shown[active])}
 });
 box.querySelector('.edit-picker-toggle').addEventListener('click',()=>{if(open){setOpen(false);return}selected=null;q.value='';clearSelection();q.focus();setOpen(true);refreshPicker(true)});
 list.addEventListener('mousedown',e=>e.preventDefault());
 list.addEventListener('click',e=>{const btn=e.target.closest('[data-product-index]');if(btn)choose(shown[Number(btn.dataset.productIndex)])});
 document.addEventListener('click',e=>{if(open&&!box.contains(e.target))setOpen(false)});
 for(const id of ['editAddProductQty','editAddProductPrice'])$(id).addEventListener('keydown',e=>{if(e.key==='Enter'){e.preventDefault();addProduct()}});
 $('editAddProductBtn').addEventListener('click',addProduct);
 $('editCurrency').addEventListener('change',()=>{if(selected)$('editAddProductPrice').value=String(priceFor(selected))});
 $('editItemsBody').addEventListener('input',()=>{syncRows();refreshPicker()});
 $('editItemsBody').addEventListener('click',e=>{
  const btn=e.target.closest('[data-edit-remove]');if(!btn)return;
  const i=Number(btn.dataset.editRemove),item=invoice()?.items?.[i];if(!item)return;
  syncRows();const state=draft(item);
  if(item._historyAdded){invoice().items.splice(i,1)}
  else if(state.qty>EPS){removedQty.set(item,state.qty);drafts.set(item,{...state,qty:0})}
  else {drafts.set(item,{...state,qty:removedQty.get(item)||Math.max(0,num(item.qty))});removedQty.delete(item)}
  renderRows();refreshPicker();notifyRowsChanged();
 });
}
function notifyRowsChanged(){
 window.recalcEditInvoice?.();
 // Preserve the registered-wallet listener for amount changes caused by add/remove.
 $('editItemsBody')?.dispatchEvent(new Event('input',{bubbles:true}));
}
function clearCatalog(){++serial;catalog=[];catalogInvoiceId='';catalogCustomerId='';inFlight=null;loading=false}
async function loadCatalog(force=false){
 ensureUi();const inv=invoice();if(!inv?.invoiceId)return [];
 const id=clean(inv.invoiceId),customer=customerId(),key=id+'|'+customer;
 if(!force&&catalogInvoiceId===id&&catalogCustomerId===customer&&!loading)return catalog;
 if(!force&&inFlight?.key===key)return inFlight.promise;
 const token=++serial;loading=true;catalog=[];catalogInvoiceId='';catalogCustomerId='';clearSelection();
 $('editAddProductBtn').disabled=true;$('editAddProductHelp').textContent='Loading available products…';refreshPicker(true);
 const promise=(async()=>{
  try{
   const data=await rpc('bb_sales_history_edit_product_catalog',{p_invoice_id:id,p_customer_id:customer||null});
   if(token!==serial||invoice()!==inv||customerId()!==customer)return [];
   catalog=Array.isArray(data?.products)?data.products:[];catalogInvoiceId=id;catalogCustomerId=customer;loading=false;
   $('editAddProductHelp').textContent=data?.batchId?'Source: '+data.batchId:'Source: original warehouse';
   refreshPicker(true);
   // The shared order module caches its read per signed-in user; catalog remains the eligibility authority.
   if(!window.BBProductOrder&&location.protocol.startsWith('http')){
    import('../big-brother-products-editor/company-product-order.js?v=20261221-order1').then(()=>window.BBProductOrder?.ready()).then(()=>{if(token===serial)refreshPicker(true)}).catch(()=>{});
   }else window.BBProductOrder?.ready?.().then(()=>{if(token===serial)refreshPicker(true)}).catch(()=>{});
   return catalog;
  }catch(e){
   if(token===serial){catalog=[];loading=false;$('editAddProductHelp').textContent=e.message||String(e);refreshPicker(true)}
   throw e;
  }finally{if(token===serial){inFlight=null;loading=false;$('editAddProductBtn').disabled=adding}}
 })();
 inFlight={key,promise};return promise;
}
function buildDirectAllocation(product,qty){
 qty=Math.max(0,num(qty));if(qty<=EPS)return [];
 const purchased=Math.min(qty,Math.max(0,num(product?.purchasedAvailableQty)));
 const zero=Math.min(qty-purchased,Math.max(0,num(product?.zeroCostAvailableQty)));
 if(qty-purchased-zero>EPS)return [];
 return [...(purchased>EPS?[{source:'PURCHASED',qty:purchased}]:[]),...(zero>EPS?[{source:'ZERO_COST',qty:zero}]:[])];
}
async function addProduct(){
 if(adding)return;const inv=invoice();if(!inv?.invoiceId)return;
 adding=true;const btn=$('editAddProductBtn');btn.disabled=true;
 try{
  await loadCatalog(false);
  if(inv!==invoice()||catalogInvoiceId!==clean(inv.invoiceId)||catalogCustomerId!==customerId())return;
  const product=exactProduct($('editAddProductSearch').value);
  if(!product){alert('Select one exact product from the available list.');setOpen(true);$('editAddProductSearch').focus();refreshPicker(true);return}
  const qty=Math.max(0,num($('editAddProductQty').value));
  if(qty<=EPS){alert('Quantity must be greater than 0.');$('editAddProductQty').focus();return}
  const service=isService(product);
  if(!service&&qty>num(product.availableQty)+EPS){alert(product.productName+': quantity exceeds available stock ('+formatQty(product.availableQty)+').');return}
  const priceText=clean($('editAddProductPrice').value),price=priceText?Math.max(0,num(priceText)):priceFor(product);
  const batch=!!clean(inv.batchId||inv.batchNumber);
  const allocation=service||batch?null:buildDirectAllocation(product,qty);
  if(!service&&!batch&&!allocation?.length){alert(product.productName+': current Warehouse stock cannot cover this quantity.');return}
  syncRows();
  inv.items=inv.items||[];inv.items.push({lineId:'',_historyAdded:true,entryType:'EXACT',exactProductCode:clean(product.productCode),productCode:clean(product.productCode),productName:clean(product.productName)||clean(product.productCode),productBarcode:clean(product.barcode),barcode:clean(product.barcode),unit:clean(product.unit),itemType:service?'SERVICE':'PRODUCT',trackStock:!service,qty,price,unitPrice:price,stockAllocation:allocation,_editCatalogProduct:product});
  resetPicker();renderRows();refreshPicker();notifyRowsChanged();
  $('editAddProductSearch').focus();setOpen(false);
 }catch(e){alert(e?.message||String(e))}
 finally{adding=false;if(btn)btn.disabled=loading}
}
function markRow(row,qty,price){
 const item=invoice()?.items?.[Number(row.dataset.editIndex)];if(!item)return;
 const originalQty=num(item.qty),originalPrice=num(item.price??item.unitPrice);
 row.querySelector('.edit-item-qty')?.classList.toggle('edit-changed',!item._historyAdded&&Math.abs(qty-originalQty)>EPS);
 row.querySelector('.edit-item-price')?.classList.toggle('edit-changed',!item._historyAdded&&Math.abs(price-originalPrice)>EPS);
 const gone=!item._historyAdded&&qty<=EPS;row.classList.toggle('edit-removed-row',gone);
 const action=row.querySelector('[data-edit-remove]');
 if(action&&!item._historyAdded){action.classList.toggle('restore',gone);action.innerHTML=gone?undo:trash;action.title=gone?'Restore original product':'Remove product';action.setAttribute('aria-label',action.title)}
 const badge=row.querySelector('.edit-removal-badge');if(badge)badge.hidden=!gone;
}
function renderRows(){
 const body=$('editItemsBody'),inv=invoice();if(!body||!inv)return;
 body.innerHTML=(inv.items||[]).map((item,i)=>{
  const d=draft(item),added=item._historyAdded===true;
  const label=item.productName||codeOf(item),meta=[codeOf(item),item.unit,item.productBarcode||item.barcode].filter(Boolean).join(' · ');
  return '<tr data-edit-index="'+i+'" class="'+(added?'edit-new-row':'')+'"><td class="edit-row-number">'+(i+1)+'</td><td><span class="edit-name">'+esc(label)+(added?'<small class="edit-added-badge">NEW</small>':'<small class="edit-added-badge edit-removal-badge" hidden>REMOVED</small>')+'</span><small class="edit-meta">'+esc(meta)+'</small>'+(item.productNote?'<small class="edit-meta">'+esc(item.productNote)+'</small>':'')+'</td>'+
  '<td><input class="edit-item-qty" type="number" min="0" step="0.01" aria-label="Qty '+esc(label)+'" value="'+d.qty+'" oninput="recalcEditInvoice()"></td>'+
  '<td><input class="edit-item-price" type="number" min="0" step="0.0001" aria-label="Unit price '+esc(label)+'" value="'+d.price+'" oninput="recalcEditInvoice()"></td><td class="money edit-item-total"></td>'+
  '<td class="edit-action-col"><button type="button" data-edit-remove="'+i+'" class="edit-row-action" aria-label="Remove product" title="Remove product">'+trash+'</button></td></tr>';
 }).join('');
 window.recalcEditInvoice?.();
}
function render(inv){
 if(inv!==draftInvoice){draftInvoice=inv;drafts=new WeakMap();removedQty=new WeakMap();clearCatalog();resetPicker()}
 ensureUi();renderRows();
}
function patchPayload(){
 if(typeof window.buildEditPayload!=='function'||window.buildEditPayload.__bbAddProductWrapped)return;
 const original=window.buildEditPayload,wrapped=function(){
  const payload=original.apply(this,arguments);
  if(!payload||!Array.isArray(payload.items)||!invoice())return payload;
  for(const item of invoice().items||[]){
   if(!item?._historyAdded)continue;
   const row=payload.items.find(x=>!clean(x.lineId)&&clean(x.productCode)===codeOf(item));if(!row)continue;
   const product=item._editCatalogProduct||catalog.find(p=>clean(p.productCode)===codeOf(item));
   if(isService(product))row.stockAllocation=null;
   else if(!clean(invoice().batchId||invoice().batchNumber))row.stockAllocation=buildDirectAllocation(product,row.qty);
  }
  return payload;
 };
 wrapped.__bbAddProductWrapped=true;window.buildEditPayload=wrapped;
}
function patchOpen(){
 if(typeof window.openEditInvoice!=='function'||window.openEditInvoice.__bbAddProductWrapped)return;
 const original=window.openEditInvoice,wrapped=async function(){
  clearCatalog();resetPicker();
  const result=await original.apply(this,arguments);
  ensureUi();if(invoice())try{await loadCatalog(true)}catch(_){}
  return result;
 };wrapped.__bbAddProductWrapped=true;window.openEditInvoice=wrapped;
}
function patchCustomerChange(){
 const input=$('editCustomer');if(!input||input.dataset.bbAddProductWatch==='1')return;
 input.dataset.bbAddProductWatch='1';input.addEventListener('change',()=>{resetPicker();loadCatalog(true).catch(()=>{})});
}
function boot(){ensureUi();patchOpen();patchPayload();patchCustomerChange();setTimeout(()=>{patchOpen();patchPayload();patchCustomerChange()},250)}
window.BBHistoryEditProducts={render,markRow};
window.BB_INVOICE_HISTORY_ADD_PRODUCT_BUILD='20261223-editor-v2';
if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',boot,{once:true});else boot();
})();
