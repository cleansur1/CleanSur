CREATE OR REPLACE FUNCTION public.stayclean_staff_record_sale(p_sale jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_form public.stayclean_presentations; v_factor numeric; v_price numeric; v_unit text; 
  v_req uuid; v_existing record; v_item record; v_p record;
  v_lines jsonb:='[]'::jsonb; v_total numeric:=0; v_before numeric;
  v_qty numeric; v_id text; v_name text; v_reserved numeric; v_customer public.customers; v_multiplier numeric; v_line record; v_payment text; v_pending boolean; v_day date;
begin
  if not public.stayclean_is_staff() then raise exception 'Acceso no autorizado' using errcode='42501'; end if;
  v_req:=(p_sale->>'request_id')::uuid;
  if v_req is null then raise exception 'Identificador requerido'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_req::text,0));
  v_id:='pos-'||v_req::text;
  select id,total into v_existing from public.sales where id=v_id;
  if found then return jsonb_build_object('success',true,'sale_id',v_existing.id,'total',v_existing.total,'replayed',true); end if;
  if jsonb_typeof(p_sale->'items') is distinct from 'array' or jsonb_array_length(p_sale->'items') not between 1 and 100 then raise exception 'Artículos inválidos'; end if;
  v_name:=nullif(trim(p_sale->>'customer_name'),'');
  select * into v_customer from public.customers where id=nullif(p_sale->>'customer_id','') and active;
  v_payment:=coalesce(nullif(trim(p_sale->>'payment_method'),''),'A coordinar');
  if v_payment not in ('Efectivo','Transferencia','Transferencia Bancaria','Efectivo contra entrega','Débito','Crédito','Tarjeta','Mercado Pago','Otro','Cuenta Corriente','Pendiente de pago','A coordinar','Retiro de titular / Consumo propio') then raise exception 'Medio de pago inválido'; end if;
  if v_payment='Retiro de titular / Consumo propio' and (v_customer.id is null or v_customer.internal_withdrawal_enabled is not true) then raise exception 'Retiro de titular no habilitado para este cliente'; end if;
  v_pending:=v_payment in ('Cuenta Corriente','Pendiente de pago','A coordinar');
  if v_pending and v_customer.id is null then raise exception 'Seleccioná un cliente registrado para la venta pendiente'; end if;
  if v_payment='Cuenta Corriente' and v_customer.credit_account_enabled is not true then raise exception 'Cuenta corriente no habilitada'; end if;
  if nullif(p_sale->>'customer_id','') is not null and v_customer.id is null then raise exception 'Cliente inválido'; end if;
  v_day:=(now() at time zone 'America/Argentina/Buenos_Aires')::date;
  if not v_pending and v_payment in ('Efectivo','Efectivo contra entrega') then
    perform pg_catalog.pg_advisory_xact_lock(629411784);
    if exists(select 1 from public.cash_registers where status='CERRADA' and (open_date at time zone 'America/Argentina/Buenos_Aires')::date=v_day) then raise exception 'La caja de hoy ya está cerrada'; end if;
  end if;
  select 1-coalesce(discount_pct,0)/100 into v_multiplier from public.price_lists where id=v_customer.price_list_id;
  for v_item in
    select x.product_id,x.presentation_id,sum(x.quantity) quantity
    from jsonb_to_recordset(p_sale->'items') as x(product_id text,quantity numeric,presentation_id uuid)
    group by x.product_id,x.presentation_id order by x.product_id,x.presentation_id
  loop
    if v_item.quantity is null or v_item.quantity<=0 or v_item.quantity<>trunc(v_item.quantity) then raise exception 'Cantidad inválida'; end if;
    select id,sku,name,sale_unit,current_stock,sale_to_base_factor,sale_price,caviahue_cost,active
    into v_p from public.products where id=v_item.product_id;
    if not found or not v_p.active or (v_item.presentation_id is null and v_p.sale_price<=0) or v_p.sale_to_base_factor<=0 then raise exception 'Producto inválido'; end if;
    v_form:=null;
    if v_item.presentation_id is not null then v_form:=public.stayclean_resolve_presentation(v_item.presentation_id,v_p.id,false); end if;
    v_factor:=coalesce(v_form.factor,v_p.sale_to_base_factor);
    v_price:=round(case when v_customer.cost_price_list_enabled then case when exists(select 1 from public.stayclean_combo_components where combo_sku=v_p.sku) then coalesce(v_form.price,v_p.sale_price) else coalesce(nullif(v_p.caviahue_cost,0)*v_factor, v_p.sale_price*v_factor/v_p.sale_to_base_factor) end else coalesce(v_form.price,v_p.sale_price)*coalesce(v_multiplier,1) end,2);
    if v_price is null or v_price<=0 then raise exception 'Falta un precio válido para %',v_p.name; end if;
    v_unit:=coalesce(v_form.name,v_p.sale_unit);
    v_qty:=v_item.quantity*v_factor;
    if v_item.presentation_id is not null and exists(select 1 from public.stayclean_combo_components where combo_sku=v_p.sku) then
      raise exception 'Las presentaciones no se pueden combinar con recetas de promo';
    end if;
    v_lines:=v_lines||jsonb_build_array(public.stayclean_attach_components(jsonb_build_object('product_id',v_p.id,'product_name',concat_ws(' · ',v_p.name,v_form.name),'unit_name',v_unit,'presentation_id',v_form.id,'presentation_code',v_form.code,'sealed',v_form.sealed,'factor_to_base',v_factor,'quantity',v_item.quantity,'quantity_base',v_qty,'unit_price',v_price,'subtotal',v_item.quantity*v_price),v_p.sku));
    v_total:=v_total+v_item.quantity*v_price;
  end loop;
  perform public.stayclean_validate_cart_stock(v_lines);
  perform public.stayclean_move_sealed(v_lines,-1);
  for v_line in select * from public.stayclean_inventory_lines(v_lines) order by product_id loop
    select current_stock into strict v_before from public.products where id=v_line.product_id for update;
    update public.products set current_stock=v_before-v_line.quantity_base,updated_at=now(),last_sale_date=current_date where id=v_line.product_id;
    insert into public.inventory_movements(id,product_id,product_name,movement_type,quantity_base,unit_used,quantity_input,previous_stock,new_stock,reference_type,reference_id,user_name)
    values(gen_random_uuid()::text,v_line.product_id,v_line.product_name,'VENTA',-v_line.quantity_base,v_line.unit_name,v_line.quantity,v_before,v_before-v_line.quantity_base,'VENTA_POS',v_id,auth.uid()::text);
  end loop;
  insert into public.sales(id,sale_number,date,customer_id,customer_name,items,subtotal,total,payment_method,payment_status,status,user_id,user_name,notes,paid_on,payment_revision)
  values(v_id,'POS-'||left(v_req::text,8),v_day,v_customer.id,coalesce(v_customer.name,v_name,'Consumidor final'),v_lines,v_total,v_total,case when v_payment='Pendiente de pago' then null else v_payment end,case when v_payment='Retiro de titular / Consumo propio' then 'NO_APLICA' when v_pending then 'PENDIENTE' else 'PAGADO' end,'COMPLETADA',null,auth.uid()::text,left(coalesce(p_sale->>'notes',''),500),case when not v_pending and v_payment<>'Retiro de titular / Consumo propio' then v_day end,1);
  insert into public.audit_log(id,user_id,user_name,user_role,action,module,reference_id,details)
  values(gen_random_uuid()::text,auth.uid()::text,auth.uid()::text,'STAFF','CREAR_VENTA','VENTAS',v_id,
      jsonb_build_object('payment_status',case when v_payment='Retiro de titular / Consumo propio' then 'NO_APLICA' when v_pending then 'PENDIENTE' else 'PAGADO' end,'total',v_total,'payment_method',v_payment)::text);
  return jsonb_build_object('success',true,'sale_id',v_id,'total',v_total,'stock_deducted',true,'replayed',false);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.stayclean_staff_dashboard()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
select case when public.stayclean_is_staff() then jsonb_build_object(
 'products', (select count(*) from public.products),
 'stock', (select coalesce(sum(current_stock),0) from public.products),
 'stock_value', (select coalesce(sum(current_stock*caviahue_cost),0) from public.products),
 'purchases', (select count(*) from public.purchases),
 'purchases_total', (select coalesce(sum(total_final),0) from public.purchases),
 'sales', (select count(*) from public.sales where status='COMPLETADA' and payment_status is distinct from 'NO_APLICA'),
 'sales_total', (select coalesce(sum(total),0) from public.sales where status='COMPLETADA' and payment_status is distinct from 'NO_APLICA'),
 'withdrawals_total', (select coalesce(sum(total),0) from public.sales where status='COMPLETADA' and payment_status='NO_APLICA'),
 'withdrawals', (select count(*) from public.sales where status='COMPLETADA' and payment_status='NO_APLICA'),
 'orders', (select count(*) from public.orders),
 'customers', (select count(*) from public.customers),
 'low_stock', (select count(*) from public.products where active and current_stock <= coalesce(min_stock,0))
) else null end
$function$
;
