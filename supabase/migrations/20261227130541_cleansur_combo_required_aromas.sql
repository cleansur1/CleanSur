-- Expose only published active promotions and their registered aroma choices.
CREATE OR REPLACE FUNCTION public.stayclean_public_combo_aromas()
RETURNS TABLE(combo_id text, component_id text, component_name text, aroma text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT combo.id, component.id, component.name::text, opt.aroma
 FROM public.stayclean_combo_components recipe
 JOIN public.products combo ON combo.sku=recipe.combo_sku AND combo.active AND combo.publish_online
 JOIN public.products component ON component.sku=recipe.component_sku AND component.active
 CROSS JOIN LATERAL (
   SELECT DISTINCT v.variant_name AS aroma FROM public.product_variants v
    WHERE v.product_id=component.id AND v.active AND nullif(btrim(v.variant_name),'') IS NOT NULL
   UNION
   SELECT a.aroma FROM public.stayclean_public_catalog_aromas() a
    WHERE a.product_id=component.id AND NOT EXISTS (SELECT 1 FROM public.product_variants v WHERE v.product_id=component.id AND v.active)
 ) opt
 ORDER BY 1,2,4
$function$;
REVOKE ALL ON FUNCTION public.stayclean_public_combo_aromas() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stayclean_public_combo_aromas() TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.stayclean_attach_components(p_line jsonb, p_sku text)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO ''
AS $function$
DECLARE components jsonb := '[]'::jsonb; expected integer; row_data record; selected jsonb; chosen text; required_count integer := 0; labels text[] := '{}';
BEGIN
 SELECT count(*) INTO expected FROM public.stayclean_combo_components c WHERE c.combo_sku=p_sku;
 IF expected=0 THEN RETURN p_line; END IF;
 selected:=coalesce(nullif(p_line->'component_aromas','null'::jsonb),'{}'::jsonb);
 IF jsonb_typeof(selected)<>'object' THEN RAISE EXCEPTION 'Selección de aromas inválida'; END IF;
 FOR row_data IN
   SELECT c.quantity,p.id,p.name,p.base_unit FROM public.stayclean_combo_components c
   LEFT JOIN public.products p ON p.sku=c.component_sku AND p.active WHERE c.combo_sku=p_sku ORDER BY p.id
 LOOP
   IF row_data.id IS NULL THEN RAISE EXCEPTION 'Falta un componente de %',p_sku; END IF;
   chosen:=NULL;
   IF EXISTS (SELECT 1 FROM public.stayclean_public_combo_aromas() a WHERE a.combo_id=p_line->>'product_id' AND a.component_id=row_data.id) THEN
     required_count:=required_count+1;
     SELECT a.aroma INTO chosen FROM public.stayclean_public_combo_aromas() a
      WHERE a.combo_id=p_line->>'product_id' AND a.component_id=row_data.id
      AND lower(btrim(a.aroma))=lower(btrim(selected->>row_data.id)) ORDER BY a.aroma LIMIT 1;
     IF chosen IS NULL THEN RAISE EXCEPTION 'Seleccioná un aroma válido para %',row_data.name; END IF;
     labels:=array_append(labels,row_data.name||': '||chosen);
   END IF;
   components:=components||jsonb_build_array(jsonb_build_object('product_id',row_data.id,'product_name',row_data.name,
      'quantity_base',row_data.quantity*(p_line->>'quantity')::numeric,'quantity',row_data.quantity*(p_line->>'quantity')::numeric,'unit_name',row_data.base_unit,'aroma',chosen));
 END LOOP;
 IF (SELECT count(*) FROM jsonb_object_keys(selected))<>required_count THEN RAISE EXCEPTION 'Selección de aromas inválida para el combo'; END IF;
 IF cardinality(labels)>0 THEN p_line:=p_line||jsonb_build_object('product_name',(p_line->>'product_name')||' · '||array_to_string(labels,' · ')); END IF;
 RETURN p_line||jsonb_build_object('components',components);
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_web_order_with_stock_deduction(p_order jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_form public.stayclean_presentations; v_factor numeric;  v_req uuid; v_old jsonb; v_lines jsonb:='[]'::jsonb; v_line record; v_p record;
v_need numeric; v_total numeric:=0; v_id text:=gen_random_uuid()::text; v_num text; v_before numeric; v_customer_id text; v_at_cost boolean; v_price numeric;
 v_method text := coalesce(p_order->>'payment_method','A coordinar');
BEGIN
 IF auth.uid() is null then raise exception 'Iniciá sesión para comprar' using errcode='42501'; end if;
 IF v_method NOT IN ('Efectivo contra entrega','Transferencia Bancaria','Cuenta Corriente','A coordinar') THEN RAISE EXCEPTION 'Medio de pago inválido'; END IF;
 IF p_order IS NULL OR jsonb_typeof(p_order)<>'object' THEN RAISE EXCEPTION 'Pedido inválido'; END IF;
 IF length(trim(coalesce(p_order->>'customer_name',''))) NOT BETWEEN 2 AND 200 OR
 length(trim(coalesce(p_order->>'customer_phone',''))) NOT BETWEEN 6 AND 50 OR
 length(trim(coalesce(p_order->>'delivery_address',''))) NOT BETWEEN 5 AND 500 OR
 p_order->>'delivery_city' NOT IN ('Caviahue','Copahue') THEN RAISE EXCEPTION 'Datos de entrega inválidos'; END IF;
 IF jsonb_typeof(p_order->'items') IS DISTINCT FROM 'array' OR
 jsonb_array_length(p_order->'items') NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'Carrito inválido'; END IF;
 IF p_order->>'request_id' IS NULL THEN RAISE EXCEPTION 'Falta identificador'; END IF;
 v_req:=(p_order->>'request_id')::uuid;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_req::text,0));
 SELECT jsonb_build_object('success',true,'order_id',o.id,'order_number',o.order_number,'replayed',true)
 INTO v_old FROM public.orders o WHERE o.request_id=v_req;
 IF FOUND THEN RETURN v_old; END IF;
 SELECT c.cost_price_list_enabled AND c.active IS TRUE INTO v_at_cost
 FROM public.stayclean_customer_accounts a JOIN public.customers c ON c.id=a.customer_id
 WHERE a.auth_user_id=auth.uid() FOR SHARE OF c;
 IF v_method = 'Cuenta Corriente' THEN
  PERFORM 1 FROM public.customers c JOIN public.stayclean_customer_accounts a ON a.customer_id=c.id
   WHERE a.auth_user_id=auth.uid() AND c.active IS TRUE AND c.credit_account_enabled IS TRUE FOR SHARE OF c;
  IF NOT FOUND THEN RAISE EXCEPTION 'Tu cuenta no tiene habilitada Cuenta Corriente' USING errcode='42501'; END IF;
 END IF;
 PERFORM 1 FROM public.products p WHERE p.id IN (SELECT line->>'product_id' FROM jsonb_array_elements(p_order->'items') line) ORDER BY p.id FOR UPDATE;
 FOR v_line IN SELECT x.product_id,x.presentation_id,nullif(btrim(x.aroma),'') aroma,x.component_aromas,sum(x.quantity) qty
 FROM jsonb_to_recordset(p_order->'items') AS x(product_id text,quantity numeric,aroma text,presentation_id uuid,component_aromas jsonb)
 GROUP BY x.product_id,x.presentation_id,nullif(btrim(x.aroma),''),x.component_aromas ORDER BY x.product_id,x.presentation_id,nullif(btrim(x.aroma),'') LOOP
  IF v_line.product_id IS NULL OR v_line.qty IS NULL OR v_line.qty<=0 OR v_line.qty>10000
  OR v_line.qty<>trunc(v_line.qty) THEN RAISE EXCEPTION 'Cantidad inválida'; END IF;
  SELECT id,sku,name,sale_unit,current_stock,sale_to_base_factor,sale_price,active,publish_online
  INTO v_p FROM public.products WHERE id=v_line.product_id;
  IF NOT FOUND OR v_p.active IS DISTINCT FROM true OR v_p.publish_online IS DISTINCT FROM true
  OR (v_line.presentation_id is null AND v_p.sale_price<=0) OR v_p.sale_to_base_factor<=0 THEN RAISE EXCEPTION 'Producto no disponible'; END IF;
  IF v_line.aroma IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.stayclean_public_catalog_aromas() a WHERE a.product_id=v_p.id AND lower(a.aroma)=lower(v_line.aroma)) THEN RAISE EXCEPTION 'Aroma no disponible para %',v_p.name; END IF;
  v_form:=null;
  if v_line.presentation_id is not null then
   if exists(select 1 from public.stayclean_combo_components where combo_sku=v_p.sku) then raise exception 'Las presentaciones no se pueden combinar con recetas de promo'; end if;
   v_form:=public.stayclean_resolve_presentation(v_line.presentation_id,v_p.id,true);
  end if;
  v_factor:=coalesce(v_form.factor,v_p.sale_to_base_factor);
  v_price:=CASE WHEN v_at_cost THEN round(public.stayclean_cost_unit_price(v_p.id)*v_factor/v_p.sale_to_base_factor,2) ELSE coalesce(v_form.price,v_p.sale_price) END;
  v_need:=v_line.qty*v_factor;
  v_lines:=v_lines||jsonb_build_array(public.stayclean_attach_components(jsonb_build_object('product_id',v_p.id,'product_name',concat_ws(' · ',v_p.name,v_form.name) || CASE WHEN v_line.aroma IS NULL THEN '' ELSE ' · ' || v_line.aroma END,'aroma',v_line.aroma,'component_aromas',v_line.component_aromas,
  'quantity',v_line.qty,'quantity_base',v_need,'factor_to_base',v_factor,'presentation_id',v_form.id,'presentation_code',v_form.code,'sealed',v_form.sealed,
  'unit_name',coalesce(v_form.name,v_p.sale_unit),'unit_price',v_price,'subtotal',v_line.qty*v_price),v_p.sku));
  v_total:=v_total+v_line.qty*v_price;
 END LOOP;
 IF jsonb_array_length(v_lines)=0 THEN RAISE EXCEPTION 'Carrito vacío'; END IF;
 select customer_id into v_customer_id from public.stayclean_customer_accounts where auth_user_id=auth.uid();
 if v_customer_id is null then raise exception 'Completá tu perfil de cliente antes de comprar';end if;
 if not exists (select 1 from public.customers where id=v_customer_id and name=trim(p_order->>'customer_name') and phone=trim(p_order->>'customer_phone') and address=trim(p_order->>'delivery_address') and city=p_order->>'delivery_city') then raise exception 'Los datos de entrega deben coincidir con tu perfil';end if;
 IF (v_at_cost OR p_order ? 'expected_cost_total') AND (p_order->>'expected_cost_total')::numeric IS DISTINCT FROM v_total THEN
   RAISE EXCEPTION 'El importe o la lista de precios cambió. Volvé a abrir la confirmación';
 END IF;
 perform public.stayclean_validate_cart_stock(v_lines);
 perform public.stayclean_move_sealed(v_lines,-1);
 v_num:='PED-'||lpad(nextval('public.stayclean_order_seq')::text,6,'0');
 INSERT INTO public.orders(id,order_number,request_id,customer_id,customer_name,customer_phone,
 customer_email,delivery_address,delivery_city,payment_method,items,subtotal,total,status,
 source,stock_deducted,stock_restored)
 VALUES(v_id,v_num,v_req,v_customer_id,trim(p_order->>'customer_name'),trim(p_order->>'customer_phone'),
 nullif(trim(coalesce(p_order->>'customer_email','')),''),trim(p_order->>'delivery_address'),
 p_order->>'delivery_city',v_method,v_lines,v_total,v_total,'NUEVO','TIENDA_ONLINE',true,false);
 FOR v_line IN SELECT to_jsonb(line) as value FROM public.stayclean_inventory_lines(v_lines) line LOOP
  v_need:=(v_line.value->>'quantity_base')::numeric;
  SELECT current_stock INTO v_before FROM public.products WHERE id=v_line.value->>'product_id' FOR UPDATE;
  UPDATE public.products SET current_stock=current_stock-v_need,updated_at=now(),last_sale_date=current_date
  WHERE id=v_line.value->>'product_id';
  INSERT INTO public.inventory_movements(id,product_id,product_name,movement_type,quantity_base,
  unit_used,quantity_input,previous_stock,new_stock,reference_type,reference_id)
  VALUES(gen_random_uuid()::text,v_line.value->>'product_id',v_line.value->>'product_name',
  'PEDIDO_WEB',-v_need,v_line.value->>'unit_name',(v_line.value->>'quantity')::numeric,
  v_before,v_before-v_need,'PEDIDO_WEB',v_id);
 END LOOP;
 RETURN jsonb_build_object('success',true,'order_id',v_id,'order_number',v_num,'status','NUEVO','stock_deducted',true,'total',v_total);
END;
$function$
;
CREATE OR REPLACE FUNCTION public.stayclean_staff_assisted_order(p_order jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_form public.stayclean_presentations; v_factor numeric;  v_req uuid; v_old jsonb; v_lines jsonb:='[]'::jsonb; v_line record; v_p record;
v_need numeric; v_total numeric:=0; v_id text:=gen_random_uuid()::text; v_num text; v_before numeric; v_customer_id text; v_at_cost boolean; v_price numeric;
 v_method text := coalesce(p_order->>'payment_method','A coordinar');
BEGIN
 IF public.stayclean_is_staff() IS DISTINCT FROM true THEN RAISE EXCEPTION 'Solo personal autorizado' USING errcode='42501'; END IF;
 IF v_method NOT IN ('Efectivo contra entrega','Transferencia Bancaria','Cuenta Corriente','A coordinar') THEN RAISE EXCEPTION 'Medio de pago inválido'; END IF;
 IF p_order IS NULL OR jsonb_typeof(p_order)<>'object' THEN RAISE EXCEPTION 'Pedido inválido'; END IF;
 IF length(trim(coalesce(p_order->>'customer_name',''))) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Ingresá el nombre del cliente'; END IF;
 IF jsonb_typeof(p_order->'items') IS DISTINCT FROM 'array' OR
 jsonb_array_length(p_order->'items') NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'Carrito inválido'; END IF;
 IF p_order->>'request_id' IS NULL THEN RAISE EXCEPTION 'Falta identificador'; END IF;
 v_req:=(p_order->>'request_id')::uuid;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_req::text,0));
 SELECT jsonb_build_object('success',true,'order_id',o.id,'order_number',o.order_number,'replayed',true)
 INTO v_old FROM public.orders o WHERE o.request_id=v_req;
 IF FOUND THEN RETURN v_old; END IF;
 SELECT c.cost_price_list_enabled AND c.active IS TRUE INTO v_at_cost
 FROM public.customers c WHERE c.id=p_order->>'customer_id' FOR SHARE OF c;
 IF v_method = 'Cuenta Corriente' THEN
  PERFORM 1 FROM public.customers c WHERE c.id=p_order->>'customer_id' AND c.active IS TRUE AND c.credit_account_enabled IS TRUE FOR SHARE OF c;
  IF NOT FOUND THEN RAISE EXCEPTION 'Tu cuenta no tiene habilitada Cuenta Corriente' USING errcode='42501'; END IF;
 END IF;
 PERFORM 1 FROM public.products p WHERE p.id IN (SELECT line->>'product_id' FROM jsonb_array_elements(p_order->'items') line) ORDER BY p.id FOR UPDATE;
 FOR v_line IN SELECT x.product_id,x.presentation_id,nullif(btrim(x.aroma),'') aroma,x.component_aromas,sum(x.quantity) qty
 FROM jsonb_to_recordset(p_order->'items') AS x(product_id text,quantity numeric,aroma text,presentation_id uuid,component_aromas jsonb)
 GROUP BY x.product_id,x.presentation_id,nullif(btrim(x.aroma),''),x.component_aromas ORDER BY x.product_id,x.presentation_id,nullif(btrim(x.aroma),'') LOOP
  IF v_line.product_id IS NULL OR v_line.qty IS NULL OR v_line.qty<=0 OR v_line.qty>10000
  OR v_line.qty<>trunc(v_line.qty) THEN RAISE EXCEPTION 'Cantidad inválida'; END IF;
  SELECT id,sku,name,sale_unit,current_stock,sale_to_base_factor,sale_price,active,publish_online
  INTO v_p FROM public.products WHERE id=v_line.product_id;
  IF NOT FOUND OR v_p.active IS DISTINCT FROM true OR v_p.publish_online IS DISTINCT FROM true
  OR (v_line.presentation_id is null AND v_p.sale_price<=0) OR v_p.sale_to_base_factor<=0 THEN RAISE EXCEPTION 'Producto no disponible'; END IF;
  IF v_line.aroma IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.stayclean_public_catalog_aromas() a WHERE a.product_id=v_p.id AND lower(a.aroma)=lower(v_line.aroma)) THEN RAISE EXCEPTION 'Aroma no disponible para %',v_p.name; END IF;
  v_form:=null;
  if v_line.presentation_id is not null then
   if exists(select 1 from public.stayclean_combo_components where combo_sku=v_p.sku) then raise exception 'Las presentaciones no se pueden combinar con recetas de promo'; end if;
   v_form:=public.stayclean_resolve_presentation(v_line.presentation_id,v_p.id,false);
  end if;
  v_factor:=coalesce(v_form.factor,v_p.sale_to_base_factor);
  v_price:=CASE WHEN v_at_cost THEN round(public.stayclean_cost_unit_price(v_p.id)*v_factor/v_p.sale_to_base_factor,2) ELSE coalesce(v_form.price,v_p.sale_price) END;
  v_need:=v_line.qty*v_factor;
  v_lines:=v_lines||jsonb_build_array(public.stayclean_attach_components(jsonb_build_object('product_id',v_p.id,'product_name',concat_ws(' · ',v_p.name,v_form.name) || CASE WHEN v_line.aroma IS NULL THEN '' ELSE ' · ' || v_line.aroma END,'aroma',v_line.aroma,'component_aromas',v_line.component_aromas,
  'quantity',v_line.qty,'quantity_base',v_need,'factor_to_base',v_factor,'presentation_id',v_form.id,'presentation_code',v_form.code,'sealed',v_form.sealed,
  'unit_name',coalesce(v_form.name,v_p.sale_unit),'unit_price',v_price,'subtotal',v_line.qty*v_price),v_p.sku));
  v_total:=v_total+v_line.qty*v_price;
 END LOOP;
 IF jsonb_array_length(v_lines)=0 THEN RAISE EXCEPTION 'Carrito vacío'; END IF;
 v_customer_id:=nullif(trim(p_order->>'customer_id'),'');
 if v_customer_id is null then raise exception 'Seleccioná un cliente';end if;
 if not exists (select 1 from public.customers where id=v_customer_id and active=true and trim(name)=trim(p_order->>'customer_name') and nullif(trim(phone),'') IS NOT DISTINCT FROM nullif(trim(p_order->>'customer_phone'),'') and nullif(trim(address),'') IS NOT DISTINCT FROM nullif(trim(p_order->>'delivery_address'),'') and nullif(trim(city),'') IS NOT DISTINCT FROM nullif(trim(p_order->>'delivery_city'),'')) then raise exception 'Los datos de entrega deben coincidir con tu perfil';end if;
 IF (p_order->>'expected_cost_total')::numeric IS DISTINCT FROM v_total THEN
   RAISE EXCEPTION 'El importe o la lista de precios cambió. Volvé a abrir la confirmación';
 END IF;
 perform public.stayclean_validate_cart_stock(v_lines);
 perform public.stayclean_move_sealed(v_lines,-1);
 v_num:='PED-'||lpad(nextval('public.stayclean_order_seq')::text,6,'0');
 INSERT INTO public.orders(id,order_number,request_id,customer_id,customer_name,customer_phone,
 customer_email,delivery_address,delivery_city,payment_method,items,subtotal,total,status,
 source,stock_deducted,stock_restored,assisted_by)
 VALUES(v_id,v_num,v_req,v_customer_id,trim(p_order->>'customer_name'),nullif(trim(p_order->>'customer_phone'),''),
 nullif(trim(coalesce(p_order->>'customer_email','')),''),nullif(trim(p_order->>'delivery_address'),''),
 nullif(trim(p_order->>'delivery_city'),''),v_method,v_lines,v_total,v_total,'NUEVO','VENTA_ASISTIDA',true,false,auth.uid());
 FOR v_line IN SELECT to_jsonb(line) as value FROM public.stayclean_inventory_lines(v_lines) line LOOP
  v_need:=(v_line.value->>'quantity_base')::numeric;
  SELECT current_stock INTO v_before FROM public.products WHERE id=v_line.value->>'product_id' FOR UPDATE;
  UPDATE public.products SET current_stock=current_stock-v_need,updated_at=now(),last_sale_date=current_date
  WHERE id=v_line.value->>'product_id';
  INSERT INTO public.inventory_movements(id,product_id,product_name,movement_type,quantity_base,
  unit_used,quantity_input,previous_stock,new_stock,reference_type,reference_id)
  VALUES(gen_random_uuid()::text,v_line.value->>'product_id',v_line.value->>'product_name',
  'PEDIDO_WEB',-v_need,v_line.value->>'unit_name',(v_line.value->>'quantity')::numeric,
  v_before,v_before-v_need,'PEDIDO_WEB',v_id);
 END LOOP;
 RETURN jsonb_build_object('success',true,'order_id',v_id,'order_number',v_num,'status','NUEVO','stock_deducted',true,'total',v_total);
END;
$function$
;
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
    select x.product_id,x.presentation_id,x.component_aromas,sum(x.quantity) quantity
    from jsonb_to_recordset(p_sale->'items') as x(product_id text,quantity numeric,presentation_id uuid,component_aromas jsonb)
    group by x.product_id,x.presentation_id,x.component_aromas order by x.product_id,x.presentation_id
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
    v_lines:=v_lines||jsonb_build_array(public.stayclean_attach_components(jsonb_build_object('product_id',v_p.id,'component_aromas',v_item.component_aromas,'product_name',concat_ws(' · ',v_p.name,v_form.name),'unit_name',v_unit,'presentation_id',v_form.id,'presentation_code',v_form.code,'sealed',v_form.sealed,'factor_to_base',v_factor,'quantity',v_item.quantity,'quantity_base',v_qty,'unit_price',v_price,'subtotal',v_item.quantity*v_price),v_p.sku));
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
  if v_payment not in ('Efectivo','Transferencia','Tarjeta','Débito','Crédito','Mercado Pago','Pendiente de pago') then raise exception 'Medio de pago no habilitado para esta fase'; end if;
  v_customer:=nullif(trim(p_sale->>'customer_id'),'');
  v_name:=coalesce(nullif(trim(p_sale->>'customer_name'),''),'Consumidor Final');
  if v_payment='Pendiente de pago' then
    select id,name into v_customer,v_name from public.customers where id=v_customer and active;
    if not found then raise exception 'Seleccioná un cliente registrado para la venta pendiente'; end if;
  end if;
  v_date:=(now() at time zone 'America/Argentina/Buenos_Aires')::date;
  if v_payment='Efectivo' then
    perform pg_catalog.pg_advisory_xact_lock(629411784);
    if exists(select 1 from public.cash_registers where status='CERRADA' and (open_date at time zone 'America/Argentina/Buenos_Aires')::date=v_date) then raise exception 'La caja de hoy ya está cerrada'; end if;
  end if;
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
    v_items:=v_items||jsonb_build_array(public.stayclean_attach_components(jsonb_build_object('product_id',v_product.id,'component_aromas',v_item->'component_aromas','product_name',v_product.name,'unit_name',v_product.base_unit,'quantity',v_qty,'quantity_base',v_qty,'unit_price',v_product.sale_price,'subtotal',v_qty*v_product.sale_price),v_product.sku));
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
  insert into public.sales(id,sale_number,date,customer_id,customer_name,items,subtotal,discount_amount,total,payment_method,payment_status,status,user_id,user_name,notes,paid_on,payment_revision)
  values('pos-'||v_id,v_sale_number,v_date,v_customer,v_name,v_items,v_sub,0,v_total,nullif(v_payment,'Pendiente de pago'),case when v_payment='Pendiente de pago' then 'PENDIENTE' else 'PAGADO' end,'COMPLETADA',null,auth.uid()::text,left(coalesce(p_sale->>'notes',''),500),case when v_payment<>'Pendiente de pago' then v_date end,1);
  insert into public.audit_log(id,user_id,user_name,user_role,action,module,reference_id,details)
  values(gen_random_uuid()::text,auth.uid()::text,auth.uid()::text,'STAFF','CREAR_VENTA','VENTAS','pos-'||v_id,'Venta POS por '||v_total::text);
  return jsonb_build_object('success',true,'sale_id','pos-'||v_id,'sale_number',v_sale_number,'total',v_total,'replayed',false);
end;
$function$
;
CREATE OR REPLACE FUNCTION public.stayclean_create_mp_payment_intent(p_request_id uuid, p_items jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_customer_id text;
  v_customer public.customers%rowtype;
  v_item record;
  v_product public.products%rowtype;
  v_lines jsonb := '[]'::jsonb;
  v_total numeric(14,2) := 0;
  v_qty numeric;
  v_intent public.stayclean_mp_payment_intents%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Iniciá sesión para comprar' using errcode='42501';
  end if;
  if p_request_id is null or jsonb_typeof(p_items) is distinct from 'array'
     or jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'Carrito o identificador inválido';
  end if;

  select customer_id into v_customer_id
  from public.stayclean_customer_accounts
  where auth_user_id = auth.uid();

  if v_customer_id is null then
    raise exception 'Completá tu perfil de cliente antes de comprar';
  end if;

  select * into v_customer from public.customers
  where id = v_customer_id and active is true;
  if not found or coalesce(trim(v_customer.email),'') = '' then
    raise exception 'El perfil debe tener un correo válido para pagar online';
  end if;

  select * into v_intent
  from public.stayclean_mp_payment_intents
  where request_id = p_request_id and auth_user_id = auth.uid()
  for update;
  if found then
    if v_intent.status <> 'pending' or v_intent.expires_at <= now() then
      raise exception 'Este intento de compra ya no está disponible. Volvé a intentar.';
    end if;
    return jsonb_build_object(
      'intent_id',v_intent.id,'total_amount',v_intent.total_amount,
      'items',v_intent.items_snapshot,'customer',v_intent.customer_snapshot,
      'mp_order_id',v_intent.mp_order_id,'expires_at',v_intent.expires_at
    );
  end if;

  for v_item in
    select x.product_id,x.component_aromas, sum(x.quantity)::numeric as quantity
    from jsonb_to_recordset(p_items) as x(product_id text, quantity numeric,component_aromas jsonb)
    group by x.product_id,x.component_aromas order by x.product_id
  loop
    if v_item.product_id is null or v_item.quantity is null
       or v_item.quantity <= 0 or v_item.quantity > 10000
       or v_item.quantity <> trunc(v_item.quantity) then
      raise exception 'Cantidad inválida';
    end if;

    select * into v_product
    from public.products
    where id = v_item.product_id;

    if not found or v_product.active is distinct from true
       or v_product.publish_online is distinct from true
       or coalesce(v_product.sale_price,0) <= 0
       or coalesce(v_product.sale_to_base_factor,0) <= 0 then
      raise exception 'Producto no disponible';
    end if;

    v_qty := v_item.quantity * v_product.sale_to_base_factor;
    v_lines := v_lines || jsonb_build_array(public.stayclean_attach_components(jsonb_build_object(
      'product_id',v_product.id,'component_aromas',v_item.component_aromas,
      'product_name',v_product.name,
      'quantity',v_item.quantity,
      'quantity_base',v_qty,
      'factor_to_base',v_product.sale_to_base_factor,
      'unit_name',v_product.sale_unit,
      'unit_price',v_product.sale_price,
      'subtotal',round(v_item.quantity * v_product.sale_price,2)
    ),v_product.sku));
    v_total := v_total + v_item.quantity * v_product.sale_price;
  end loop;

  perform public.stayclean_validate_cart_stock(v_lines);
  insert into public.stayclean_mp_payment_intents(
    request_id,auth_user_id,customer_id,customer_snapshot,items_snapshot,total_amount
  ) values (
    p_request_id,auth.uid(),v_customer_id,
    jsonb_build_object(
      'name',v_customer.name,'phone',v_customer.phone,'email',v_customer.email,
      'address',v_customer.address,'city',v_customer.city
    ),
    v_lines,round(v_total,2)
  ) returning * into v_intent;

  return jsonb_build_object(
    'intent_id',v_intent.id,'total_amount',v_intent.total_amount,
    'items',v_intent.items_snapshot,'customer',v_intent.customer_snapshot,
    'mp_order_id',null,'expires_at',v_intent.expires_at
  );
end;
$function$
;

