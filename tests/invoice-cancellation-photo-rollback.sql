
do $test$
declare
  base public.invoices%rowtype;
  i public.invoices%rowtype;
  bi public.stock_batch_items%rowtype;
  baseline public.stock_batch_items%rowtype;
  u uuid;
  p_code text;
  v_id text:='BB-CANCEL-TEST-'||substr(md5(random()::text),1,16);
  v_no text:='TEST-CANCEL-'||substr(md5(random()::text),1,12);
  v_plan jsonb; v_res jsonb; v_original jsonb; v_new_id text;
begin
  begin
    select x.* into base from public.invoices x join public.stock_batches b on b.batch_id=x.batch_id
    where upper(b.status)='OPEN' and x.payment_method='Credit'
      and not exists(select 1 from public.customer_credit_settings c where c.customer_id=x.customer_id and c.active)
      and exists(select 1 from public.stock_batch_items z join public.products p on p.product_code=z.product_code where z.batch_id=b.batch_id and z.purchased_pending_qty_snapshot>=1 and coalesce(p.track_stock,true))
      and exists(select 1 from public.app_users au join public.app_user_location_access l on l.user_id=au.user_id join public.app_user_module_access m on m.user_id=au.user_id
        where au.active and au.role<>'admin' and l.location_code=x.location_code and m.module_key='invoice_history' and m.can_view)
    order by x.created_at desc limit 1;
    if not found then raise exception 'No safe synthetic test template'; end if;
    select au.user_id into u from public.app_users au join public.app_user_location_access l on l.user_id=au.user_id join public.app_user_module_access m on m.user_id=au.user_id
      where au.active and au.role<>'admin' and l.location_code=base.location_code and m.module_key='invoice_history' and m.can_view limit 1;
    -- Temporary permission fixture; rolled back with every other test write.
    insert into public.app_user_module_access(user_id,module_key,can_view,can_create,can_edit,can_approve)
      values(u,'action.invoice-history-cancel',true,false,false,true)
      on conflict(user_id,module_key) do update set can_approve=true;
    perform set_config('request.jwt.claim.sub',u::text,true);
    perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
    if public.bb_is_admin() or not public.bb_has_module_access('action.invoice-history-cancel','approve') then raise exception 'Non-admin fixture authorization failed'; end if;
    select z.* into baseline from public.stock_batch_items z join public.products p on p.product_code=z.product_code
      where z.batch_id=base.batch_id and z.purchased_pending_qty_snapshot>=1 and coalesce(p.track_stock,true)
      order by z.product_code limit 1;
    p_code:=baseline.product_code;
    i:=base;
    i.invoice_id:=v_id;i.invoice_no:=v_no;i.subtotal:=1;i.discount:=0;i.grand_total:=1;i.amount_paid:=0;i.change_amount:=0;
    i.outstanding:=1;i.credit_amount:=1;i.reversal_amount:=0;i.status:='Unpaid';i.note:='ROLLBACK ONLY synthetic cancellation test';
    i.bank_payment:=null;i.bank_reference:=null;i.migration_review_required:=false;i.migration_note:=null;
    i.created_at:=now();i.updated_at:=now();i.source_created_at:=now();
    insert into public.invoices select (i).*;
    insert into public.invoice_lines(line_id,invoice_id,invoice_no_snapshot,line_no,entry_type,product_code,display_product_code,product_name_snapshot,qty,unit_snapshot,unit_price,line_total,stock_allocation_json)
    select v_id||'-L1',v_id,v_no,1,'EXACT',p.product_code,p.product_code,p.product_name,1,p.unit,1,1,
      jsonb_build_array(jsonb_build_object('productCode',p.product_code,'source','PURCHASED','qty',1))
    from public.products p where p.product_code=p_code;
    insert into public.bb_real_invoice_files(invoice_id,storage_path,mime_type,uploaded_by,source)
      values(v_id,v_id||'/new.jpg','image/jpeg',u,'pending_scan');
    insert into public.bb_real_invoice_revisions(invoice_id,old_path,new_path,replaced_by,reason)
      values(v_id,v_id||'/old.jpg',v_id||'/new.jpg',u,'Synthetic correction');
    insert into public.bb_real_invoice_verification_log(invoice_id,storage_path,actor,event_type,method)
      values(v_id,v_id||'/old.jpg',u,'initial_upload','ocr_match'),(v_id,v_id||'/new.jpg',u,'replacement','admin_review');
    v_plan:=public.bb_sales_history_cancel_preview_v1(v_id);
    if (v_plan->>'originalPhotoCount')::integer<>2 then raise exception 'Photo preview count wrong';end if;
    if not (v_plan->>'eligibleForReview')::boolean then raise exception 'Synthetic plan rejected: %',v_plan->'blockers'; end if;
    if (v_plan->>'stockQty')::numeric<>1 then raise exception 'Synthetic stock preview incorrect'; end if;
    v_res:=public.bb_sales_history_cancel_invoice_v1(v_id,v_plan->>'previewToken',v_no,'Synthetic cancellation test, forced rollback');
    if v_res->>'status'<>'Cancelled' then raise exception 'Cancellation did not complete'; end if;
    if not exists(select 1 from jsonb_array_elements(public.bb_sales_history_cancelled_list_v1(v_no,50,0)->'invoices') x where x->>'invoiceId'=v_id) then raise exception 'Cancelled list not accessible';end if;
    if public.bb_sales_history_cancelled_detail_v1(v_id)->'invoice'->>'invoice_no'<>v_no then raise exception 'Cancelled detail mismatch';end if;
    begin
      update private.bb_invoice_cancellations_v1 set reason='tampered' where invoice_id=v_id;
      raise exception using errcode='P1235',message='Immutable archive unexpectedly editable';
    exception when sqlstate 'P0001' then
      if sqlerrm not like '%immutable%' then raise; end if;
    end;
    select c.original into v_original from private.bb_invoice_cancellations_v1 c where c.invoice_id=v_id;
    if not found or v_original->'invoice'->>'invoice_no'<>v_no or jsonb_array_length(v_original->'lines')<>1 then raise exception 'Archive preservation failed'; end if;
    if jsonb_array_length(v_original->'realInvoiceFiles')<>1 or jsonb_array_length(v_original->'realInvoiceRevisions')<>1 or jsonb_array_length(v_original->'realInvoiceVerification')<>2 then raise exception 'Scan audit archive mismatch';end if;
    if exists(select 1 from public.bb_real_invoice_files where invoice_id=v_id) or exists(select 1 from public.bb_real_invoice_revisions where invoice_id=v_id) or exists(select 1 from public.bb_real_invoice_verification_log where invoice_id=v_id) then raise exception 'Scan remained in active tables';end if;
    if jsonb_array_length(public.bb_cancelled_invoice_cleanup_candidates(v_id))<>2 then raise exception 'Expected two distinct cleanup candidates';end if;
    if (public.bb_sales_history_cancelled_detail_v1(v_id)->'photoCleanup'->>'pending')::int<>2 then raise exception 'Pending cleanup count incorrect';end if;
    if not public.bb_real_invoice_retention_confirm(v_id,v_id||'/new.jpg','cancelled_original',null) 
      or public.bb_real_invoice_retention_confirm(v_id,v_id||'/wrong.jpg','cancelled_original',null)
      or public.bb_real_invoice_retention_confirm(v_id||'-OTHER',v_id||'/new.jpg','cancelled_original',null) then raise exception 'Cleanup ownership check incorrect';end if;
    if not public.bb_real_invoice_retention_mark(v_id,v_id||'/new.jpg','cancelled_original',null) then raise exception 'Absent object audit mark failed';end if;
    if (public.bb_sales_history_cancelled_detail_v1(v_id)->'photoCleanup'->>'deleted')::int<>1 then raise exception 'Deletion audit count incorrect';end if;
    if public.bb_real_invoice_retention_confirm(v_id,v_id||'/new.jpg','cancelled_original',null) then raise exception 'Deleted path still pending';end if;
    select * into bi from public.stock_batch_items where batch_id=baseline.batch_id and product_code=p_code;
    if bi.pending_qty_snapshot<>baseline.pending_qty_snapshot or bi.sold_qty_snapshot<>baseline.sold_qty_snapshot
       or bi.purchased_pending_qty_snapshot<>baseline.purchased_pending_qty_snapshot or bi.purchased_sold_qty_snapshot<>baseline.purchased_sold_qty_snapshot
       or bi.zero_cost_pending_qty_snapshot<>baseline.zero_cost_pending_qty_snapshot or bi.zero_cost_sold_qty_snapshot<>baseline.zero_cost_sold_qty_snapshot then
      raise exception 'Batch source restoration failed';
    end if;
    if exists(select 1 from public.invoices where invoice_id=v_id) then raise exception 'Cancelled invoice remained active'; end if;
    if public.bb_sales_check_invoice_customer(v_no,i.customer_id)->>'exists'<>'false' then raise exception 'Paper number did not become available'; end if;
    v_new_id:=v_id||'-REPLACEMENT';i.invoice_id:=v_new_id;
    insert into public.invoices select (i).*;
    if not exists(select 1 from public.invoices where invoice_id=v_new_id and invoice_no=v_no and customer_id=i.customer_id) then raise exception 'Replacement number reuse failed'; end if;
    -- Explicit subtransaction rollback. No synthetic or operational changes persist.
    raise exception using errcode='P1234',message='Verified cancellation + archive + exact batch restoration + number reuse';
  exception when sqlstate 'P1234' then
    raise notice 'PASS: synthetic unpaid open batch case; all fixture changes rolled back';
  end;
end;
$test$;
select 'PASS - scanned invoice cancellation, non-admin permission, source restoration, archive, photo cleanup ownership and deletion audit (rolled back)' as test,
  (select count(*) from public.invoices where invoice_id like 'BB-CANCEL-TEST-%') as synthetic_active_rows,
  (select count(*) from private.bb_invoice_cancellations_v1 where invoice_id like 'BB-CANCEL-TEST-%') as synthetic_archive_rows,
  (select count(*) from private.bb_cancelled_invoice_photo_cleanup_v1 where invoice_id like 'BB-CANCEL-TEST-%') as synthetic_cleanup_rows;