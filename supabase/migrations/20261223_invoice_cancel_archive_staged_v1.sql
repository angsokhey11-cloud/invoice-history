
-- Cancellation archive: full original source evidence is retained independently from active ledgers.
-- The write endpoint is deliberately ungranted until integration tests and UI are ready.
create table if not exists private.bb_invoice_cancellations_v1 (
  invoice_id text primary key,
  invoice_no text not null,
  customer_id text,
  customer_name text,
  location_code text,
  batch_id text,
  invoice_date date not null,
  cancelled_at timestamptz not null default now(),
  cancelled_by uuid not null,
  cancelled_by_name text not null,
  reason text not null check (length(btrim(reason)) between 3 and 500),
  original jsonb not null check (jsonb_typeof(original)='object'),
  cancellation_movement_id text not null unique,
  cancellation_effects jsonb not null check (jsonb_typeof(cancellation_effects)='object')
);
alter table private.bb_invoice_cancellations_v1 enable row level security;
revoke all on private.bb_invoice_cancellations_v1 from public, anon, authenticated;
create index if not exists bb_invoice_cancel_archive_date_idx on private.bb_invoice_cancellations_v1(cancelled_at desc);
create index if not exists bb_invoice_cancel_archive_number_idx on private.bb_invoice_cancellations_v1(lower(invoice_no),customer_id);

create or replace function private.bb_invoice_cancel_extra_blockers_v1(p_invoice_id text)
returns text[] language plpgsql stable set search_path='' as $$
declare v_block text[]:=array[]::text[];
begin
  if exists(select 1 from public.bb_real_invoice_files x where x.invoice_id=p_invoice_id)
    or exists(select 1 from public.bb_real_invoice_revisions x where x.invoice_id=p_invoice_id)
    or exists(select 1 from public.bb_real_invoice_verification_log x where x.invoice_id=p_invoice_id)
    or exists(select 1 from public.bb_real_invoice_retention_events x where x.invoice_id=p_invoice_id)
    or exists(select 1 from public.telegram_invoice_jobs x where x.invoice_id=p_invoice_id) then
    v_block:=array_append(v_block,'Invoice has linked scan/verification evidence. Preserve and reconcile those attachments before cancellation.');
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
$$;
revoke all on function private.bb_invoice_cancel_extra_blockers_v1(text) from public, anon, authenticated;

create or replace function private.bb_invoice_cancel_plan_v1(p_invoice_id text)
returns jsonb language plpgsql stable set search_path='' as $$
declare v_plan jsonb; v_extra text[]; v_header jsonb;
begin
  v_plan:=private.bb_invoice_cancel_impact_v1(p_invoice_id);
  v_extra:=private.bb_invoice_cancel_extra_blockers_v1(p_invoice_id);
  if cardinality(v_extra)>0 then
    v_plan:=v_plan||jsonb_build_object('eligibleForReview',false,'blockers',coalesce(v_plan->'blockers','[]'::jsonb)||to_jsonb(v_extra));
  end if;
  select to_jsonb(i) into v_header from public.invoices i where i.invoice_id=p_invoice_id;
  return v_plan||jsonb_build_object('previewToken',md5(v_plan::text||coalesce(v_header::text,'')),'mode','PREVIEW_ONLY');
end;
$$;
revoke all on function private.bb_invoice_cancel_plan_v1(text) from public, anon, authenticated;

create or replace function public.bb_sales_history_cancel_preview_v1(p_invoice_id text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_location text;
begin
  if auth.uid() is null or not public.bb_is_admin() or not public.bb_has_module_access('invoice_history','approve') then
    raise exception 'Invoice cancellation requires an active authorized administrator';
  end if;
  select i.location_code into v_location from public.invoices i where i.invoice_id=p_invoice_id;
  if not found then raise exception 'Invoice ID not found'; end if;
  if not public.bb_has_location_access(v_location) then raise exception 'Invoice location access denied'; end if;
  return private.bb_invoice_cancel_plan_v1(p_invoice_id);
end;
$$;
revoke all on function public.bb_sales_history_cancel_preview_v1(text) from public, anon, authenticated;
grant execute on function public.bb_sales_history_cancel_preview_v1(text) to authenticated;

create or replace function public.bb_sales_history_cancel_invoice_v1(
  p_invoice_id text, p_preview_token text, p_confirm_invoice_no text, p_reason text
)
returns jsonb language plpgsql security definer set search_path='' as $$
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
  if auth.uid() is null or not public.bb_is_admin() or not public.bb_has_module_access('invoice_history','approve') then
    raise exception 'Invoice cancellation requires an active authorized administrator';
  end if;
  if length(v_reason)<3 or length(v_reason)>500 then raise exception 'Enter a cancellation reason (3–500 characters)'; end if;
  select u.email into v_actor from public.app_users u where u.user_id=auth.uid() and u.active=true and u.role='admin';
  if v_actor is null then raise exception 'Active admin required'; end if;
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
  );
  select count(*),coalesce(sum(x.qty),0) into v_original_count,v_qty from public.stock_activity x where x.movement_id=s.stock_movement_id;
  v_effect:=jsonb_build_object('stockQty',v_qty,'stockMoveCount',v_original_count,
      'stockMovementId',v_new_move,'originalMovementId',s.stock_movement_id,
      'outstandingRemoved',i.outstanding,'originalPaid',i.amount_paid,'currency',i.currency,
      'walletReleases',v_plan->'walletReleases','cashPostingsReversed',
      (select coalesce(jsonb_agg(to_jsonb(p)),'[]'::jsonb) from public.payments p where p.invoice_id=i.invoice_id and upper(p.payment_method)='CASH'));
  insert into private.bb_invoice_cancellations_v1(invoice_id,invoice_no,customer_id,customer_name,location_code,batch_id,invoice_date,
     cancelled_by,cancelled_by_name,reason,original,cancellation_movement_id,cancellation_effects)
  values(i.invoice_id,i.invoice_no,i.customer_id,i.customer_name_snapshot,i.location_code,i.batch_id,i.invoice_date,
     auth.uid(),v_actor,v_reason,v_snapshot,v_new_move,v_effect);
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
  return jsonb_build_object('success',true,'invoiceId',i.invoice_id,'invoiceNo',i.invoice_no,'status','Cancelled',
    'auditId',v_audit,'stockMovementId',v_new_move,'effects',v_effect);
end;
$$;
revoke all on function public.bb_sales_history_cancel_invoice_v1(text,text,text,text) from public, anon, authenticated;

create or replace function public.bb_sales_history_cancelled_list_v1(p_query text default '',p_limit integer default 100,p_offset integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_query text:=lower(btrim(coalesce(p_query,'')));
begin
  if auth.uid() is null or not public.bb_has_module_access('invoice_history','view') then raise exception 'Invoice History access denied'; end if;
  return jsonb_build_object('success',true,'invoices',coalesce((
    select jsonb_agg(to_jsonb(c) order by c."cancelledAt" desc,c."invoiceId") from (
      select a.invoice_id as "invoiceId",a.invoice_no as "invoiceNo",a.customer_name as customer,a.location_code as "locationCode",
             a.batch_id as "batchId",a.invoice_date as "invoiceDate",a.cancelled_at as "cancelledAt",a.cancelled_by_name as "cancelledBy",
             a.reason,a.original->'invoice'->>'currency' as currency,a.original->'invoice'->>'grand_total' as "grandTotal",
             'Cancelled'::text as status
      from private.bb_invoice_cancellations_v1 a
      where public.bb_has_location_access(a.location_code)
        and (v_query='' or strpos(lower(a.invoice_no),v_query)>0 or strpos(lower(coalesce(a.customer_name,'')),v_query)>0 or lower(a.invoice_id)=v_query)
      order by a.cancelled_at desc,a.invoice_id
      limit greatest(1,least(coalesce(p_limit,100),200)) offset greatest(0,coalesce(p_offset,0))
    ) c
  ),'[]'::jsonb));
end;
$$;
revoke all on function public.bb_sales_history_cancelled_list_v1(text,integer,integer) from public, anon, authenticated;
create or replace function public.bb_sales_history_cancelled_detail_v1(p_invoice_id text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare a private.bb_invoice_cancellations_v1%rowtype;
begin
  if auth.uid() is null or not public.bb_has_module_access('invoice_history','view') then raise exception 'Invoice History access denied'; end if;
  select * into a from private.bb_invoice_cancellations_v1 where invoice_id=p_invoice_id;
  if not found or not public.bb_has_location_access(a.location_code) then raise exception 'Cancelled invoice not found or access denied'; end if;
  return jsonb_build_object('success',true,'status','Cancelled','invoiceId',a.invoice_id,'invoiceNo',a.invoice_no,
    'cancelledAt',a.cancelled_at,'cancelledBy',a.cancelled_by_name,'reason',a.reason,
    'invoice',a.original->'invoice','lines',a.original->'lines','payments',a.original->'payments',
    'stockMovements',a.original->'stockMovements','effects',a.cancellation_effects);
end;
$$;
revoke all on function public.bb_sales_history_cancelled_detail_v1(text) from public, anon, authenticated;
-- No application role can execute the write or archive reader functions until release activation.
