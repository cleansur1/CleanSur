create function public.cleansur_confirm_transfer_total(p_order text, p_actor uuid)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
declare
  order_total numeric;
  internal_reference text;
begin
  if not exists (
    select 1 from public.staff_access where user_id = p_actor and active and role = 'ADMIN'
  ) then
    raise exception 'Acceso fiscal restringido' using errcode = '42501';
  end if;

  select total into strict order_total from public.orders where id = p_order for update;
  select reference into internal_reference
    from public.cleansur_transfer_accreditations where order_id = p_order;

  perform public.cleansur_confirm_transfer(
    p_order, coalesce(internal_reference, 'CLEANSUR:' || md5(p_order)), order_total, p_actor
  );
end;
$$;

revoke all on function public.cleansur_confirm_transfer_total(text, uuid) from public, anon, authenticated;
grant execute on function public.cleansur_confirm_transfer_total(text, uuid) to service_role;
