const fs=require('node:fs'),assert=require('node:assert/strict'),vm=require('node:vm');
const legacy=fs.readFileSync('legacy-google-v4.6.3.html','utf8');
assert.match(legacy,/async function adminEditInvoice\([^)]*\)\s*\{\s*if \(!\(await requireHistoryEditPermission\(\)\)\) return;/);
assert.match(legacy,/async function cancelInvoiceFromHistory\(invoiceNo,invoiceId\)/);
assert.ok(!legacy.includes('adminDeleteInvoice'));
assert.ok(legacy.includes('BBInvoiceCancellation?.canCancel()'));
assert.match(legacy,/BBInvoiceCancellation\.start\(invoiceNo,invoiceId\)/);
assert.ok(legacy.includes('if(!(await requireHistoryEditPermission()))return;'));
assert.ok(!legacy.includes('Edit — Admin'));
(async()=>{
 for(const file of ['supabase-history-adapter.js','supabase-history-all-adapter.js','supabase-history-mobile-adapter.js']){
  const src=fs.readFileSync(file,'utf8');new vm.Script(src);
  const code=src.slice(src.indexOf('  async function requireEdit(){'),src.indexOf('  async function requirePrimaryAdmin(){'));
  for(const canEdit of [true,false]){
   const ctx={READ_ONLY:false,alert(){},rpc:async()=>({authorized:false,canEdit})};
   vm.runInNewContext(code,ctx);assert.equal(await ctx.requireEdit(),canEdit);
  }
  if(file.includes('mobile')){const ctx={READ_ONLY:true,alert(){},rpc:async()=>{throw Error('read-only must not call RPC')}};vm.runInNewContext(code,ctx);assert.equal(await ctx.requireEdit(),false);}
 }
 for(const file of ['index.html','invoice-history-all.html'])assert.ok(fs.readFileSync(file,'utf8').includes('requireHistoryEditPermission=adapter.requireEdit'));
 console.log('PASS permission-only edit, viewer denied, permission-controlled cancellation and mobile read-only retained');
})().catch(e=>{console.error(e);process.exitCode=1});
