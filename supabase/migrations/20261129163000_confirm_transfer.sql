create table public.cleansur_transfer_accreditations (
  order_id text primary key references public.orders(id),
  reference text not null unique,
  amount numeric not null check (amount > 0),
  actor uuid not null,
  confirmed_at timestamptz not null default now()
);
alter table public.cleansur_transfer_accreditations enable row level security;
revoke all on public.cleansur_transfer_accreditations from public, anon, authenticated;
grant select on public.cleansur_transfer_accreditations to service_role;

create function public.cleansur_confirm_transfer(p_order text, p_reference text, p_amount numeric, p_actor uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  o public.orders%rowtype;
  ref text := upper(btrim(p_reference));
  prior public.cleansur_transfer_accreditations%rowtype;
begin
  if not exists (select 1 from public.staff_access where user_id=p_actor and active and role='ADMIN') then
    raise exception 'Acceso fiscal restringido' using errcode='42501';
  end if;
  select * into strict o from public.orders where id=p_order for update;
  if o.payment_method is distinct from 'Transferencia Bancaria'
    or o.status is null or upper(o.status) not in ('NUEVO','PREPARANDO','LISTO','ENTREGADO')
    or o.stock_restored is true or o.mercadopago_order_id is not null then
    raise exception 'El pedido no admite acreditación por transferencia';
  end if;
  if ref is null or length(ref) not between 4 and 100 or p_amount is null or p_amount <> o.total
    or o.total is null or not (o.total > 0 and o.total < 'Infinity'::numeric) then
    raise exception 'La referencia es obligatoria y el importe acreditado debe coincidir con el pedido';
  end if;
  select * into prior from public.cleansur_transfer_accreditations where order_id=p_order;
  if found then
    if prior.reference <> ref or prior.amount <> p_amount then
      raise exception 'El pedido ya tiene otra acreditación';
    end if;
    return;
  end if;
  if coalesce(upper(o.payment_status),'PENDIENTE') not in ('PENDIENTE','PENDING','UNPAID') then
    raise exception 'El pedido ya tiene un estado de pago que requiere revisión';
  end if;
  if o.converted_to_sale_number is not null then
    update public.sales set payment_status='PAGADO'
    where sale_number=o.converted_to_sale_number and status='COMPLETADA'
      and payment_method=o.payment_method and total=o.total;
    if not found then raise exception 'La venta asociada no coincide con el pedido'; end if;
  end if;
  insert into public.cleansur_transfer_accreditations(order_id,reference,amount,actor)
  values(p_order,ref,p_amount,p_actor);
  update public.orders set payment_status='PAGADO',updated_at=now() where id=p_order;
end;
$$;
revoke all on function public.cleansur_confirm_transfer(text,text,numeric,uuid) from public, anon, authenticated;
grant execute on function public.cleansur_confirm_transfer(text,text,numeric,uuid) to service_role;
