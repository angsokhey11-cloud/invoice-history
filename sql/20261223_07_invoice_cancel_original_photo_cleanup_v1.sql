-- Cancelled invoice original photos: record metadata before removing active links.
create table private.bb_cancelled_invoice_photo_cleanup_v1 (
 invoice_id text not null references private.bb_invoice_cancellations_v1(invoice_id),
 path text not null unique,
 requested_at timestamptz not null default now(),
 deleted_at timestamptz,
 primary key(invoice_id,path),
 check (split_part(path,'/',1)=invoice_id and length(path)>length(invoice_id)+1)
);
alter table private.bb_cancelled_invoice_photo_cleanup_v1 enable row level security;
revoke all on private.bb_cancelled_invoice_photo_cleanup_v1 from public,anon,authenticated;
create index bb_cancelled_photo_cleanup_pending_idx on private.bb_cancelled_invoice_photo_cleanup_v1(requested_at) where deleted_at is null;

create or replace function private.bb_invoice_cancel_scan_snapshot_v1(p_invoice_id text)
returns jsonb language sql stable set search_path='' as $$
select jsonb_build_object(
 'realInvoiceFiles',(select coalesce(jsonb_agg(to_jsonb(x) order by x.storage_path),'[]'::jsonb) from public.bb_real_invoice_files x where x.invoice_id=p_invoice_id),
 'realInvoiceRevisions',(select coalesce(jsonb_agg(to_jsonb(x) order by x.revision_id),'[]'::jsonb) from public.bb_real_invoice_revisions x where x.invoice_id=p_invoice_id),
 'realInvoiceVerification',(select coalesce(jsonb_agg(to_jsonb(x) order by x.log_id),'[]'::jsonb) from public.bb_real_invoice_verification_log x where x.invoice_id=p_invoice_id),
 'realInvoiceRetentionEvents',(select coalesce(jsonb_agg(to_jsonb(x) order by x.event_id),'[]'::jsonb) from public.bb_real_invoice_retention_events x where x.invoice_id=p_invoice_id),
 'telegramInvoiceJobs',(select coalesce(jsonb_agg(to_jsonb(x) order by x.job_id),'[]'::jsonb) from public.telegram_invoice_jobs x where x.invoice_id=p_invoice_id)
);
$$;
revoke all on function private.bb_invoice_cancel_scan_snapshot_v1(text) from public,anon,authenticated;

create or replace function private.bb_invoice_cancel_scan_paths_v1(p_snapshot jsonb)
returns table(path text) language sql immutable set search_path='' as $$
 select x->>'storage_path' from jsonb_array_elements(p_snapshot->'realInvoiceFiles') x
 union select x->>'old_path' from jsonb_array_elements(p_snapshot->'realInvoiceRevisions') x
 union select x->>'new_path' from jsonb_array_elements(p_snapshot->'realInvoiceRevisions') x
 union select x->>'storage_path' from jsonb_array_elements(p_snapshot->'realInvoiceVerification') x
 union select x->>'file_path' from jsonb_array_elements(p_snapshot->'realInvoiceRetentionEvents') x
$$;
revoke all on function private.bb_invoice_cancel_scan_paths_v1(jsonb) from public,anon,authenticated;

create or replace function private.bb_kick_cancelled_photo_cleanup_v1(p_invoice_id text)
returns void language plpgsql set search_path='' as $$
declare v_secret text;
begin
 if not exists(select 1 from private.bb_cancelled_invoice_photo_cleanup_v1 q where q.invoice_id=p_invoice_id and q.deleted_at is null) then return; end if;
 select s.decrypted_secret into v_secret from vault.decrypted_secrets s
 where s.name=(select substring(j.command from 'where name=''([^'']+)''') from cron.job j where j.jobname='bb-real-invoice-retention-daily' limit 1);
 if length(v_secret)=64 then
  perform net.http_post(url:='https://sjfhlaclgmkwwofzstok.supabase.co/functions/v1/bb-real-invoice-retention',
   body:=jsonb_build_object('mode','cancelled_invoice','invoice_id',p_invoice_id),
   headers:=jsonb_build_object('Content-Type','application/json','x-bb-retention-secret',v_secret),
   timeout_milliseconds:=15000);
 end if;
exception when others then
 -- A failed dispatch must not undo the cancellation. Existing daily worker retries queued paths.
 return;
end;
$$;
revoke all on function private.bb_kick_cancelled_photo_cleanup_v1(text) from public,anon,authenticated;

CREATE OR REPLACE FUNCTION private.bb_invoice_cancel_extra_blockers_v1(p_invoice_id text)
 RETURNS text[]
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare v_block text[]:=array[]::text[];
begin
  if exists(select 1 from public.telegram_invoice_jobs x where x.invoice_id=p_invoice_id and x.status in ('pending','sending')) then
    v_block:=array_append(v_block,'An invoice delivery is in progress. Wait for it to finish before cancelling.');
  end if;
  if exists(select 1 from private.bb_invoice_cancel_scan_paths_v1(private.bb_invoice_cancel_scan_snapshot_v1(p_invoice_id)) p
    where p.path is null or split_part(p.path,'/',1)<>p_invoice_id or length(p.path)<=length(p_invoice_id)+1
    or exists(select 1 from public.bb_real_invoice_files f where f.storage_path=p.path and f.invoice_id<>p_invoice_id)) then
    v_block:=array_append(v_block,'A scan has inconsistent file ownership. Reconcile the file reference before cancellation.');
  end if;
  if exists(select 1 from public.bb_invoice_multi_bank_requests x where x.invoice_id=p_invoice_id) then
    v_block:=array_append(v_block,'Multi-bank settlement request requires its dedicated reconciliation to protect submission retry history.');
  end if;
  if exists(select 1 from public.bb_postclose_reversal_routes x where x.invoice_id=p_invoice_id)
    or exists(select 1 from public.bb_postclose_reversal_allocations x where x.invoice_id=p_invoice_id)
    or exists(select 1 from public.bb_staff_assistant_sessions x where x.invoice_id=p_invoice_id)
    or exists(select 1 from private.bb_payment_correction_sync_receipts_v1 x where x.invoice_id=p_invoice_id) then
    v_block:=array_append(v_block,'Invoice has an active or historical linked operation requiring reconciliation.');
  end if;
  return v_block;
end;
$function$
;
CREATE OR REPLACE FUNCTION private.bb_invoice_cancel_plan_v1(p_invoice_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare v_plan jsonb; v_extra text[]; v_header jsonb; v_scan jsonb;
begin
  v_plan:=private.bb_invoice_cancel_impact_v1(p_invoice_id);
  v_extra:=private.bb_invoice_cancel_extra_blockers_v1(p_invoice_id);
  if cardinality(v_extra)>0 then
    v_plan:=v_plan||jsonb_build_object('eligibleForReview',false,'blockers',coalesce(v_plan->'blockers','[]'::jsonb)||to_jsonb(v_extra));
  end if;
  v_scan:=private.bb_invoice_cancel_scan_snapshot_v1(p_invoice_id);
  v_plan:=v_plan||jsonb_build_object('originalPhotoCount',(select count(*) from private.bb_invoice_cancel_scan_paths_v1(v_scan)));
  select to_jsonb(i) into v_header from public.invoices i where i.invoice_id=p_invoice_id;
  return v_plan||jsonb_build_object('previewToken',md5(v_plan::text||coalesce(v_header::text,'')||v_scan::text),'mode','PREVIEW_ONLY');
end;
$function$
;
CREATE OR REPLACE FUNCTION public.bb_sales_history_cancel_invoice_v1(p_invoice_id text, p_preview_token text, p_confirm_invoice_no text, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  i public.invoices%rowtype;
  s public.sales_stock_sync%rowtype;
  a public.stock_activity%rowtype;
  v_actor text;
  v_reason text:=btrim(coalesce(p_reason,''));
  v_plan jsonb;
  v_snapshot jsonb;
  v_effect jsonb;
  v_tid text;
  v_new_move text;
  v_audit text;
  v_count integer;
  v_original_count integer;
  v_qty numeric;
  v_released numeric;
  v_remaining numeric;
  v_batch record;
begin
  if auth.uid() is null or not (public.bb_has_module_access('action.invoice-history-cancel','approve') and public.bb_has_module_access('invoice_history','view')) then
    raise exception 'Invoice cancellation requires an active user with Invoice History Cancel permission';
  end if;
  if length(v_reason)<3 or length(v_reason)>500 then raise exception 'Enter a cancellation reason (3–500 characters)'; end if;
  select coalesce(u.email,u.user_id::text) into v_actor from public.app_users u where u.user_id=auth.uid() and u.active=true;
  if v_actor is null then raise exception 'Active user required'; end if;
  perform pg_advisory_xact_lock(hashtext('BB_INVOICE_CANCEL_'||coalesce(p_invoice_id,'')));
  select * into i from public.invoices where invoice_id=nullif(btrim(p_invoice_id),'') for update;
  if not found then
    if exists(select 1 from private.bb_invoice_cancellations_v1 c where c.invoice_id=p_invoice_id and public.bb_has_location_access(c.location_code)) then
      raise exception 'This invoice has already been cancelled; open Cancelled Invoices history.';
    end if;
    raise exception 'Invoice ID not found';
  end if;
  if not public.bb_has_location_access(i.location_code) then raise exception 'Invoice location access denied'; end if;
  if lower(btrim(coalesce(p_confirm_invoice_no,'')))<>lower(btrim(i.invoice_no)) then
    raise exception 'Confirmation invoice number does not match.';
  end if;
  if i.batch_id is not null then
    perform 1 from public.stock_batches b where b.batch_id=i.batch_id for update;
    perform 1 from public.stock_batch_items b where b.batch_id=i.batch_id order by product_code for update;
  end if;
  perform 1 from public.invoice_lines l where l.invoice_id=i.invoice_id order by l.line_id for update;
  select * into s from public.sales_stock_sync x where x.invoice_id=i.invoice_id for update;
  if not found then raise exception 'Original stock movement cannot be identified'; end if;
  perform 1 from public.stock_activity x where x.movement_id=s.stock_movement_id order by transaction_id for update;
  perform 1 from public.payments p where p.invoice_id=i.invoice_id order by p.payment_id for update;
  for v_tid in
    select distinct w.transaction_id from public.bb_bank_balance_allocations w
    join public.payments p on p.payment_id=w.payment_id
    where p.invoice_id=i.invoice_id and w.reversed_at is null order by w.transaction_id
  loop
    perform pg_advisory_xact_lock(hashtext('BB_BANK_TX_'||upper(btrim(v_tid))));
    perform 1 from public.bb_verified_bank_transactions t where t.transaction_id=v_tid for update;
    perform 1 from public.bb_bank_balance_allocations w where w.transaction_id=v_tid and w.reversed_at is null order by w.allocation_id for update;
  end loop;
  -- The header lock prevents new FK-linked scan registrations. Lock existing metadata too.
  perform 1 from public.bb_real_invoice_files x where x.invoice_id=i.invoice_id for update;
  perform 1 from public.bb_real_invoice_revisions x where x.invoice_id=i.invoice_id order by x.revision_id for update;
  perform 1 from public.bb_real_invoice_verification_log x where x.invoice_id=i.invoice_id order by x.log_id for update;
  perform 1 from public.telegram_invoice_jobs x where x.invoice_id=i.invoice_id order by x.job_id for update;
  -- Refresh every blocker after locks; confirmation can never bypass a changed posting.
  v_plan:=private.bb_invoice_cancel_plan_v1(i.invoice_id);
  if not coalesce((v_plan->>'eligibleForReview')::boolean,false) then
    raise exception 'Cancellation blocked: %',v_plan->'blockers';
  end if;
  if coalesce(p_preview_token,'')<>v_plan->>'previewToken' then
    raise exception 'Invoice or source data changed. Preview again.';
  end if;
  v_new_move:=public.bb_next_prefixed_id('public.stock_activity'::regclass,'movement_id','STK',6);
  -- Full source rows are captured before any active posting is changed.
  v_snapshot:=jsonb_build_object(
    'invoice',to_jsonb(i),
    'lines',(select coalesce(jsonb_agg(to_jsonb(l) order by l.line_no),'[]'::jsonb) from public.invoice_lines l where l.invoice_id=i.invoice_id),
    'payments',(select coalesce(jsonb_agg(to_jsonb(p) order by p.payment_id),'[]'::jsonb) from public.payments p where p.invoice_id=i.invoice_id),
    'stockSync',to_jsonb(s),
    'stockMovements',(select coalesce(jsonb_agg(to_jsonb(x) order by x.transaction_id),'[]'::jsonb) from public.stock_activity x where x.movement_id=s.stock_movement_id),
    'bankAllocations',(select coalesce(jsonb_agg(to_jsonb(w) order by w.allocation_id),'[]'::jsonb) from public.bb_bank_balance_allocations w join public.payments p on p.payment_id=w.payment_id where p.invoice_id=i.invoice_id),
    'bankRegistrationBefore',(select coalesce(jsonb_agg(to_jsonb(t) order by t.transaction_id),'[]'::jsonb) from public.bb_verified_bank_transactions t where exists(select 1 from public.bb_bank_balance_allocations w join public.payments p on p.payment_id=w.payment_id where p.invoice_id=i.invoice_id and w.transaction_id=t.transaction_id and w.reversed_at is null)),
    'creator',(select to_jsonb(c) from private.bb_invoice_workspace_creators_v1 c where c.invoice_id=i.invoice_id),
    'clearanceState',(select to_jsonb(c) from public.bb_real_invoice_clearance_state c where c.invoice_id=i.invoice_id),
    'batchBefore',(select to_jsonb(b) from public.stock_batches b where b.batch_id=i.batch_id),
    'batchItemsBefore',(select coalesce(jsonb_agg(to_jsonb(bi) order by bi.product_code),'[]'::jsonb) from public.stock_batch_items bi where bi.batch_id=i.batch_id and exists(select 1 from public.stock_activity x where x.movement_id=s.stock_movement_id and x.product_code=bi.product_code))
  )||private.bb_invoice_cancel_scan_snapshot_v1(i.invoice_id);
  select count(*),coalesce(sum(x.qty),0) into v_original_count,v_qty from public.stock_activity x where x.movement_id=s.stock_movement_id;
  v_effect:=jsonb_build_object('stockQty',v_qty,'stockMoveCount',v_original_count,
      'stockMovementId',v_new_move,'originalMovementId',s.stock_movement_id,
      'outstandingRemoved',i.outstanding,'originalPaid',i.amount_paid,'currency',i.currency,
      'walletReleases',v_plan->'walletReleases','originalPhotoCount',v_plan->'originalPhotoCount','cashPostingsReversed',
      (select coalesce(jsonb_agg(to_jsonb(p)),'[]'::jsonb) from public.payments p where p.invoice_id=i.invoice_id and upper(p.payment_method)='CASH'));
  insert into private.bb_invoice_cancellations_v1(invoice_id,invoice_no,customer_id,customer_name,location_code,batch_id,invoice_date,
     cancelled_by,cancelled_by_name,reason,original,cancellation_movement_id,cancellation_effects)
  values(i.invoice_id,i.invoice_no,i.customer_id,i.customer_name_snapshot,i.location_code,i.batch_id,i.invoice_date,
     auth.uid(),v_actor,v_reason,v_snapshot,v_new_move,v_effect);
  insert into private.bb_cancelled_invoice_photo_cleanup_v1(invoice_id,path)
    select i.invoice_id,p.path from private.bb_invoice_cancel_scan_paths_v1(v_snapshot) p
    where split_part(p.path,'/',1)=i.invoice_id and length(p.path)>length(i.invoice_id)+1;
  get diagnostics v_count=row_count;
  if v_count<>(v_plan->>'originalPhotoCount')::integer then raise exception 'Original photo queue mismatch; preview again'; end if;
  -- Preserve the original stock movements and their original source in the archive.
  -- Reclassify them so legacy sale-only readers do not count a cancelled sale.
  -- Add an equal and opposite movement with the exact original bucket, location, lot, cost and expiry.
  for a in select * from public.stock_activity x where x.movement_id=s.stock_movement_id order by x.transaction_id
  loop
    insert into public.stock_activity(
      transaction_id,batch_id,lot_id,activity_date,activity_type,product_code,product_name_snapshot,qty,unit_snapshot,
      location_code,from_location_code,to_location_code,inventory_controller_staff_id,inventory_controller_name_snapshot,
      salesman_staff_id,salesman_name_snapshot,driver_staff_id,driver_name_snapshot,driver2_staff_id,driver2_name_snapshot,
      reference_no,related_invoice_no,note,source_created_at,movement_id,flow,movement_type,from_bucket,to_bucket,
      source_entity_type,source_id,source_name,customer_id,customer_name_snapshot,unit_cost,line_value,
      location_name_snapshot,purchase_item_id,expiry_date,purchased_qty,client_request_id)
    values(
      public.bb_next_prefixed_id('public.stock_activity'::regclass,'transaction_id','TRX',6),
      a.batch_id,a.lot_id,(now() at time zone 'Asia/Phnom_Penh')::date,'Stock In',a.product_code,a.product_name_snapshot,a.qty,a.unit_snapshot,
      a.from_location_code,null,a.from_location_code,a.inventory_controller_staff_id,a.inventory_controller_name_snapshot,
      a.salesman_staff_id,a.salesman_name_snapshot,a.driver_staff_id,a.driver_name_snapshot,a.driver2_staff_id,a.driver2_name_snapshot,
      i.invoice_id,i.invoice_no,'Invoice cancellation · '||i.invoice_no||' · '||v_reason,now(),v_new_move,'INFLOW','INVOICE_CANCELLATION','EXTERNAL',a.from_bucket,
      a.source_entity_type,a.source_id,a.source_name,a.customer_id,a.customer_name_snapshot,a.unit_cost,a.line_value,
      a.location_name_snapshot,a.purchase_item_id,a.expiry_date,a.purchased_qty,'INVOICE-CANCEL:'||i.invoice_id||':'||a.transaction_id);
  end loop;
  update public.stock_activity set movement_type='CANCELLED_SALE'
  where movement_id=s.stock_movement_id and movement_type in ('BATCH_SALE','DIRECT_SALE');
  get diagnostics v_count=row_count;
  if v_count<>v_original_count then raise exception 'Original movement reclassification count mismatch'; end if;
  if (select count(*) from public.stock_activity x where x.movement_id=v_new_move)<>v_original_count
    or exists(
      with original as (
        select product_code,from_location_code loc,from_bucket bucket,lot_id,expiry_date,purchase_item_id,unit_cost,sum(qty) qty
        from public.stock_activity where movement_id=s.stock_movement_id group by 1,2,3,4,5,6,7
      ), inverse as (
        select product_code,to_location_code loc,to_bucket bucket,lot_id,expiry_date,purchase_item_id,unit_cost,sum(qty) qty
        from public.stock_activity where movement_id=v_new_move group by 1,2,3,4,5,6,7
      )
      (select * from original except select * from inverse)
      union all (select * from inverse except select * from original)
    ) then raise exception 'Stock cancellation failed exact source reconciliation'; end if;
  if i.batch_id is not null then
    for v_batch in select product_code,sum(qty) qty,
      sum(case when from_bucket='BATCH_PENDING' then qty else 0 end) purchased,
      sum(case when from_bucket='BATCH_ZERO_COST' then qty else 0 end) zero_cost
      from public.stock_activity where movement_id=s.stock_movement_id group by product_code
    loop
      update public.stock_batch_items bi set
        pending_qty_snapshot=bi.pending_qty_snapshot+v_batch.qty,
        sold_qty_snapshot=bi.sold_qty_snapshot-v_batch.qty,
        purchased_pending_qty_snapshot=bi.purchased_pending_qty_snapshot+v_batch.purchased,
        purchased_sold_qty_snapshot=bi.purchased_sold_qty_snapshot-v_batch.purchased,
        zero_cost_pending_qty_snapshot=bi.zero_cost_pending_qty_snapshot+v_batch.zero_cost,
        zero_cost_sold_qty_snapshot=bi.zero_cost_sold_qty_snapshot-v_batch.zero_cost,
        updated_at=now(),source_updated_at=now()
      where bi.batch_id=i.batch_id and bi.product_code=v_batch.product_code
        and bi.sold_qty_snapshot>=v_batch.qty and bi.purchased_sold_qty_snapshot>=v_batch.purchased
        and bi.zero_cost_sold_qty_snapshot>=v_batch.zero_cost;
      if not found then raise exception 'Batch source quantities changed; nothing cancelled'; end if;
    end loop;
    update public.stock_batches b set sold_qty=(select coalesce(sum(bi.sold_qty_snapshot),0) from public.stock_batch_items bi where bi.batch_id=i.batch_id),
      updated_at=now(),source_updated_at=now() where b.batch_id=i.batch_id;
    perform public.bb_stock_refresh_batch_status_internal(i.batch_id);
  end if;
  -- Release only this invoice's verified wallet allocations; leave every other allocation intact.
  for v_tid in select distinct w.transaction_id from public.bb_bank_balance_allocations w
     join public.payments p on p.payment_id=w.payment_id where p.invoice_id=i.invoice_id and w.reversed_at is null
  loop
    select sum(w.applied_bank_amount) into v_released from public.bb_bank_balance_allocations w
      join public.payments p on p.payment_id=w.payment_id where p.invoice_id=i.invoice_id and w.transaction_id=v_tid and w.reversed_at is null;
    update public.bb_bank_balance_allocations w set reversed_at=now()
      where w.transaction_id=v_tid and w.reversed_at is null and exists(select 1 from public.payments p where p.payment_id=w.payment_id and p.invoice_id=i.invoice_id);
    if not found then raise exception 'Bank allocation changed'; end if;
    select t.amount-coalesce((select sum(w.applied_bank_amount) from public.bb_bank_balance_allocations w where w.transaction_id=v_tid and w.reversed_at is null),0)
      into v_remaining from public.bb_verified_bank_transactions t where t.transaction_id=v_tid and t.status in ('AVAILABLE','USED');
    if v_remaining is null or v_released is null or v_remaining<v_released then raise exception 'Verified wallet release failed reconciliation'; end if;
    update public.bb_verified_bank_transactions t set status='AVAILABLE',used_payment_id=null,used_at=null where t.transaction_id=v_tid;
    if not found then raise exception 'Verified wallet no longer available'; end if;
  end loop;
  -- Archive-and-remove from ACTIVE posting tables only. The full original records, IDs and source allocations
  -- are durably retained above in the same transaction; any unexpected FK or guard failure rolls it ALL back.
  delete from public.payments where invoice_id=i.invoice_id;
  get diagnostics v_count=row_count;
  if v_count<>jsonb_array_length(v_snapshot->'payments') then raise exception 'Active payment count mismatch'; end if;
  delete from public.invoice_lines where invoice_id=i.invoice_id;
  get diagnostics v_count=row_count;
  if v_count<>jsonb_array_length(v_snapshot->'lines') then raise exception 'Active invoice line count mismatch'; end if;
  delete from public.sales_stock_sync where invoice_id=i.invoice_id;
  if not found then raise exception 'Active stock sync row missing'; end if;
  delete from public.bb_real_invoice_verification_log where invoice_id=i.invoice_id;
  get diagnostics v_count=row_count;
  if v_count<>jsonb_array_length(v_snapshot->'realInvoiceVerification') then raise exception 'Verification history changed'; end if;
  delete from public.bb_real_invoice_revisions where invoice_id=i.invoice_id;
  get diagnostics v_count=row_count;
  if v_count<>jsonb_array_length(v_snapshot->'realInvoiceRevisions') then raise exception 'Scan revisions changed'; end if;
  delete from public.bb_real_invoice_files where invoice_id=i.invoice_id;
  get diagnostics v_count=row_count;
  if v_count<>jsonb_array_length(v_snapshot->'realInvoiceFiles') then raise exception 'Scan file index changed'; end if;
  delete from public.telegram_invoice_jobs where invoice_id=i.invoice_id and status not in ('pending','sending');
  get diagnostics v_count=row_count;
  if v_count<>jsonb_array_length(v_snapshot->'telegramInvoiceJobs') then raise exception 'Invoice delivery status changed'; end if;
  delete from public.invoices where invoice_id=i.invoice_id;
  if not found then raise exception 'Active invoice missing'; end if;
  if exists(select 1 from public.invoices where invoice_id=i.invoice_id)
    or exists(select 1 from public.invoice_lines where invoice_id=i.invoice_id)
    or exists(select 1 from public.payments where invoice_id=i.invoice_id)
    or not exists(select 1 from private.bb_invoice_cancellations_v1 c where c.invoice_id=i.invoice_id and c.original=v_snapshot) then
    raise exception 'Cancellation archival verification failed';
  end if;
  perform public.bb_stock_touch_revision_internal();
  v_audit:=public.bb_next_prefixed_id('public.sales_database_edit_history'::regclass,'audit_id','AUD',6);
  insert into public.sales_database_edit_history(audit_id,occurred_at,module,record_id,record_no,action,field_name,old_value,new_value,reason,admin_name_snapshot)
    values(v_audit,now(),'Invoice History',i.invoice_id,i.invoice_no,'CANCEL','Invoice Cancellation',v_snapshot::text,v_effect::text,v_reason,v_actor);
  -- pg_net dispatches only after this entire transaction commits.
  perform private.bb_kick_cancelled_photo_cleanup_v1(i.invoice_id);
  return jsonb_build_object('success',true,'invoiceId',i.invoice_id,'invoiceNo',i.invoice_no,'status','Cancelled',
    'auditId',v_audit,'stockMovementId',v_new_move,'effects',v_effect);
end;
$function$
;
CREATE OR REPLACE FUNCTION public.bb_sales_history_cancelled_detail_v1(p_invoice_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare a private.bb_invoice_cancellations_v1%rowtype;
begin
  if auth.uid() is null or not public.bb_has_module_access('invoice_history','view') then raise exception 'Invoice History access denied'; end if;
  select * into a from private.bb_invoice_cancellations_v1 where invoice_id=p_invoice_id;
  if not found or not public.bb_has_location_access(a.location_code) then raise exception 'Cancelled invoice not found or access denied'; end if;
  return jsonb_build_object('success',true,'status','Cancelled','invoiceId',a.invoice_id,'invoiceNo',a.invoice_no,
    'cancelledAt',a.cancelled_at,'cancelledBy',a.cancelled_by_name,'reason',a.reason,
    'invoice',a.original->'invoice','lines',a.original->'lines','payments',a.original->'payments',
    'stockMovements',a.original->'stockMovements','effects',a.cancellation_effects,
    'photoCleanup',(select jsonb_build_object('total',count(*),'pending',count(*) filter(where q.deleted_at is null),'deleted',count(*) filter(where q.deleted_at is not null)) from private.bb_cancelled_invoice_photo_cleanup_v1 q where q.invoice_id=a.invoice_id));
end;
$function$
;
CREATE OR REPLACE FUNCTION public.bb_real_invoice_retention_candidates()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
 select coalesce(jsonb_agg(row_to_json(t)::jsonb order by case when t.kind='cancelled_original' then 0 else 1 end,t.due_anchor),'[]'::jsonb)
 from (
  select r.invoice_id,r.old_path as path,'replaced_old'::text as kind,r.revision_id,
    r.replaced_at as due_anchor
  from public.bb_real_invoice_revisions r
  where r.old_file_deleted_at is null
    and r.replaced_at<=now()-interval '7 days'
    and not exists(select 1 from public.bb_real_invoice_files f where f.storage_path=r.old_path)
    and not exists(select 1 from public.bb_real_invoice_revisions newer where newer.new_path=r.old_path and newer.replaced_at>r.replaced_at)
  union all
  select f.invoice_id,f.storage_path as path,'cleared_current'::text as kind,null::bigint as revision_id,
   greatest(c.cleared_at,f.uploaded_at) as due_anchor
  from public.bb_real_invoice_files f
  join public.invoices i on i.invoice_id=f.invoice_id
  join public.bb_real_invoice_clearance_state c on c.invoice_id=f.invoice_id
  where f.retention_deleted_at is null
   and lower(coalesce(i.payment_method,''))='credit'
   and coalesce(i.outstanding,0)<=0
   and greatest(c.cleared_at,f.uploaded_at)<=now()-interval '15 days'
  union all
  select q.invoice_id,q.path,'cancelled_original'::text,null::bigint,q.requested_at
  from private.bb_cancelled_invoice_photo_cleanup_v1 q where q.deleted_at is null
 ) t
 $function$
;
CREATE OR REPLACE FUNCTION public.bb_real_invoice_retention_confirm(p_invoice_id text, p_path text, p_kind text, p_revision_id bigint DEFAULT NULL::bigint)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare valid boolean:=false;
begin
 if p_kind='cancelled_original' then
  select exists(select 1 from private.bb_cancelled_invoice_photo_cleanup_v1 q
   join private.bb_invoice_cancellations_v1 a on a.invoice_id=q.invoice_id
   where q.invoice_id=p_invoice_id and q.path=p_path and q.deleted_at is null
     and split_part(q.path,'/',1)=q.invoice_id
     and not exists(select 1 from public.invoices i where i.invoice_id=q.invoice_id)
     and not exists(select 1 from public.bb_real_invoice_files f where f.storage_path=q.path)
  ) into valid;
 elsif p_kind='replaced_old' then
  select exists(
   select 1 from public.bb_real_invoice_revisions r
   where r.revision_id=p_revision_id and r.invoice_id=p_invoice_id and r.old_path=p_path
     and r.old_file_deleted_at is null and r.replaced_at<=now()-interval '7 days'
     and not exists(select 1 from public.bb_real_invoice_files f where f.storage_path=p_path)
     and not exists(select 1 from public.bb_real_invoice_revisions n where n.new_path=p_path and n.replaced_at>r.replaced_at)
  ) into valid;
 elsif p_kind='cleared_current' then
  select exists(
   select 1 from public.bb_real_invoice_files f
   join public.invoices i on i.invoice_id=f.invoice_id
   join public.bb_real_invoice_clearance_state c on c.invoice_id=f.invoice_id
   where f.invoice_id=p_invoice_id and f.storage_path=p_path
   and f.retention_deleted_at is null
   and lower(coalesce(i.payment_method,''))='credit' and coalesce(i.outstanding,0)<=0
   and greatest(c.cleared_at,f.uploaded_at)<=now()-interval '15 days'
  ) into valid;
 end if;
 return valid;
end;$function$
;
CREATE OR REPLACE FUNCTION public.bb_real_invoice_retention_mark(p_invoice_id text, p_path text, p_kind text, p_revision_id bigint DEFAULT NULL::bigint)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
 if not public.bb_real_invoice_retention_confirm(p_invoice_id,p_path,p_kind,p_revision_id)
 then return false;end if;
 if p_kind='cancelled_original' then
  if not public.bb_real_invoice_retention_file_absent(p_path) then return false;end if;
  update private.bb_cancelled_invoice_photo_cleanup_v1 set deleted_at=now()
    where invoice_id=p_invoice_id and path=p_path and deleted_at is null;
  return found;
 elsif p_kind='replaced_old' then
  update public.bb_real_invoice_revisions set old_file_deleted_at=now()
  where revision_id=p_revision_id and old_file_deleted_at is null;
 elsif p_kind='cleared_current' then
  update public.bb_real_invoice_files set retention_deleted_at=now()
  where invoice_id=p_invoice_id and storage_path=p_path and retention_deleted_at is null;
  -- Remove the active index so a future restored receivable can get a new original.
  delete from public.bb_real_invoice_files
  where invoice_id=p_invoice_id and storage_path=p_path and retention_deleted_at is not null;
 else return false;end if;
 insert into public.bb_real_invoice_retention_events(invoice_id,file_path,deletion_kind)
 values(p_invoice_id,p_path,p_kind)
 on conflict(file_path,deletion_kind) do nothing;
 return true;
end;$function$
;
create or replace function public.bb_cancelled_invoice_cleanup_candidates(p_invoice_id text)
returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('invoice_id',q.invoice_id,'path',q.path,'kind','cancelled_original','revision_id',null,'due_anchor',q.requested_at) order by q.requested_at,q.path),'[]'::jsonb)
 from private.bb_cancelled_invoice_photo_cleanup_v1 q where q.invoice_id=p_invoice_id and q.deleted_at is null
$$;
revoke all on function public.bb_cancelled_invoice_cleanup_candidates(text) from public,anon,authenticated;
grant execute on function public.bb_cancelled_invoice_cleanup_candidates(text) to service_role;
