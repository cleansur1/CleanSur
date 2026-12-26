CREATE OR REPLACE FUNCTION public.stayclean_staff_assisted_create_customer(p_name text, p_phone text, p_address text, p_city text, p_email text, p_dni text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_id text:=gen_random_uuid()::text;
BEGIN
 IF public.stayclean_is_staff() IS DISTINCT FROM true THEN RAISE EXCEPTION 'Acceso no autorizado' USING errcode='42501'; END IF;
 IF length(trim(coalesce(p_name,''))) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Ingresá el nombre del cliente'; END IF;
 IF length(trim(coalesce(p_phone,'')))>50 OR length(trim(coalesce(p_address,'')))>500 THEN RAISE EXCEPTION 'Dato de contacto demasiado largo'; END IF;
 IF nullif(trim(p_city),'') IS NOT NULL AND trim(p_city) NOT IN ('Caviahue','Copahue') THEN RAISE EXCEPTION 'Localidad inválida'; END IF;
 IF nullif(trim(p_dni),'') IS NOT NULL AND (length(trim(p_dni)) NOT BETWEEN 7 AND 13 OR trim(p_dni) !~ '^[0-9]+$') THEN RAISE EXCEPTION 'Ingresá un DNI o CUIT válido o dejalo vacío'; END IF;
 IF length(coalesce(p_email,''))>200 THEN RAISE EXCEPTION 'Correo demasiado largo'; END IF;
 INSERT INTO public.customers(id,name,cuit_dni,phone,address,city,email,active,cost_price_list_enabled,credit_account_enabled)
 VALUES(v_id,trim(p_name),nullif(trim(p_dni),''),nullif(trim(p_phone),''),nullif(trim(p_address),''),nullif(trim(p_city),''),nullif(trim(p_email),''),true,false,false);
 RETURN v_id;
END $function$;

CREATE OR REPLACE FUNCTION public.stayclean_staff_assisted_create_customer(p_name text, p_phone text, p_address text, p_city text, p_email text DEFAULT NULL::text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 RETURN public.stayclean_staff_assisted_create_customer(p_name,p_phone,p_address,p_city,p_email,NULL::text);
END;
$function$;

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
 FOR v_line IN SELECT x.product_id,x.presentation_id,nullif(btrim(x.aroma),'') aroma,sum(x.quantity) qty
 FROM jsonb_to_recordset(p_order->'items') AS x(product_id text,quantity numeric,aroma text,presentation_id uuid)
 GROUP BY x.product_id,x.presentation_id,nullif(btrim(x.aroma),'') ORDER BY x.product_id,x.presentation_id,nullif(btrim(x.aroma),'') LOOP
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
  v_lines:=v_lines||jsonb_build_array(public.stayclean_attach_components(jsonb_build_object('product_id',v_p.id,'product_name',concat_ws(' · ',v_p.name,v_form.name) || CASE WHEN v_line.aroma IS NULL THEN '' ELSE ' · ' || v_line.aroma END,'aroma',v_line.aroma,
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
$function$;
