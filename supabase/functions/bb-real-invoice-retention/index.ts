import { createClient } from "npm:@supabase/supabase-js@2.57.0";
const PROJECT_URL = Deno.env.get("SUPABASE_URL") || "";
const ANON = Deno.env.get("SUPABASE_ANON_KEY") || "";
const SERVICE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
const bucket = "bb-real-invoices";
function reply(body: unknown, code=200) {
 return new Response(JSON.stringify(body), {status:code,headers:{"Content-Type":"application/json","Cache-Control":"no-store"}});
}
Deno.serve(async (request:Request)=>{
 if(request.method!=="POST")return reply({error:"Method not allowed"},405);
 const secret=request.headers.get("x-bb-retention-secret") || "";
 if(!PROJECT_URL || !ANON || !SERVICE || secret.length!==64)return reply({error:"Unauthorized"},401);
 try{
  // This public-key RPC permits only a high-entropy, server-side vault secret.
  // No external user can invoke retention or supply arbitrary file paths.
  const auth=await fetch(PROJECT_URL+"/rest/v1/rpc/bb_real_invoice_retention_authorize",{
   method:"POST",
   headers:{apikey:ANON,"Content-Type":"application/json"},
   body:JSON.stringify({p_secret:secret})
  });
  if(!auth.ok || await auth.json()!==true)return reply({error:"Unauthorized"},401);
  const db=createClient(PROJECT_URL,SERVICE,{auth:{persistSession:false,autoRefreshToken:false}});
  const payload=await request.json().catch(()=>({}));
  const immediate=payload?.mode==="cancelled_invoice";
  const target=typeof payload?.invoice_id==="string"?payload.invoice_id:"";
  if(immediate&&(!target||target.includes("/")||target.length>200))return reply({error:"Invalid invoice ID"},400);
  const {data:entries,error:listingError}=immediate
   ?await db.rpc("bb_cancelled_invoice_cleanup_candidates",{p_invoice_id:target})
   :await db.rpc("bb_real_invoice_retention_candidates");
  if(listingError)throw listingError;
  const tasks=Array.isArray(entries)?entries.slice(0,35):[];
  const results:{kind:string;removed:boolean;message?:string}[]=[];
  for(const row of tasks){
   const invoiceId=String(row.invoice_id||"");
   const path=String(row.path||"");
   const kind=String(row.kind||"");
   const revisionId=typeof row.revision_id==="number"?row.revision_id:null;
   if(!invoiceId || (immediate&&(invoiceId!==target||kind!=="cancelled_original")) || !path.startsWith(invoiceId+"/") || !["replaced_old","cleared_current","cancelled_original"].includes(kind)){
    results.push({kind,removed:false,message:"Invalid candidate"});continue;
   }
   // Recheck the A/R balance and current storage pointer just before deleting.
   const args={p_invoice_id:invoiceId,p_path:path,p_kind:kind,p_revision_id:revisionId};
   const eligible=await db.rpc("bb_real_invoice_retention_confirm",args);
   if(eligible.error || eligible.data!==true){results.push({kind,removed:false,message:"No longer eligible"});continue;}
   const {data:removed,error:storageError}=await db.storage.from(bucket).remove([path]);
   if(storageError){
    results.push({kind,removed:false,message:"Storage removal failed"});continue;
   }
   // Supabase may return no items when object is already absent (a retry).
   // The file must be absent before marking retention complete.
   const {data:absent,error:checkError}=await db.rpc("bb_real_invoice_retention_file_absent",{p_path:path});
   if(checkError || absent!==true){
    results.push({kind,removed:false,message:"Could not confirm storage deletion"});continue;
   }
   const marked=await db.rpc("bb_real_invoice_retention_mark",args);
   results.push({kind,removed:!marked.error&&marked.data===true,message:marked.error?"Audit update failed":undefined});
  }
  const failed=results.filter(item=>!item.removed).length;
  return reply({success:failed===0,checked:tasks.length,removed:results.length-failed,failed,byKind:{
   replaced:results.filter(item=>item.removed&&item.kind==="replaced_old").length,
   cleared:results.filter(item=>item.removed&&item.kind==="cleared_current").length,
   cancelled:results.filter(item=>item.removed&&item.kind==="cancelled_original").length
  }},failed?207:200);
 }catch(e){console.error("Real invoice retention execution failed:",e);return reply({error:"Retention run failed"},500)}
});
