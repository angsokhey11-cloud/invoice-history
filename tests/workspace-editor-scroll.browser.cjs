const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {chromium}=require('playwright');
const read=p=>fs.readFileSync(path.join(__dirname,'..',p),'utf8');
const loader=read('index.html'),legacy=read('legacy-google-v4.6.3.html');
const begin=loader.indexOf('const workspaceEditCss=')+'const workspaceEditCss='.length;
const end=loader.indexOf(';\n      html=html.slice(0,head)+workspaceEditCss',begin);
assert(begin>0&&end>begin,'Missing exact workspace style');
const fixedStyle=new Function('return ('+loader.slice(begin,end)+')')();
const originalStyle='<style>.main,.sidebar,#floatingActionMenu,#detailModal{display:none!important}#editModal.modal.show{position:fixed!important;inset:0!important;padding:6px!important;background:#eef3f8!important}#editModal .modal-card{width:100%!important;max-width:none!important;max-height:calc(100vh - 12px)!important}</style>';
const head=legacy.slice(0,legacy.toLowerCase().indexOf('</head>'));
const style=[...head.matchAll(/<style(?:\s[^>]*)?>[\s\S]*?<\/style>/gi)].map(m=>m[0]).join('\n');
const modal=legacy.slice(legacy.indexOf('<div id="editModal"'),legacy.indexOf('<script>',legacy.indexOf('<div id="editModal"')));
assert(modal.includes('id="editSaveBtn"')&&modal.includes('id="editContent"'));
(async()=>{
 const browser=await chromium.launch({headless:true,...(process.env.CHROMIUM_PATH?{executablePath:process.env.CHROMIUM_PATH}:{})});
 try{
  const page=await browser.newPage({viewport:{width:1400,height:1000}});
  await page.route('**/*',r=>r.abort());
  for(const [width,height,rows] of [[1090,720,1],[1090,720,15],[740,480,5],[390,540,8]]){
   await page.setContent('<iframe id="workspace" style="width:'+width+'px;height:'+height+'px;border:0"></iframe>');
   const frame=page.frames()[1];
   async function load(css){
    await frame.setContent('<!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">'+style+css+'</head><body>'+modal+'</body></html>');
    await frame.evaluate(n=>{
     const el=id=>document.getElementById(id);
     el('editModal').classList.add('show');
     el('editContent').style.display='block';
     el('editLoading').style.display='none';
     // Test-only fixture, no live invoice/customer or backend code.
     el('editItemsBody').innerHTML=Array.from({length:n},(_,i)=>'<tr><td>TEST-'+i+'</td><td>Test product</td><td><input value="1"></td><td><input value="10"></td><td>10</td></tr>').join('');
     const add=document.createElement('div');add.style.cssText='height:124px;margin-top:16px;background:#f5f8fc';
     el('editContent').insertBefore(add,el('editContent').querySelector('.edit-items-wrap'));
    },rows);
   }
   if(width===1090&&rows===1){
    await load(originalStyle);
    assert(await frame.evaluate(()=>document.getElementById('editSaveBtn').getBoundingClientRect().bottom>innerHeight),'Original clipping not reproduced');
    assert.equal(await frame.locator('#editContent').evaluate(e=>getComputedStyle(e).overflowY),'visible');
   }
   await load(fixedStyle);
   const viewport=frame.locator('#editContent');
   assert(await viewport.evaluate(e=>e.scrollHeight>e.clientHeight),'Fixture must overflow');
   assert.equal(await viewport.evaluate(e=>getComputedStyle(e).overflowY),'auto');
   const headerBefore=await frame.locator('#editModal .modal-head').boundingBox();
   const bounds=await viewport.boundingBox();
   await page.mouse.move(bounds.x+Math.min(40,bounds.width/2),bounds.y+Math.min(50,bounds.height/2));
   await page.mouse.wheel(0,5000);
   await frame.waitForFunction(()=>document.getElementById('editContent').scrollTop>0);
   await frame.locator('#editSaveBtn').scrollIntoViewIfNeeded();
   const reachable=await frame.locator('#editSaveBtn').evaluate(btn=>{
    const r=btn.getBoundingClientRect(),hit=document.elementFromPoint(r.left+r.width/2,r.top+r.height/2);
    return r.top>=0&&r.bottom<=innerHeight&&(hit===btn||btn.contains(hit));
   });
   assert(reachable,'Save clipped at '+width+'x'+height);
   assert.equal((await frame.locator('#editModal .modal-head').boundingBox()).y,headerBefore.y,'Header should stay visible');
   await viewport.evaluate(e=>e.scrollTop=0);
   assert.equal(await viewport.evaluate(e=>e.scrollTop),0);
   console.log('PASS workspace editor '+width+'x'+height+', '+rows+' items: wheel scroll, clickable Save, stable header');
  }
 }finally{await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1});
