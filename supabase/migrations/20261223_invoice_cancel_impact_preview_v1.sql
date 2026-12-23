
-- Initial cancellation impact inspection. No posting mutation in this migration.
create or replace function private.bb_invoice_cancel_impact_v1(p_invoice_id text)
returns jsonb language plpgsql stable set search_path = '' as $$
declare
  i public.invoices%rowtype;
  s public.sales_stock_sync%rowtype;
  b public.stock_batches%rowtype;
  v_issues text[] := array[]::text[];
  v_moves jsonb := '[]'::jsonb;
  v_payments jsonb := '[]'::jsonb;
  v_stock_total numeric;
  v_expected_qty numeric;
  v_paid numeric;
  v_wallet jsonb := '[]'::jsonb;
begin
  select * into i from public.invoices where invoice_id = nullif(btrim(p_invoice_id),'');
  if not found then raise exception 'Invoice ID not found'; end if;
  if lower(coalesce(i.status,'')) in ('cancelled','canceled','void','reversed') then
    v_issues := array_append(v_issues,'Invoice is already cancelled or reversed.');
  end if;
  if i.migration_review_required then
    v_issues := array_append(v_issues,'Invoice requires historical migration review.');
  end if;
  if i.batch_id is not null then
    select * into b from public.stock_batches where batch_id=i.batch_id;
    if not found or upper(coalesce(b.status,'')) not in ('OPEN','CLEARED') or b.closed_at is not null then
      v_issues := array_append(v_issues,'Original batch is closed or unavailable; use the controlled reversal workflow.');
    end if;
  elsif nullif(btrim(coalesce(i.batch_number,'')),'') is not null then
    v_issues := array_append(v_issues,'Historical batch link is unresolved.');
  end if;
  if coalesce(i.reversal_amount,0)<>0 or exists(select 1 from public.sales_returns r where r.invoice_id=i.invoice_id) then
    v_issues := array_append(v_issues,'An existing sales return/reversal must be reconciled first.');
  end if;
  if exists(select 1 from public.ar_request_allocations a where a.invoice_id=i.invoice_id)
      or exists(select 1 from public.payment_allocations a where a.invoice_id=i.invoice_id)
      or exists(select 1 from public.payments p where p.invoice_id=i.invoice_id and upper(btrim(coalesce(p.payment_source,'')))<>'INVOICE') then
    v_issues := array_append(v_issues,'A later/shared A/R payment or request is linked; reverse it through the existing authorized controls first.');
  end if;
  if exists(select 1 from public.daily_cash_close_invoices a where a.invoice_id=i.invoice_id)
      or exists(select 1 from public.daily_cash_request_invoices a where a.invoice_id=i.invoice_id)
      or exists(select 1 from public.daily_receivable_cash_collections a where a.invoice_id=i.invoice_id) then
    v_issues := array_append(v_issues,'A submitted or closed cash collection is linked; reconcile it first.');
  end if;
  if exists(select 1 from public.bb_bank_refund_ledger a where a.invoice_id=i.invoice_id)
      or exists(select 1 from public.bb_closed_collection_refund_adjustments a where a.invoice_id=i.invoice_id)
      or exists(select 1 from public.bb_invoice_direct_refunds a where a.invoice_id=i.invoice_id)
      or exists(select 1 from public.bb_salesman_refund_deductions a where a.invoice_id=i.invoice_id) then
    v_issues := array_append(v_issues,'A refund or settlement adjustment is linked; reconcile it first.');
  end if;
  -- Original stock movements must match the complete invoice line allocation.
  select * into s from public.sales_stock_sync where invoice_id=i.invoice_id;
  if not found or nullif(btrim(s.stock_movement_id),'') is null then
    v_issues := array_append(v_issues,'Original stock movement cannot be identified.');
  else
    if exists(select 1 from public.sales_stock_sync x where x.stock_movement_id=s.stock_movement_id and x.invoice_id<>i.invoice_id) then
      v_issues := array_append(v_issues,'Original stock movement is shared or ambiguous.');
    end if;
    if exists(select 1 from public.stock_activity a where a.movement_id=s.stock_movement_id and
       (a.qty<=0 or upper(coalesce(a.flow,''))<>'OUTFLOW'
        or upper(coalesce(a.to_bucket,''))<>'EXTERNAL'
        or nullif(btrim(a.from_location_code),'') is null
        or (i.batch_id is null and (a.batch_id is not null or upper(coalesce(a.movement_type,''))<>'DIRECT_SALE' or upper(coalesce(a.from_bucket,'')) not in ('WAREHOUSE_GOOD','WAREHOUSE_ZERO_COST')))
        or (i.batch_id is not null and (a.batch_id is distinct from i.batch_id or upper(coalesce(a.movement_type,''))<>'BATCH_SALE' or upper(coalesce(a.from_bucket,'')) not in ('BATCH_PENDING','BATCH_ZERO_COST'))))) then
      v_issues := array_append(v_issues,'Original stock movement contains an unsupported source.');
    end if;
    if exists (
      with expected as (
        select v.product_code,sum(v.qty)::numeric qty from public.v_invoice_stock_sales v where v.invoice_id=i.invoice_id group by v.product_code
      ), actual as (
        select a.product_code,sum(a.qty)::numeric qty from public.stock_activity a where a.movement_id=s.stock_movement_id group by a.product_code
      )
      select 1 from expected e full join actual a using(product_code) where abs(coalesce(e.qty,0)-coalesce(a.qty,0))>0.000001
    ) then
      v_issues := array_append(v_issues,'Original stock quantity does not match invoice items.');
    end if;
    select coalesce(sum(a.qty),0),
      coalesce(jsonb_agg(jsonb_build_object(
        'transactionId',a.transaction_id,'productCode',a.product_code,'productName',a.product_name_snapshot,'qty',a.qty,
        'bucket',a.from_bucket,'location',a.from_location_code,'batchId',a.batch_id,'expiry',a.expiry_date,
        'unitCost',a.unit_cost,'lotId',a.lot_id,'purchaseItemId',a.purchase_item_id
      ) order by a.transaction_id),'[]'::jsonb) into v_stock_total,v_moves
    from public.stock_activity a where a.movement_id=s.stock_movement_id;
    if coalesce(v_stock_total,0)<=0 then v_issues := array_append(v_issues,'No original stock movements found.'); end if;
    if i.batch_id is not null and exists(
      with returned as (
        select a.product_code,sum(a.qty) qty,
          sum(case when a.from_bucket='BATCH_PENDING' then a.qty else 0 end) purchased,
          sum(case when a.from_bucket='BATCH_ZERO_COST' then a.qty else 0 end) zero_cost
        from public.stock_activity a where a.movement_id=s.stock_movement_id group by a.product_code
      )
      select 1 from returned r left join public.stock_batch_items bi on bi.batch_id=i.batch_id and bi.product_code=r.product_code
      where bi.product_code is null or bi.sold_qty_snapshot+0.000001<r.qty
        or bi.purchased_sold_qty_snapshot+0.000001<r.purchased or bi.zero_cost_sold_qty_snapshot+0.000001<r.zero_cost
    ) then
      v_issues := array_append(v_issues,'Batch sold quantity or source totals no longer reconcile.');
    end if;
  end if;
  select coalesce(sum(p.amount),0),coalesce(jsonb_agg(jsonb_build_object(
      'paymentId',p.payment_id,'method',p.payment_method,'amount',p.amount,'currency',p.currency,
      'transactionId',p.transaction_id,'source',p.payment_source,'cashUSD',p.physical_cash_usd,'cashKHR',p.physical_cash_khr
    ) order by p.payment_id),'[]'::jsonb)
    into v_paid,v_payments from public.payments p where p.invoice_id=i.invoice_id;
  if abs(v_paid-coalesce(i.amount_paid,0))>(case when upper(i.currency)='KHR' then 0.5 else 0.005 end) then
    v_issues := array_append(v_issues,'Invoice payment total does not match the original payment ledger.');
  end if;
  if exists(select 1 from public.payments p where p.invoice_id=i.invoice_id and
      (p.migration_review_required or p.amount<0 or upper(coalesce(p.payment_method,'')) not in ('CASH','BANK')
      or upper(coalesce(p.currency,''))<>upper(i.currency)
      or exists(select 1 from public.payment_allocations a where a.payment_id=p.payment_id)
      or exists(select 1 from public.company_deposits a where a.payment_id=p.payment_id)
      or exists(select 1 from public.ar_payment_requests a where a.payment_id=p.payment_id)
      or exists(select 1 from private.bb_ar_consolidated_request_sources a where a.payment_id=p.payment_id)
      or exists(select 1 from public.telegram_ar_jobs a where a.payment_id=p.payment_id))) then
    v_issues := array_append(v_issues,'Payment contains a linked or unsupported posting; reconcile it first.');
  end if;
  if exists(
    select 1 from public.payments p where p.invoice_id=i.invoice_id and upper(p.payment_method)='BANK'
    and (
      (select count(*) from public.bb_bank_balance_allocations a where a.payment_id=p.payment_id and a.reversed_at is null)<>1
      or not exists(select 1 from public.bb_bank_balance_allocations a
        join public.bb_verified_bank_transactions t on t.transaction_id=a.transaction_id
        where a.payment_id=p.payment_id and a.reversed_at is null and a.payment_source='INVOICE'
        and t.status in ('AVAILABLE','USED') and upper(btrim(a.transaction_id))=upper(btrim(p.transaction_id))
        and abs(a.applied_invoice_amount-p.amount)<=(case when upper(p.currency)='KHR' then 0.5 else 0.005 end))
    )
  ) then
    v_issues := array_append(v_issues,'A bank payment lacks an exact active verified wallet allocation; reconcile it first.');
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('transactionId',a.transaction_id,'amount',a.applied_bank_amount,
    'currency',t.currency,'invoiceAmount',a.applied_invoice_amount,'rounding',a.rounding_bank_amount) order by a.allocation_id),'[]'::jsonb)
    into v_wallet from public.bb_bank_balance_allocations a
    join public.payments p on p.payment_id=a.payment_id
    join public.bb_verified_bank_transactions t on t.transaction_id=a.transaction_id
    where p.invoice_id=i.invoice_id and a.reversed_at is null;
  return jsonb_build_object(
    'invoiceId',i.invoice_id,'invoiceNo',i.invoice_no,'invoiceDate',i.invoice_date,'customerId',i.customer_id,
    'customer',i.customer_name_snapshot,'location',i.location_code,'batchId',i.batch_id,
    'batchStatus',b.status,'currency',i.currency,'grandTotal',i.grand_total,'amountPaid',i.amount_paid,'outstanding',i.outstanding,
    'stockMoves',v_moves,'stockMovementId',s.stock_movement_id,'stockQty',coalesce(v_stock_total,0),'payments',v_payments,
    'walletReleases',v_wallet,'eligibleForReview',cardinality(v_issues)=0,'blockers',to_jsonb(v_issues),'mode','PREVIEW_ONLY'
  );
end;
$$;
revoke all on function private.bb_invoice_cancel_impact_v1(text) from public, anon, authenticated;
create or replace function public.bb_sales_history_cancel_preview_v1(p_invoice_id text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_location text;
begin
  if auth.uid() is null or not public.bb_is_admin() or not public.bb_has_module_access('invoice_history','approve') then
    raise exception 'Invoice cancellation requires an active authorized administrator';
  end if;
  select i.location_code into v_location from public.invoices i where i.invoice_id=p_invoice_id;
  if not found then raise exception 'Invoice ID not found'; end if;
  if not public.bb_has_location_access(v_location) then raise exception 'Invoice location access denied'; end if;
  return private.bb_invoice_cancel_impact_v1(p_invoice_id);
end;
$$;
revoke all on function public.bb_sales_history_cancel_preview_v1(text) from public, anon, authenticated;
grant execute on function public.bb_sales_history_cancel_preview_v1(text) to authenticated;
-- Intentionally no cancellation-writing RPC, no data deletion, and no UI activation in this migration.
