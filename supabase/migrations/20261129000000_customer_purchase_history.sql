create or replace function public.stayclean_customer_orders()
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  customer_key text;
begin
  if auth.uid() is null then
    raise exception 'No autorizado' using errcode = '42501';
  end if;
  select account.customer_id into customer_key
  from public.stayclean_customer_accounts account
  where account.auth_user_id = auth.uid();
  if customer_key is null then return '[]'::jsonb; end if;

  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'number', purchase.number,
      'date', purchase.created_at,
      'status', purchase.status,
      'total', purchase.total,
      'items', coalesce((
        select jsonb_agg(jsonb_build_object(
          'product_name', coalesce(line.item->>'product_name', line.item->>'name'),
          'unit_name', line.item->>'unit_name',
          'quantity', line.item->'quantity',
          'unit_price', coalesce(line.item->'unit_price', line.item->'price'),
          'subtotal', coalesce(line.item->'subtotal', line.item->'line_total'),
          'aroma', line.item->>'aroma'
        ) order by line.ordinality)
        from jsonb_array_elements(case when jsonb_typeof(purchase.items) = 'array'
          then purchase.items else '[]'::jsonb end) with ordinality line(item, ordinality)
      ), '[]'::jsonb),
      'customer_name', purchase.customer_name,
      'delivery_address', purchase.delivery_address,
      'delivery_city', purchase.delivery_city,
      'invoice', fiscal.invoice
    ) order by purchase.created_at desc, purchase.number desc)
    from (
      select o.order_number as number, o.created_at, o.status, o.total, o.items,
        o.customer_name, o.delivery_address, o.delivery_city, s.id as sale_id
      from public.orders o
      left join public.sales s on s.sale_number = o.converted_to_sale_number
        and s.customer_id = customer_key
      where o.customer_id = customer_key

      union all

      select s.sale_number, s.created_at, s.status, s.total, s.items,
        s.customer_name, null::text, null::text, s.id
      from public.sales s
      where s.customer_id = customer_key
        and not exists (
          select 1 from public.orders o
          where o.customer_id = customer_key and o.converted_to_sale_number = s.sale_number
        )

      order by created_at desc, number desc
      limit 100
    ) purchase
    left join lateral (
      select jsonb_build_object(
        'tipo_cbte', i.tipo_cbte, 'punto_vta', i.punto_vta, 'nro_cbte', i.nro_cbte,
        'fecha_cbte', i.fecha_cbte, 'cae', i.cae, 'importe_total', i.importe_total
      ) as invoice
      from public.arca_invoices i
      where i.sale_id = purchase.sale_id and i.estado = 'AUTORIZADA'
      order by i.created_at desc
      limit 1
    ) fiscal on true
  ), '[]'::jsonb);
end;
$$;

revoke all on function public.stayclean_customer_orders() from public, anon;
grant execute on function public.stayclean_customer_orders() to authenticated;
