
create or replace function private.bb_invoice_cancel_archive_immutable_v1()
returns trigger language plpgsql set search_path='' as $$
begin raise exception 'Cancelled invoice history is immutable';end;
$$;
revoke all on function private.bb_invoice_cancel_archive_immutable_v1() from public,anon,authenticated;
drop trigger if exists bb_cancel_archive_immutable on private.bb_invoice_cancellations_v1;
create trigger bb_cancel_archive_immutable before update or delete on private.bb_invoice_cancellations_v1 for each row execute function private.bb_invoice_cancel_archive_immutable_v1();
alter function public.bb_sales_history_cancel_access_v1() security invoker;
-- Legacy hard-delete is disabled even for cached clients, and the core is no longer callable.
create or replace function public.bb_sales_history_delete_invoice(p_invoice_no text)
returns jsonb language plpgsql security definer set search_path='' as $$
begin raise exception 'Permanent invoice deletion is disabled. Refresh Invoice History and use Cancel Invoice.';end;
$$;
create or replace function public.bb_sales_history_delete_invoice_core_access_v1(p_invoice_no text)
returns jsonb language plpgsql security definer set search_path='' as $$
begin raise exception 'Permanent invoice deletion is disabled. Use the audited cancellation workflow.';end;
$$;
revoke all on function public.bb_sales_history_delete_invoice(text) from public,anon,authenticated;
revoke all on function public.bb_sales_history_delete_invoice_core_access_v1(text) from public,anon,authenticated;
-- Enable the exact-ID, permission- and location-gated cancellation and history endpoints.
grant execute on function public.bb_sales_history_cancel_invoice_v1(text,text,text,text) to authenticated;
grant execute on function public.bb_sales_history_cancelled_list_v1(text,integer,integer) to authenticated;
grant execute on function public.bb_sales_history_cancelled_detail_v1(text) to authenticated;
