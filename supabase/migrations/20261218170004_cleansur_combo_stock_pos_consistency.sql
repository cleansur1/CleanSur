CREATE OR REPLACE FUNCTION public.stayclean_public_catalog()
 RETURNS TABLE(id text, sku character varying, name character varying, brand text, description text, sale_unit text, presentation text, available_stock numeric, sale_price numeric, image_url text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select p.id,p.sku,p.name,p.brand,p.description,p.sale_unit,p.presentation,
    case when combo.component_count>0 then coalesce(combo.stock,0)
         else floor(greatest(public.stayclean_loose_stock(p.id,p.current_stock)-public.stayclean_reserved_stock(p.id),0)/p.sale_to_base_factor) end,
    p.sale_price,p.image_url
  from public.products p
  left join lateral (
    select count(*) component_count,
      min(case when component.id is null then 0 else
        floor(greatest(public.stayclean_loose_stock(component.id,component.current_stock)-public.stayclean_reserved_stock(component.id),0)/recipe.quantity) end) stock
    from public.stayclean_combo_components recipe
    left join public.products component on component.sku=recipe.component_sku and component.active
    where recipe.combo_sku=p.sku
  ) combo on true
  where p.active is true and p.publish_online is true and (p.sale_price>0 or exists(select 1 from public.stayclean_presentations f where f.product_id=p.id and f.active and f.online and not f.archived))
  order by p.name;
$function$;

CREATE OR REPLACE FUNCTION public.stayclean_staff_record_sale(p_sale jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_form public.stayclean_presentations; v_factor numeric; v_price numeric; v_unit text; 
  v_req uuid; v_existing record; v_item record; v_p record;
  v_lines jsonb:='[]'::jsonb; v_total numeric:=0; v_before numeric;
  v_qty numeric; v_id text; v_name text; v_reserved numeric; v_customer public.customers; v_multiplier numeric; v_line record;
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
  insert into public.sales(id,sale_number,date,customer_name,items,subtotal,total,payment_method,payment_status,status,user_id,user_name,notes)
  values(v_id,'POS-'||left(v_req::text,8),current_date,coalesce(v_name,'Consumidor final'),v_lines,v_total,v_total,coalesce(nullif(p_sale->>'payment_method',''),'A coordinar'),'PENDIENTE','COMPLETADA',null,auth.uid()::text,left(coalesce(p_sale->>'notes',''),500));
  return jsonb_build_object('success',true,'sale_id',v_id,'total',v_total,'stock_deducted',true,'replayed',false);
end;
$function$;

CREATE OR REPLACE FUNCTION public.stayclean_staff_create_sale(p_sale jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id text; v_item jsonb; v_product record; v_qty numeric;
  v_sub numeric:=0; v_total numeric; v_discount numeric; v_items jsonb:='[]'::jsonb;
  v_customer text; v_name text; v_payment text; v_date date; v_sale_number text;
  v_balance numeric; v_existing record; v_result jsonb; v_reserved numeric; v_line record; v_before numeric;
begin
  if not public.stayclean_is_staff() then raise exception 'Acceso no autorizado' using errcode='42501'; end if;
  v_id:=nullif(trim(p_sale->>'request_id'),'');
  if v_id is null or length(v_id)>100 then raise exception 'Identificador requerido'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_id,0));
  select id,total,items into v_existing from public.sales where id='pos-'||v_id;
  if found then return jsonb_build_object('success',true,'sale_id',v_existing.id,'total',v_existing.total,'replayed',true); end if;
  if jsonb_typeof(p_sale->'items')<>'array' or jsonb_array_length(p_sale->'items') not between 1 and 100 then raise exception 'Items inválidos'; end if;
  v_discount:=coalesce((p_sale->>'discount_amount')::numeric,0);
  if v_discount<0 then raise exception 'Descuento inválido'; end if;
  v_payment:=coalesce(nullif(trim(p_sale->>'payment_method'),''),'Efectivo');
  if v_payment not in ('Efectivo','Transferencia','Tarjeta','Débito','Crédito','Mercado Pago') then raise exception 'Medio de pago no habilitado para esta fase'; end if;
  v_customer:=nullif(trim(p_sale->>'customer_id'),'');
  v_name:=coalesce(nullif(trim(p_sale->>'customer_name'),''),'Consumidor Final');
  v_date:=current_date;
  v_sale_number:='POS-'||left(v_id,12);
  for v_item in select value from jsonb_array_elements(p_sale->'items') loop
    if nullif(v_item->>'product_id','') is null then raise exception 'Falta producto'; end if;
    v_qty:=coalesce((v_item->>'quantity_base')::numeric,0);
    if v_qty<=0 or v_qty<>trunc(v_qty) or v_qty>10000 then raise exception 'Cantidad base inválida'; end if;
    select id,sku,name,current_stock,caviahue_cost,sale_price,base_unit into v_product
    from public.products where id=v_item->>'product_id' and active=true;
    if not found then raise exception 'Producto inexistente'; end if;
    if v_product.sale_price is null or v_product.sale_price<=0 or v_product.sale_price<coalesce(v_product.caviahue_cost,0) then raise exception 'Precio no autorizado para %',v_product.name; end if;
    v_sub:=v_sub+v_qty*v_product.sale_price;
    v_items:=v_items||jsonb_build_array(public.stayclean_attach_components(jsonb_build_object('product_id',v_product.id,'product_name',v_product.name,'unit_name',v_product.base_unit,'quantity',v_qty,'quantity_base',v_qty,'unit_price',v_product.sale_price,'subtotal',v_qty*v_product.sale_price),v_product.sku));
  end loop;
  if v_discount<>0 then raise exception 'Descuentos requieren aprobación y todavía no están habilitados'; end if;
  perform public.stayclean_validate_cart_stock(v_items);
  for v_line in select * from public.stayclean_inventory_lines(v_items) order by product_id loop
    select current_stock into strict v_before from public.products where id=v_line.product_id for update;
    update public.products set current_stock=v_before-v_line.quantity_base,last_sale_date=v_date,updated_at=now() where id=v_line.product_id;
    insert into public.inventory_movements(id,product_id,product_name,movement_type,quantity_base,unit_used,quantity_input,previous_stock,new_stock,unit_cost,reference_type,reference_id,notes,user_name)
    select gen_random_uuid()::text,id,name,'VENTA',-v_line.quantity_base,base_unit,v_line.quantity,v_before,v_before-v_line.quantity_base,caviahue_cost,'VENTA','pos-'||v_id,'Venta POS',auth.uid()::text from public.products where id=v_line.product_id;
  end loop;
  v_total:=v_sub;
  insert into public.sales(id,sale_number,date,customer_id,customer_name,items,subtotal,discount_amount,total,payment_method,payment_status,status,user_id,user_name,notes)
  values('pos-'||v_id,v_sale_number,v_date,v_customer,v_name,v_items,v_sub,0,v_total,v_payment,'PAGADA','COMPLETADA',null,auth.uid()::text,left(coalesce(p_sale->>'notes',''),500));
  insert into public.audit_log(id,user_id,user_name,user_role,action,module,reference_id,details)
  values(gen_random_uuid()::text,auth.uid()::text,auth.uid()::text,'STAFF','CREAR_VENTA','VENTAS','pos-'||v_id,'Venta POS por '||v_total::text);
  return jsonb_build_object('success',true,'sale_id','pos-'||v_id,'sale_number',v_sale_number,'total',v_total,'replayed',false);
end;
$function$;
