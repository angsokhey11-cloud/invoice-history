const assert=require('node:assert/strict'),fs=require('fs'),path=require('path');
const {chromium}=require('playwright');
const read=p=>fs.readFileSync(path.join(__dirname,'..',p),'utf8');
const raw=read('legacy-google-v4.6.3.html');
const html=raw.replace(/<script\b[^>]*\bsrc=["'][^"']+["'][^>]*>\s*<\/script>/gi,'')
 .replace('if (window.top === window.self && !bbExactPreview)', 'if (false && window.top === window.self && !bbExactPreview)')
 .replace(/\(async function initializeInvoiceHistory\(\) \{[\s\S]*?\}\)\(\);/,'/* no live initialization in fixture */');
const fixtures=[
 {productCode:'A1',productName:'Ausfresh Milk 2L',availableQty:20,purchasedAvailableQty:12,zeroCostAvailableQty:8,priceUSD:3.9,priceKHR:16000,unit:'btl'},
 {productCode:'B1',productName:'Champei Melon 220ml',availableQty:50,purchasedAvailableQty:50,priceUSD:0.45,priceKHR:1800,unit:'btl'},
 {productCode:'B2',productName:'Champei Strawberry 220ml',availableQty:5,purchasedAvailableQty:5,priceUSD:0.47,priceKHR:1900,unit:'btl'},
 {productCode:'Z0',productName:'Out of stock',availableQty:0,priceKHR:100},
 {productCode:'L1',productName:'Original Milk',availableQty:2,purchasedAvailableQty:2,priceKHR:1750,unit:'btl'}
];
(async()=>{
 const browser=await chromium.launch({headless:true,args:['--no-sandbox'],...(process.env.CHROMIUM_PATH?{executablePath:process.env.CHROMIUM_PATH}:{})});
 try{
 for(const viewport of [{width:1280,height:800},{width:390,height:700}]){
  const page=await browser.newPage({viewport});const errors=[],dialogs=[];
  page.on('pageerror',e=>errors.push(e.message));page.on('dialog',async d=>{dialogs.push(d.message());await d.dismiss()});
  await page.route('**/*',r=>r.request().url()==='http://editor.test/'?r.fulfill({contentType:'text/html',body:html}):r.abort());
  await page.goto('http://editor.test/');
  assert.equal(await page.evaluate(()=>typeof window.openEditInvoice),'function',errors.join('; '));
  await page.evaluate(({fixtures})=>{
   window.__calls=[];window.__payloads=[];
   window.BBProductOrder={ready:()=>Promise.resolve(),compare:(a,b)=>['B2','B1','A1','L1'].indexOf(a.productCode)-['B2','B1','A1','L1'].indexOf(b.productCode)};
   window.BBHistoryAdapter={rpc:async(name,args)=>{window.__calls.push({name,args});if(name==='bb_sales_history_edit_product_catalog')return{products:fixtures};if(name==='bb_customer_bank_balance_list_v2')return[{transaction_id:'BANK-TEST-1',remaining_amount:200000,currency:'KHR',invoice_currency:'KHR',bank_name:'ABA'}];throw Error(name)}};
   getHistoryInvoice=async(no,id)=>({invoiceNo:no,invoiceId:id,invoiceDate:'2026-12-23',customer:'Test Shop',customerId:'TEST-CUST',locationCode:'PP-01',salesperson:'Test Staff',paymentMethod:'Credit',currency:'KHR',exchangeRate:4060,discount:0,amountPaid:0,grandTotal:168000,outstanding:168000,items:[{lineId:'LINE-1',productCode:'L1',exactProductCode:'L1',productName:'Original Milk',qty:96,price:1750,unit:'btl',stockAllocation:[{source:'PURCHASED',qty:96}]}]});
   populateEditLocationSelect=async()=>{document.getElementById('editLocationCode').innerHTML='<option value="PP-01">PP-01</option>'};
   populateEditCustomerOptions=async()=>{};
   syncEditCustomerSelection=()=> 'TEST-CUST';
   requireHistoryEditPermission=async()=>true;
   window.bbConfirm=async(message)=>{window.__confirmation=message;return false};
   postHistoryAction=async(...args)=>{window.__payloads.push(args);throw Error('No write allowed in fixture')};
  },{fixtures});
  await page.addScriptTag({path:path.join(__dirname,'../invoice-history-add-product-v1.js')});
  await page.addScriptTag({path:path.join(__dirname,'../invoice-history-registered-wallet-v1.js')});
  await page.evaluate(()=>openEditInvoice('INV-TEST','ID-TEST'));
  await page.waitForFunction(()=>document.getElementById('editAddProductStockLabel')?.textContent==='3 available');
  const name=page.locator('#editItemsBody .edit-name').first();assert.equal(await name.innerText(),'Original Milk');assert.equal(await page.locator('#editItemsBody tr').first().locator('.edit-removal-badge').isVisible(),false);
  assert.equal(await page.locator('#editGrandTotal').textContent(),'168,000 ៛');
  const save=page.locator('#editSaveBtn');const reachable=()=>save.evaluate(e=>{const r=e.getBoundingClientRect();return r.top>=0&&r.bottom<=innerHeight&&document.elementFromPoint(r.x+r.width/2,r.y+r.height/2)?.closest('#editSaveBtn')===e});
  assert(await reachable(),'Save is not reachable at initial scroll position');
  const search=page.locator('#editAddProductSearch');await search.click();
  assert.equal(await page.locator('#editAddProductPicker .edit-picker-option').count(),3);
  assert.match(await page.locator('#editAddProductPicker .edit-picker-option').first().textContent(),/Champei Strawberry/);
  await search.fill('champei');await page.keyboard.press('ArrowDown');await page.keyboard.press('Enter');
  assert.equal(await search.inputValue(),'Champei Melon 220ml');
  assert.equal(await page.locator('#editAddProductPrice').inputValue(),'1800');
  assert(await page.locator('#editAddProductQty').evaluate(e=>document.activeElement===e));
  await page.locator('#editItemsBody .edit-item-qty').first().fill('95');
  assert(await page.locator('#editItemsBody .edit-item-qty').first().evaluate(e=>e.classList.contains('edit-changed')));
  await page.locator('#editAddProductQty').fill('2');await page.locator('#editAddProductBtn').click();
  assert.equal(await page.locator('#editItemsBody tr').count(),2);
  assert.equal(await page.locator('#editGrandTotal').textContent(),'169,850 ៛');
  let payload=await page.evaluate(()=>buildEditPayload());
  assert.equal(payload.items[0].qty,95);assert.equal(payload.items[0].lineId,'LINE-1');
  assert.deepEqual(payload.items[1].stockAllocation,[{source:'PURCHASED',qty:2}]);
  assert.equal(await page.evaluate(()=>currentEditInvoice.items[0].qty),96,'original quantity mutated');
  assert.equal(await page.locator('#editGrandTotal').getAttribute('data-value'),'169850');
  await page.locator('#editItemsBody [data-edit-remove="0"]').click();
  assert.equal((await page.evaluate(()=>buildEditPayload())).items.length,1);
  assert(await page.locator('#editItemsBody .edit-removed-row').count());
  await page.locator('#editItemsBody [data-edit-remove="0"]').click();
  assert.equal((await page.evaluate(()=>buildEditPayload())).items[0].qty,95);
  await page.locator('#editItemsBody [data-edit-remove="1"]').click();
  assert.equal(await page.locator('#editItemsBody tr').count(),1);
  assert.equal(await page.locator('#editGrandTotal').textContent(),'166,250 ៛');
  await page.evaluate(()=>saveEditedInvoice());
  assert.match(await page.evaluate(()=>window.__confirmation),/Stock: rebuild/);
  assert.match(await page.evaluate(()=>window.__confirmation),/168,000 ៛ → 166,250 ៛/);
  assert.equal(await page.evaluate(()=>window.__payloads.length),0);
  await page.locator('#editPaymentMethod').selectOption('Bank');
  const use=page.locator('#bbInvoiceBankRows .bb-wallet-use');
  await use.waitFor();assert(await use.isEnabled(),'Formatted KHR total must remain a numeric wallet amount');
  await use.click();
  let bankPayload=await page.evaluate(()=>buildEditPayload());
  assert.equal(bankPayload.useRegisteredBankBalance,true);
  assert.equal(bankPayload.registeredBankTransactionId,'BANK-TEST-1');
  await page.locator('#editItemsBody .edit-item-qty').first().fill('94');
  assert.equal((await page.evaluate(()=>buildEditPayload())).useRegisteredBankBalance,undefined);
  await page.locator('#editPaymentMethod').selectOption('Credit');
  // Full currency display must never enter arithmetic in Cash + Bank.
  const method=page.locator('#editPaymentMethod'),cash=page.locator('#editSplitCashAmount'),bank=page.locator('#editSplitBankAmount');
  await method.selectOption('Cash + Bank');assert.equal(await cash.inputValue(),'164500.00');
  await bank.fill('50000');assert.equal(await cash.inputValue(),'114500.00');
  await cash.fill('100000');assert.equal(await bank.inputValue(),'64500.00');
  let split=await page.evaluate(()=>buildEditPayload());
  assert.equal(split.splitCashAmount+split.splitBankAmount,split.grandTotal);
  await method.selectOption('Credit');
  await page.locator('#editCurrency').selectOption('USD');
  await page.locator('#editItemsBody .edit-item-price').first().fill('3.85');
  assert.equal(await page.locator('#editGrandTotal').textContent(),'$361.90');
  await method.selectOption('Cash + Bank');assert.equal(await cash.inputValue(),'361.90');
  await cash.fill('100');assert.equal(await bank.inputValue(),'261.90');
  split=await page.evaluate(()=>buildEditPayload());assert.equal(Math.round((split.splitCashAmount+split.splitBankAmount-split.grandTotal)*100),0);
  await method.selectOption('Credit');await page.locator('#editCurrency').selectOption('KHR');
  await page.locator('#editItemsBody .edit-item-price').first().fill('1750');
  await search.click();await search.fill('Ausfresh');await page.keyboard.press('Escape');
  assert(await page.locator('#editModal').isVisible(),'Escape must close picker only');
  assert(!(await page.locator('#editAddProductPicker').isVisible()));
  await page.evaluate(()=>closeEditInvoice());
  await page.evaluate(()=>{window.BBInvoiceCancellation={canCancel:()=>true,start:(no,id)=>{window.__cancelMenuCall=[no,id]}};const btn=document.createElement('button');btn.className='action-menu-btn';btn.textContent='Actions';btn.style.cssText='position:fixed;bottom:10px;right:10px;z-index:2000';btn.id='testMenuBtn';btn.onclick=e=>toggleRowActions(e,btn,'INV-TEST','ID-TEST');document.body.appendChild(btn)});
  await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
  await page.locator('#testMenuBtn').click();
  await page.waitForFunction(()=>{const m=document.getElementById('floatingActionMenu');return m.classList.contains('show')&&m.getBoundingClientRect().left>=0});
  assert.equal(await page.locator('#floatingActionMenu button svg').count(),5);
  assert.equal(await page.locator('#floatingActionMenu .action-divider').count(),2);
  const menuBox=await page.locator('#floatingActionMenu').boundingBox();assert(menuBox.x>=0&&menuBox.y>=0&&menuBox.x+menuBox.width<=viewport.width&&menuBox.y+menuBox.height<=viewport.height);
  await page.locator('#floatingActionMenu .danger').click();
  assert.deepEqual(await page.evaluate(()=>window.__cancelMenuCall),['INV-TEST','ID-TEST']);
  await page.evaluate(()=>{window.BBInvoiceCancellation={canCancel:()=>false}});
  await page.locator('#testMenuBtn').click();
  assert.equal(await page.locator('#floatingActionMenu .danger').count(),0);
  assert.deepEqual(dialogs,[]);assert.deepEqual(errors,[]);
  console.log('PASS',viewport.width,': keyboard, company order, price, stock allocation, preserved baseline, remove/undo, totals, confirmation, sticky Save, Cancel icon and permissions');
  await page.close();
 }
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1});
