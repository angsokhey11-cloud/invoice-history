CREATE OR REPLACE FUNCTION public.bb_invoice_history_desktop_snapshot_v1(p_scope text DEFAULT 'assigned', p_full boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_rows jsonb;
  v_limit integer := 30;
  v_more boolean;
begin
  if auth.uid() is null or not public.bb_is_active_user() then
    raise exception 'Invoice History access denied';
  end if;
  if p_scope = 'all' then
    if not (public.bb_has_module_access('route.history','view') or public.bb_has_module_access('invoice_history','view')) then raise exception 'Invoice History access denied'; end if;
  elsif p_scope = 'assigned' then
    if not (public.bb_has_module_access('invoice_history','view') or public.bb_has_module_access('daily_sale_summary','view')) then raise exception 'Invoice History access denied'; end if;
  else
    raise exception 'Invalid Invoice History scope';
  end if;

  with selected as materialized (
    select i.invoice_id, i.invoice_date, i.invoice_no, coalesce(i.created_at,i.source_created_at) as created_at
    from public.invoices i
    left join public.customers c on c.customer_id=i.customer_id
    where (p_scope='all' or public.bb_has_location_access(coalesce(i.location_code,c.location_code,'')))
    order by i.invoice_date desc, i.invoice_no desc, i.invoice_id desc
    limit (case when p_full then null else v_limit+1 end)
  ), page_ids as materialized (
    select * from selected
    order by invoice_date desc, invoice_no desc, invoice_id desc
    limit (case when p_full then null else v_limit end)
  )
  select coalesce(
    jsonb_agg(row_json order by invoice_date desc, invoice_no desc, invoice_id desc),
    '[]'::jsonb
  )
  , (select count(*)>v_limit from selected)
  into v_rows,v_more
  from (
    select
      i.invoice_date,
      i.invoice_no,
      i.invoice_id,
      coalesce(i.created_at,i.source_created_at) as created_at,
      jsonb_build_object(
        'invoiceId',i.invoice_id,
        'invoiceNo',i.invoice_no,
        'invoiceDate',i.invoice_date::text,
        'createdAt',coalesce(i.created_at,i.source_created_at),
        'updatedAt',i.updated_at,
        'customerId',coalesce(i.customer_id,''),
        'customer',coalesce(i.customer_name_snapshot,''),
        'phone',coalesce(c.phone,''),
        'address',coalesce(c.address,''),
        'locationCode',coalesce(i.location_code,c.location_code,''),
        'salespersonStaffId',coalesce(i.salesperson_staff_id,''),
        'salesperson',coalesce(i.salesperson_name_snapshot,''),
        'paymentMethod',coalesce(i.payment_method,''),
        'currency',coalesce(i.currency,'USD'),
        'exchangeRate',coalesce(i.exchange_rate,1),
        'subtotal',coalesce(i.subtotal,0),
        'discount',coalesce(i.discount,0),
        'grandTotal',coalesce(i.grand_total,0),
        'amountPaid',coalesce(i.amount_paid,0),
        'outstanding',coalesce(i.outstanding,0),
        'status',coalesce(i.status,''),
        'invoiceType',case when coalesce(i.outstanding,0)>0 then 'Credit' else 'Paid' end,
        'dueDate',coalesce(i.due_date::text,''),
        'bankPayment',coalesce(i.bank_payment,''),
        'bankReference',coalesce(i.bank_reference,''),
        'batchNumber',coalesce(i.batch_number,''),
        'shippingTo',coalesce(i.shipping_to_legacy,''),
        'note',coalesce(i.note,''),
        'reversalStatus',coalesce(rev.reversal_status,''),
        'reversalRemark',coalesce(rev.reversal_remark,''),
        'originalQty',coalesce(rev.original_qty,0),
        'reversedQty',coalesce(rev.reversed_qty,0),
        'remainingQty',coalesce(rev.remaining_qty,0),
        '_bbDetail',case when not p_full and (p_scope='all' or public.bb_has_location_access(i.location_code)) then private.bb_invoice_history_page_detail_v2(i.invoice_id)->'invoice' else null end
      ) row_json
    from page_ids ids
    join public.invoices i on i.invoice_id=ids.invoice_id
    left join public.customers c on c.customer_id=i.customer_id
    left join lateral public.bb_invoice_reversal_state_internal(i.invoice_id) rev on true

  ) q;

  return jsonb_build_object(
    'success',true,
    'scope',p_scope,
    'revision',public.bb_sales_history_revision_core_access_v1(),
    'hasMore',not p_full and coalesce(v_more,false),
    'invoices',v_rows
  );
end;
$function$
;
REVOKE ALL ON FUNCTION public.bb_invoice_history_desktop_snapshot_v1(text,boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.bb_invoice_history_desktop_snapshot_v1(text,boolean) TO authenticated;
