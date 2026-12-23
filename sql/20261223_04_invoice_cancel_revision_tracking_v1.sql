CREATE OR REPLACE FUNCTION public.bb_sales_history_revision_core_access_v1()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(to_char(max(x.updated_at),'YYYYMMDDHH24MISSUS'),'0')
  from (
    select updated_at from public.invoices
    union all select updated_at from public.invoice_lines
    union all select updated_at from public.payments
    union all select updated_at from public.sales_returns
    union all select c.cancelled_at as updated_at from private.bb_invoice_cancellations_v1 c
  ) x;
$function$;

CREATE OR REPLACE FUNCTION public.bb_invoice_history_mobile_revision()
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_revision text;
begin
  if not private.bb_invoice_history_mobile_has_access() then
    raise exception 'Mobile Invoice History access denied';
  end if;

  select coalesce(to_char(max(x.updated_at),'YYYYMMDDHH24MISSUS'),'0')
  into v_revision
  from (
    select i.updated_at
    from public.invoices i
    left join public.customers c on c.customer_id=i.customer_id
    where private.bb_invoice_history_mobile_location_allowed(
      coalesce(i.location_code,c.location_code,'')
    )

    union all

    select il.updated_at
    from public.invoice_lines il
    join public.invoices i on i.invoice_id=il.invoice_id
    left join public.customers c on c.customer_id=i.customer_id
    where private.bb_invoice_history_mobile_location_allowed(
      coalesce(i.location_code,c.location_code,'')
    )

    union all

    select p.updated_at
    from public.payments p
    join public.invoices i on i.invoice_id=p.invoice_id
    left join public.customers c on c.customer_id=i.customer_id
    where private.bb_invoice_history_mobile_location_allowed(
      coalesce(i.location_code,c.location_code,'')
    )

    union all

    select r.updated_at
    from public.sales_returns r
    join public.invoices i on i.invoice_id=r.invoice_id
    left join public.customers c on c.customer_id=i.customer_id
    where private.bb_invoice_history_mobile_location_allowed(
      coalesce(i.location_code,c.location_code,'')
    )
    union all select c.cancelled_at as updated_at from private.bb_invoice_cancellations_v1 c where private.bb_invoice_history_mobile_location_allowed(coalesce(c.location_code,''))
  ) x;

  return v_revision;
end;
$function$;

CREATE OR REPLACE FUNCTION public.bb_sales_support_your_invoices_revision()
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_staff_id text;
  v_revision text;
begin
  if not public.bb_is_active_user() then
    raise exception 'BIG BROTHER access denied';
  end if;

  if not public.bb_is_admin()
     and not public.bb_has_module_access('route.sales-support-your-invoices','view') then
    raise exception 'Your Invoices access denied';
  end if;

  select au.staff_id
  into v_staff_id
  from public.app_users au
  where au.user_id=auth.uid()
    and au.active=true;

  if not public.bb_is_admin() and (v_staff_id is null or trim(v_staff_id)='') then
    raise exception 'Staff profile is required for Your Invoices';
  end if;

  select coalesce(to_char(max(x.updated_at),'YYYYMMDDHH24MISSUS'),'0')
  into v_revision
  from (
    select i.updated_at
    from public.invoices i
    where (public.bb_is_admin() or private.bb_is_current_permanent_salesman(coalesce(i.location_code,'')))

    union all

    select il.updated_at
    from public.invoice_lines il
    join public.invoices i on i.invoice_id=il.invoice_id
    where (public.bb_is_admin() or private.bb_is_current_permanent_salesman(coalesce(i.location_code,'')))

    union all

    select p.updated_at
    from public.payments p
    join public.invoices i on i.invoice_id=p.invoice_id
    where (public.bb_is_admin() or private.bb_is_current_permanent_salesman(coalesce(i.location_code,'')))

    union all

    select r.updated_at
    from public.sales_returns r
    join public.invoices i on i.invoice_id=r.invoice_id
    where (public.bb_is_admin() or private.bb_is_current_permanent_salesman(coalesce(i.location_code,'')))
    union all select c.cancelled_at as updated_at from private.bb_invoice_cancellations_v1 c where (public.bb_is_admin() or private.bb_is_current_permanent_salesman(coalesce(c.location_code,'')))
  ) x;

  return v_revision;
end;
$function$;

CREATE OR REPLACE FUNCTION public.bb_sales_support_your_collection_revision()
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_staff_id text;
  v_revision text;
begin
  if not public.bb_is_active_user() then
    raise exception 'BIG BROTHER access denied';
  end if;

  if not public.bb_is_admin()
     and not public.bb_has_module_access('route.sales-support-your-collection','view') then
    raise exception 'Your Collection access denied';
  end if;

  select au.staff_id
  into v_staff_id
  from public.app_users au
  where au.user_id=auth.uid()
    and au.active=true;

  if coalesce(trim(v_staff_id),'')='' then
    raise exception 'Staff profile is required for Your Collection';
  end if;

  select coalesce(to_char(max(x.updated_at),'YYYYMMDDHH24MISSUS'),'0')
  into v_revision
  from (
    select i.updated_at
    from public.invoices i
    where private.bb_is_current_permanent_salesman(coalesce(i.location_code,''))

    union all

    select c.updated_at
    from public.daily_cash_closes c
    where exists(
      select 1
      from public.daily_cash_close_invoices ci
      join public.invoices i on i.invoice_id=ci.invoice_id
      where ci.close_id=c.close_id
        and private.bb_is_current_permanent_salesman(
              coalesce(i.location_code,ci.location_code,'')
            )
    )

    union all

    select ci.created_at
    from public.daily_cash_close_invoices ci
    join public.invoices i on i.invoice_id=ci.invoice_id
    where private.bb_is_current_permanent_salesman(
            coalesce(i.location_code,ci.location_code,'')
          )

    union all

    select r.updated_at
    from public.daily_cash_requests r
    where exists(
      select 1
      from public.daily_cash_request_invoices ri
      join public.invoices i on i.invoice_id=ri.invoice_id
      where ri.request_id=r.request_id
        and private.bb_is_current_permanent_salesman(
              coalesce(i.location_code,ri.location_code,'')
            )
    )

    union all

    select ri.created_at
    from public.daily_cash_request_invoices ri
    join public.invoices i on i.invoice_id=ri.invoice_id
    where private.bb_is_current_permanent_salesman(
            coalesce(i.location_code,ri.location_code,'')
          )
    union all select c.cancelled_at as updated_at from private.bb_invoice_cancellations_v1 c where private.bb_is_current_permanent_salesman(coalesce(c.location_code,''))
  ) x;

  return v_revision;
end;
$function$;

CREATE OR REPLACE FUNCTION public.bb_dcc_mobile_revision()
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_revision text;
begin
  if not public.bb_dcc_mobile_has_access('view') then
    raise exception 'Daily Cash Collection access denied';
  end if;
  select coalesce(to_char(max(x.updated_at),'YYYYMMDDHH24MISSUS'),'0')
  into v_revision
  from (
    select updated_at from public.invoices
    union all select updated_at from public.daily_cash_closes
    union all select created_at as updated_at from public.daily_cash_close_invoices
    union all select updated_at from public.daily_cash_requests
    union all select created_at as updated_at from public.daily_cash_request_invoices
    union all select c.cancelled_at as updated_at from private.bb_invoice_cancellations_v1 c
  ) x;
  return v_revision;
end;
$function$;

CREATE OR REPLACE FUNCTION public.bb_dcc_revision()
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_revision text;
begin
  if not public.bb_has_module_access('daily_cash_collection','view') then
    raise exception 'Daily Cash Collection access denied';
  end if;

  select coalesce(to_char(max(x.updated_at),'YYYYMMDDHH24MISSUS'),'0')
  into v_revision
  from (
    select updated_at from public.invoices
    union all select updated_at from public.payments
    union all select updated_at from public.sales_returns
    union all select updated_at from public.daily_cash_closes
    union all select created_at as updated_at from public.daily_cash_close_invoices
    union all select updated_at from public.daily_cash_requests
    union all select created_at as updated_at from public.daily_cash_request_invoices
    union all select c.cancelled_at as updated_at from private.bb_invoice_cancellations_v1 c
  ) x;
  return v_revision;
end;
$function$;

CREATE OR REPLACE FUNCTION public.bb_ar_revision()
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_ts timestamptz;
begin
  if not public.bb_has_module_access('accounts_receivable','view') then
    raise exception 'Accounts Receivable access denied';
  end if;

  select greatest(
    coalesce((select max(updated_at) from public.invoices),'epoch'::timestamptz),
    coalesce((select max(updated_at) from public.payments),'epoch'::timestamptz),
    coalesce((select max(updated_at) from public.ar_payment_requests),'epoch'::timestamptz)
,
    coalesce((select max(cancelled_at) from private.bb_invoice_cancellations_v1),'epoch'::timestamptz)
  ) into v_ts;

  return to_char(v_ts at time zone 'UTC','YYYYMMDDHH24MISSUS');
end;
$function$;

CREATE OR REPLACE FUNCTION public.bb_payment_history_revision(p_source text DEFAULT 'invoice'::text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_ts timestamptz;
begin
  if lower(trim(coalesce(p_source,'')))='receivable' then
    if not (public.bb_has_module_access('ar_payment_history','view') or public.bb_has_module_access('route.ar-payment-history','view')) then
      raise exception 'Receivable Payment History access denied';
    end if;
  elsif not public.bb_has_module_access(public.bb_payment_history_module(p_source),'view') then
    raise exception 'Payment History access denied';
  end if;
  select greatest(
    coalesce(max(p.updated_at),'epoch'::timestamptz),
    coalesce((select max(i.updated_at) from public.invoices i),'epoch'::timestamptz)
,
    coalesce((select max(cancelled_at) from private.bb_invoice_cancellations_v1),'epoch'::timestamptz)
  ) into v_ts
  from public.payments p
  where case when lower(trim(coalesce(p_source,'')))='receivable'
    then lower(coalesce(p.payment_source,''))<>'invoice'
    else lower(coalesce(p.payment_source,''))='invoice' end;
  return to_char(v_ts at time zone 'UTC','YYYYMMDDHH24MISSUS');
end;
$function$;