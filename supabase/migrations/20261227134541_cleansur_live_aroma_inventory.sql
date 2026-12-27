-- Physical availability for the two SYS disinfectants; variants share the product stock.
CREATE OR REPLACE FUNCTION public.stayclean_aroma_key(p_name text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
 SELECT nullif(regexp_replace(translate(lower(btrim(coalesce(p_name,''))),'áéíóúü','aeiouu'),'[^a-z0-9]','','g'),'')
$$;
CREATE OR REPLACE FUNCTION public.stayclean_aroma_lines(p_items jsonb) RETURNS TABLE(product_id text, aroma_key text, qty numeric)
LANGUAGE sql STABLE SET search_path TO '' AS $$
 SELECT p.id,public.stayclean_aroma_key(c->>'aroma'),sum((c->>'quantity_base')::numeric)
 FROM jsonb_array_elements(coalesce(p_items,'[]')) i
 CROSS JOIN LATERAL jsonb_array_elements(coalesce(i->'components',jsonb_build_array(i))) c
 JOIN public.products p ON p.id=c->>'product_id' AND p.sku IN ('2000086','2000107')
 GROUP BY 1,2
$$;
CREATE OR REPLACE FUNCTION public.stayclean_aroma_reserved(p_id text,p_key text,p_ignore uuid DEFAULT NULL)
RETURNS numeric LANGUAGE sql STABLE SET search_path TO '' AS $$
 SELECT coalesce(sum(x.qty),0) FROM public.stayclean_mp_payment_intents i
 CROSS JOIN LATERAL public.stayclean_aroma_lines(i.items_snapshot) x
 WHERE i.status='pending' AND i.expires_at>now() AND i.id IS DISTINCT FROM p_ignore AND x.product_id=p_id AND x.aroma_key=p_key
$$;
CREATE OR REPLACE FUNCTION public.stayclean_public_aroma_stock() RETURNS TABLE(product_id text,aroma text,available_stock numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
 SELECT p.id,v.variant_name,case when coalesce((select sum(a.current_stock) from public.product_variants a where a.product_id=p.id and a.active),0)>p.current_stock then 0
 ELSE greatest(0,least(v.current_stock-public.stayclean_aroma_reserved(p.id,public.stayclean_aroma_key(v.variant_name)),p.current_stock-public.stayclean_reserved_stock(p.id))) end
 FROM public.products p JOIN public.product_variants v ON v.product_id=p.id AND v.active
 WHERE p.active AND p.publish_online AND p.sku IN ('2000086','2000107')
 ORDER BY 1,2
$$;
REVOKE ALL ON FUNCTION public.stayclean_public_aroma_stock() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.stayclean_public_aroma_stock() TO anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION public.stayclean_public_catalog_aromas() RETURNS TABLE(product_id text,aroma text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
 SELECT a.product_id,a.aroma FROM public.stayclean_public_aroma_stock() a ORDER BY 1,2
$$;
CREATE OR REPLACE FUNCTION public.stayclean_validate_aromas(p_items jsonb,p_ignore uuid DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SET search_path TO '' AS $$
DECLARE x record; n numeric; label text; total numeric; general numeric;
BEGIN
 FOR x IN SELECT * FROM public.stayclean_aroma_lines(p_items) ORDER BY product_id,aroma_key LOOP
  SELECT p.current_stock,p.name INTO STRICT general,label FROM public.products p WHERE p.id=x.product_id FOR UPDATE;
  SELECT coalesce(sum(v.current_stock),0) INTO total FROM public.product_variants v WHERE v.product_id=x.product_id AND v.active;
  IF total>general THEN RAISE EXCEPTION 'Recontá los aromas de % antes de vender',label; END IF;
  IF x.aroma_key IS NULL OR x.qty IS NULL OR x.qty<=0 OR x.qty<>trunc(x.qty) THEN RAISE EXCEPTION 'Seleccioná un aroma válido para %',label; END IF;
  SELECT v.current_stock INTO n FROM public.product_variants v WHERE v.product_id=x.product_id AND v.active AND public.stayclean_aroma_key(v.variant_name)=x.aroma_key FOR UPDATE;
  IF NOT FOUND OR n-public.stayclean_aroma_reserved(x.product_id,x.aroma_key,p_ignore)<x.qty THEN RAISE EXCEPTION 'Stock insuficiente del aroma seleccionado para %',label; END IF;
 END LOOP;
END $$;
CREATE OR REPLACE FUNCTION public.stayclean_move_aroma_delta(p_old jsonb,p_new jsonb,p_ignore uuid DEFAULT NULL,p_require boolean DEFAULT true) RETURNS void
LANGUAGE plpgsql SET search_path TO '' AS $$
DECLARE x record; v_id text; v_stock numeric;
BEGIN
 IF p_require AND EXISTS(SELECT 1 FROM public.stayclean_aroma_lines(p_new) WHERE aroma_key IS NULL OR qty IS NULL OR qty<=0 OR qty<>trunc(qty)) THEN RAISE EXCEPTION 'Seleccioná un aroma para cada desinfectante'; END IF;
 FOR x IN SELECT a.product_id,a.aroma_key,sum(a.delta) delta FROM (
  SELECT product_id,aroma_key,qty delta FROM public.stayclean_aroma_lines(p_old)
  UNION ALL SELECT product_id,aroma_key,-qty FROM public.stayclean_aroma_lines(p_new)
 ) a WHERE a.aroma_key IS NOT NULL GROUP BY 1,2 HAVING sum(a.delta)<>0 ORDER BY 1,2 LOOP
  PERFORM 1 FROM public.products WHERE id=x.product_id FOR UPDATE;
  SELECT id,current_stock INTO v_id,v_stock FROM public.product_variants WHERE product_id=x.product_id AND active AND public.stayclean_aroma_key(variant_name)=x.aroma_key FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Aroma no registrado: %',x.aroma_key; END IF;
  IF x.delta<0 AND v_stock+x.delta<public.stayclean_aroma_reserved(x.product_id,x.aroma_key,p_ignore) THEN RAISE EXCEPTION 'No hay stock suficiente de %',x.aroma_key; END IF;
  UPDATE public.product_variants SET current_stock=current_stock+x.delta,updated_at=now() WHERE id=v_id;
 END LOOP;
END $$;
CREATE OR REPLACE FUNCTION public.stayclean_sync_sale_aromas() RETURNS trigger
LANGUAGE plpgsql SET search_path TO '' AS $$
DECLARE prev jsonb:='[]'; nxt jsonb:='[]'; old_unknown boolean; old_total numeric; new_total numeric;
BEGIN
 -- Converted orders are handled by the original order, never by its accounting sale.
 IF NEW.id LIKE 'order-%' OR EXISTS(SELECT 1 FROM public.orders WHERE converted_to_sale_number=NEW.sale_number) THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' AND OLD.status='COMPLETADA' THEN prev:=OLD.items; END IF;
 IF NEW.status='COMPLETADA' THEN nxt:=NEW.items; END IF;
 IF prev IS NOT DISTINCT FROM nxt THEN RETURN NEW; END IF;
 -- Adding historic metadata to an unidentified delivery does not move physical stock.
 IF TG_OP='UPDATE' AND OLD.created_at<'2026-12-27 13:40:51.224432+00'::timestamptz AND OLD.status=NEW.status THEN
   SELECT coalesce(sum(qty),0),coalesce(bool_or(aroma_key IS NULL),false) INTO old_total,old_unknown FROM public.stayclean_aroma_lines(prev);
   SELECT coalesce(sum(qty),0) INTO new_total FROM public.stayclean_aroma_lines(nxt);
   IF old_unknown AND old_total=new_total THEN RETURN NEW; END IF;
 END IF;
 PERFORM public.stayclean_move_aroma_delta(prev,nxt,NULL,TG_OP='INSERT' OR NEW.created_at>='2026-12-27 13:40:51.224432+00'::timestamptz);
 RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.stayclean_sync_order_aromas() RETURNS trigger
LANGUAGE plpgsql SET search_path TO '' AS $$
DECLARE prev jsonb:='[]'; nxt jsonb:='[]'; ignored uuid; old_total numeric; new_total numeric; old_unknown boolean;
BEGIN
 IF TG_OP='UPDATE' AND OLD.stock_deducted AND NOT OLD.stock_restored THEN prev:=OLD.items; END IF;
 IF NEW.stock_deducted AND NOT NEW.stock_restored THEN nxt:=NEW.items; END IF;
 IF prev IS NOT DISTINCT FROM nxt THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' AND OLD.created_at<'2026-12-27 13:40:51.224432+00'::timestamptz AND OLD.stock_deducted=NEW.stock_deducted AND OLD.stock_restored=NEW.stock_restored THEN
   SELECT coalesce(sum(qty),0),coalesce(bool_or(aroma_key IS NULL),false) INTO old_total,old_unknown FROM public.stayclean_aroma_lines(prev);
   SELECT coalesce(sum(qty),0) INTO new_total FROM public.stayclean_aroma_lines(nxt);
   IF old_unknown AND old_total=new_total THEN RETURN NEW; END IF;
 END IF;
 SELECT id INTO ignored FROM public.stayclean_mp_payment_intents WHERE request_id=NEW.request_id AND status='pending' LIMIT 1;
 PERFORM public.stayclean_move_aroma_delta(prev,nxt,ignored,TG_OP='INSERT' OR NEW.created_at>='2026-12-27 13:40:51.224432+00'::timestamptz);
 RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.stayclean_purchase_aroma_lines(p_items jsonb) RETURNS TABLE(product_id text, aroma_key text, label text, qty numeric)
LANGUAGE sql STABLE SET search_path TO '' AS $$
 SELECT p.id,public.stayclean_aroma_key(a->>'name'),min(btrim(a->>'name')),sum((a->>'quantity')::numeric)
 FROM jsonb_array_elements(coalesce(p_items,'[]')) i
 CROSS JOIN LATERAL jsonb_array_elements(case when jsonb_typeof(i->'aromas')='array' then i->'aromas' else '[]'::jsonb end) a
 JOIN public.products p ON p.id=i->>'product_id' AND p.sku IN ('2000086','2000107')
 GROUP BY 1,2
$$;
CREATE OR REPLACE FUNCTION public.stayclean_sync_purchase_aromas() RETURNS trigger
LANGUAGE plpgsql SET search_path TO '' AS $$
DECLARE prev jsonb:='[]'; nxt jsonb:='[]'; x record; vid text; n numeric; general numeric; total numeric;
BEGIN
 -- A physical count already includes every receipt recorded before it.
 IF NEW.created_at<'2026-12-27 13:40:51.224432+00'::timestamptz THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' AND OLD.status IN ('RECIBIDA','CONFIRMADA') THEN prev:=OLD.items; END IF;
 IF NEW.status IN ('RECIBIDA','CONFIRMADA') THEN nxt:=NEW.items; END IF;
 IF prev IS NOT DISTINCT FROM nxt THEN RETURN NEW; END IF;
 FOR x IN SELECT product_id,aroma_key,min(label) label,sum(delta) delta FROM (
 SELECT product_id,aroma_key,label,-qty delta FROM public.stayclean_purchase_aroma_lines(prev)
 UNION ALL SELECT product_id,aroma_key,label,qty FROM public.stayclean_purchase_aroma_lines(nxt)) t GROUP BY 1,2 HAVING sum(delta)<>0 ORDER BY 1,2 LOOP
  SELECT current_stock INTO general FROM public.products WHERE id=x.product_id FOR UPDATE;
  IF x.aroma_key IS NULL OR x.delta<>trunc(x.delta) THEN RAISE EXCEPTION 'Reparto de aromas inválido'; END IF;
  SELECT id,current_stock INTO vid,n FROM public.product_variants WHERE product_id=x.product_id AND public.stayclean_aroma_key(variant_name)=x.aroma_key FOR UPDATE;
  IF NOT FOUND THEN
   IF x.delta<0 THEN RAISE EXCEPTION 'No se puede retirar un aroma no registrado'; END IF;
   INSERT INTO public.product_variants(id,product_id,variant_name,current_stock,active) VALUES(gen_random_uuid()::text,x.product_id,x.label,x.delta,true);
  ELSE
   IF n+x.delta<public.stayclean_aroma_reserved(x.product_id,x.aroma_key) THEN RAISE EXCEPTION 'No alcanza el stock del aroma para rectificar la compra'; END IF;
   UPDATE public.product_variants SET current_stock=current_stock+x.delta,active=true,updated_at=now() WHERE id=vid;
  END IF;
 END LOOP;
 FOR x IN SELECT DISTINCT product_id FROM (SELECT product_id FROM public.stayclean_purchase_aroma_lines(prev) UNION SELECT product_id FROM public.stayclean_purchase_aroma_lines(nxt)) s LOOP
  SELECT p.current_stock,coalesce((SELECT sum(v.current_stock) FROM public.product_variants v WHERE v.product_id=p.id AND v.active),0) INTO general,total FROM public.products p WHERE p.id=x.product_id;
  IF total>general THEN RAISE EXCEPTION 'El reparto por aroma supera el stock físico; revisá las cantidades'; END IF;
 END LOOP;
 RETURN NEW;
END $$;
CREATE TRIGGER stayclean_sync_sale_aromas AFTER INSERT OR UPDATE OF items,status ON public.sales FOR EACH ROW EXECUTE FUNCTION public.stayclean_sync_sale_aromas();
CREATE TRIGGER stayclean_sync_order_aromas AFTER INSERT OR UPDATE OF items,stock_deducted,stock_restored ON public.orders FOR EACH ROW EXECUTE FUNCTION public.stayclean_sync_order_aromas();
CREATE TRIGGER stayclean_sync_purchase_aromas AFTER INSERT OR UPDATE OF items,status ON public.purchases FOR EACH ROW EXECUTE FUNCTION public.stayclean_sync_purchase_aromas();

CREATE OR REPLACE FUNCTION public.stayclean_validate_cart_stock(p_lines jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare line record; product public.products%rowtype;
begin
 for line in select * from public.stayclean_inventory_lines(p_lines) order by product_id loop
  select * into strict product from public.products where id=line.product_id for update;
  if product.current_stock-public.stayclean_reserved_stock(product.id)<line.quantity_base then
   raise exception 'Stock insuficiente para %',product.name;
  end if;
 end loop;
 perform public.stayclean_validate_aromas(p_lines);
end;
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
    select x.product_id,x.presentation_id,x.component_aromas,x.aroma,sum(x.quantity) quantity
    from jsonb_to_recordset(p_sale->'items') as x(product_id text,quantity numeric,presentation_id uuid,component_aromas jsonb,aroma text)
    group by x.product_id,x.presentation_id,x.component_aromas,x.aroma order by x.product_id,x.presentation_id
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
    v_lines:=v_lines||jsonb_build_array(public.stayclean_attach_components(jsonb_build_object('product_id',v_p.id,'aroma',v_item.aroma,'component_aromas',v_item.component_aromas,'product_name',concat_ws(' · ',v_p.name,v_form.name,nullif(btrim(v_item.aroma),'')),'unit_name',v_unit,'presentation_id',v_form.id,'presentation_code',v_form.code,'sealed',v_form.sealed,'factor_to_base',v_factor,'quantity',v_item.quantity,'quantity_base',v_qty,'unit_price',v_price,'subtotal',v_item.quantity*v_price),v_p.sku));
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
    v_items:=v_items||jsonb_build_array(public.stayclean_attach_components(jsonb_build_object('product_id',v_product.id,'aroma',v_item->>'aroma','component_aromas',v_item->'component_aromas','product_name',v_product.name,'unit_name',v_product.base_unit,'quantity',v_qty,'quantity_base',v_qty,'unit_price',v_product.sale_price,'subtotal',v_qty*v_product.sale_price),v_product.sku));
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
    select x.product_id,x.component_aromas,x.aroma, sum(x.quantity)::numeric as quantity
    from jsonb_to_recordset(p_items) as x(product_id text, quantity numeric,component_aromas jsonb,aroma text)
    group by x.product_id,x.component_aromas,x.aroma order by x.product_id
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
      'product_id',v_product.id,'aroma',v_item.aroma,'component_aromas',v_item.component_aromas,
      'product_name',concat_ws(' · ',v_product.name,nullif(btrim(v_item.aroma),'')),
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
CREATE OR REPLACE FUNCTION public.stayclean_finalize_mp_payment(p_intent_id uuid, p_mp_order_id text, p_mp_status text, p_mp_status_detail text, p_total_paid numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_intent public.stayclean_mp_payment_intents%rowtype;
  v_line jsonb;
  v_product public.products%rowtype;
  v_before numeric;
  v_need numeric;
  v_order_id text := gen_random_uuid()::text;
  v_order_number text;
  v_lines jsonb;
begin
  if coalesce(auth.role(),'') <> 'service_role' then
    raise exception 'No autorizado' using errcode='42501';
  end if;

  select * into v_intent
  from public.stayclean_mp_payment_intents
  where id = p_intent_id
  for update;

  if not found then raise exception 'Intento de pago inexistente'; end if;
  if v_intent.status = 'approved' and v_intent.order_id is not null then
    return jsonb_build_object('success',true,'order_id',v_intent.order_id,'replayed',true);
  end if;
  if v_intent.mp_order_id is distinct from p_mp_order_id then
    raise exception 'La orden de Mercado Pago no coincide';
  end if;
  if p_mp_status <> 'processed' or p_mp_status_detail <> 'accredited'
     or round(coalesce(p_total_paid,0),2) <> round(v_intent.total_amount,2) then
    raise exception 'El pago no está acreditado por el importe esperado';
  end if;

  for v_line in select to_jsonb(line) from public.stayclean_inventory_lines(v_intent.items_snapshot) line
  loop
    select * into v_product from public.products
    where id = v_line->>'product_id' for update;
    v_need := (v_line->>'quantity_base')::numeric;
    if not found or v_product.current_stock < v_need then
      update public.stayclean_mp_payment_intents
      set status='fulfillment_review',mp_status=p_mp_status,
          mp_status_detail=p_mp_status_detail,mp_total_paid=p_total_paid,updated_at=now()
      where id=p_intent_id;
      return jsonb_build_object('success',false,'requires_manual_review',true,'message','Pago acreditado pero stock insuficiente');
    end if;
  end loop;

  begin
    perform public.stayclean_validate_aromas(v_intent.items_snapshot,p_intent_id);
  exception when raise_exception then
    update public.stayclean_mp_payment_intents set status='fulfillment_review',mp_status=p_mp_status,mp_status_detail=p_mp_status_detail,mp_total_paid=p_total_paid,updated_at=now() where id=p_intent_id;
    return jsonb_build_object('success',false,'requires_manual_review',true,'message','Pago acreditado pero stock por aroma insuficiente');
  end;
  v_order_number := 'PED-' || lpad(nextval('public.stayclean_order_seq')::text,6,'0');
  v_lines := v_intent.items_snapshot;

  insert into public.orders(
    id,order_number,request_id,customer_id,customer_name,customer_phone,customer_email,
    delivery_address,delivery_city,payment_method,items,subtotal,total,status,source,
    stock_deducted,stock_restored,payment_status,mercadopago_order_id,mercadopago_status_detail
  ) values (
    v_order_id,v_order_number,v_intent.request_id,v_intent.customer_id,
    v_intent.customer_snapshot->>'name',v_intent.customer_snapshot->>'phone',
    v_intent.customer_snapshot->>'email',v_intent.customer_snapshot->>'address',
    v_intent.customer_snapshot->>'city','Mercado Pago',v_lines,
    v_intent.total_amount,v_intent.total_amount,'NUEVO','TIENDA_ONLINE',
    true,false,'approved',p_mp_order_id,p_mp_status_detail
  );

  for v_line in select to_jsonb(line) from public.stayclean_inventory_lines(v_lines) line
  loop
    v_need := (v_line->>'quantity_base')::numeric;
    select current_stock into v_before from public.products
    where id=v_line->>'product_id' for update;
    update public.products
    set current_stock=current_stock-v_need,updated_at=now(),last_sale_date=current_date
    where id=v_line->>'product_id';
    insert into public.inventory_movements(
      id,product_id,product_name,movement_type,quantity_base,unit_used,quantity_input,
      previous_stock,new_stock,reference_type,reference_id
    ) values (
      gen_random_uuid()::text,v_line->>'product_id',v_line->>'product_name',
      'PEDIDO_WEB',-v_need,v_line->>'unit_name',(v_line->>'quantity')::numeric,
      v_before,v_before-v_need,'PEDIDO_WEB',v_order_id
    );
  end loop;

  update public.stayclean_mp_payment_intents
  set status='approved',mp_status=p_mp_status,mp_status_detail=p_mp_status_detail,
      mp_total_paid=p_total_paid,order_id=v_order_id,updated_at=now()
  where id=p_intent_id;

  return jsonb_build_object('success',true,'order_id',v_order_id,'order_number',v_order_number,'total',v_intent.total_amount,'stock_deducted',true);
end;
$function$
;
REVOKE ALL ON FUNCTION public.stayclean_aroma_lines(jsonb),public.stayclean_aroma_reserved(text,text,uuid),public.stayclean_validate_aromas(jsonb,uuid),public.stayclean_move_aroma_delta(jsonb,jsonb,uuid,boolean),public.stayclean_sync_sale_aromas(),public.stayclean_sync_order_aromas(),public.stayclean_purchase_aroma_lines(jsonb),public.stayclean_sync_purchase_aromas() FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.stayclean_staff_edit_sale_aroma(p_number text, p_line_index integer DEFAULT NULL::integer, p_component_index integer DEFAULT NULL::integer, p_expected_items jsonb DEFAULT NULL::jsonb, p_new_aroma text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 s public.sales%rowtype; o public.orders%rowtype; item jsonb; line jsonb; ol jsonb;
 path text[]; options jsonb; choice text; old_aroma text; pid text; pname text;
 order_path text[]; matches integer; order_parent text; order_item_index integer; order_component_index integer;
 revised jsonb; order_revised jsonb; parent_name text; label text; suffix text;
begin
 if auth.uid() is null or not public.stayclean_is_staff() then raise exception 'Acceso no autorizado' using errcode='42501'; end if;
 select * into s from public.sales where sale_number=p_number for update;
 if not found or s.status is distinct from 'COMPLETADA' then raise exception 'Venta no disponible para editar'; end if;
 if s.arca_invoice_id is not null or exists(select 1 from public.arca_pending_invoices where sale_id=s.id) then raise exception 'La venta tiene una factura fiscal o una solicitud fiscal pendiente'; end if;
 select coalesce(jsonb_object_agg(product_id,labels),'{}'::jsonb) into options
 from (
  select product_id,jsonb_agg(aroma order by aroma) labels from (
   select product_id,min(aroma) aroma from (
    select v.product_id,btrim(v.variant_name) aroma from public.product_variants v where v.active and nullif(btrim(v.variant_name),'') is not null
    union all
    select i->>'product_id',btrim(a->>'name') from public.purchases p
     cross join lateral jsonb_array_elements(p.items) i
     cross join lateral jsonb_array_elements(case when jsonb_typeof(i->'aromas')='array' then i->'aromas' else '[]'::jsonb end) a
     where p.status in ('RECIBIDA','CONFIRMADA') and nullif(btrim(a->>'name'),'') is not null
       and not exists(select 1 from public.product_variants v where v.product_id=i->>'product_id' and v.active)
   ) src group by product_id,lower(aroma)
  ) dedup group by product_id
 ) grouped;
 if p_new_aroma is null then return jsonb_build_object('items',s.items,'options',options); end if;
 if s.items is distinct from p_expected_items then raise exception 'La venta cambió; volvé a abrirla'; end if;
 if p_line_index is null or p_line_index<0 or coalesce(p_component_index,0)<0 then raise exception 'Renglón inválido'; end if;
 line := s.items->p_line_index;
 path := array[p_line_index::text];
 if p_component_index is not null then path:=path||array['components',p_component_index::text]; end if;
 item:=s.items#>path;
 if item is null or (p_component_index is null and jsonb_typeof(line->'components')='array' and jsonb_array_length(line->'components')>0) then raise exception 'Artículo inválido'; end if;
 pid:=item->>'product_id'; old_aroma:=nullif(btrim(item->>'aroma'),'');
 select p.name into pname from public.products p where p.id=pid;
 select value into choice from jsonb_array_elements_text(coalesce(options->pid,'[]'::jsonb)) where lower(value)=lower(btrim(p_new_aroma)) limit 1;
 if choice is null then raise exception 'Aroma no válido para este producto'; end if;
 if lower(choice)=lower(old_aroma) then return jsonb_build_object('changed',false,'items',s.items); end if;
 -- Preserve price, quantity and payment; update only the aroma and display labels.
 item:=item||jsonb_build_object('aroma',choice);
 if p_component_index is null then
   label:=coalesce(item->>'product_name',pname);
   suffix:=' · '||old_aroma;
   if old_aroma is not null and lower(right(label,length(suffix)))=lower(suffix) then label:=left(label,length(label)-length(suffix)); end if;
   item:=item||jsonb_build_object('product_name',label||' · '||choice);
 end if;
 revised:=jsonb_set(s.items,path,item,false);
 if p_component_index is not null then
   parent_name:=coalesce(line->>'product_name','');
   suffix:=' · '||pname||': '||old_aroma;
   if old_aroma is not null and strpos(lower(parent_name),lower(suffix))>0 then
     label:=substring(parent_name from strpos(lower(parent_name),lower(suffix)) for length(suffix));
     parent_name:=replace(parent_name,label,' · '||pname||': '||choice);
   else
     -- Reconstruct the component summary from the actual component choices, including custom combos.
     select coalesce(p.name,split_part(parent_name,' · ',1)) into parent_name from public.products p where p.id=line->>'product_id';
     parent_name:=coalesce(parent_name,split_part(coalesce(line->>'product_name','Combo'),' · ',1));
     select parent_name||coalesce(' · '||string_agg(coalesce(c->>'product_name','Producto')||': '||(c->>'aroma'),' · ' order by ord),'')
       into parent_name from jsonb_array_elements(revised->p_line_index->'components') with ordinality x(c,ord) where nullif(c->>'aroma','') is not null;
   end if;
   revised:=jsonb_set(revised,array[p_line_index::text,'product_name'],to_jsonb(parent_name),true);
   if jsonb_typeof(line->'component_aromas')='object' and (select count(*) from jsonb_array_elements(line->'components') c where c->>'product_id'=pid)=1 then
     revised:=jsonb_set(revised,array[p_line_index::text,'component_aromas',pid],to_jsonb(choice),true);
   end if;
 end if;
 for o in select * from public.orders where converted_to_sale_number=s.sale_number for update loop
   if p_component_index is null AND nullif(line->>'combo_product_id','') IS NOT NULL AND o.items IS DISTINCT FROM s.items THEN
     SELECT count(*),min(parent_idx-1)::integer,min(component_idx-1)::integer INTO matches,order_item_index,order_component_index
     FROM jsonb_array_elements(o.items) WITH ORDINALITY parents(parent,parent_idx)
     CROSS JOIN LATERAL jsonb_array_elements(coalesce(parent->'components','[]')) WITH ORDINALITY parts(part,component_idx)
     WHERE parent->>'product_id'=line->>'combo_product_id' AND part->>'product_id'=pid AND part->>'quantity_base' IS NOT DISTINCT FROM (s.items#>path)->>'quantity_base'
       AND public.stayclean_aroma_key(part->>'aroma') IS NOT DISTINCT FROM public.stayclean_aroma_key(old_aroma);
     IF matches<>1 THEN RAISE EXCEPTION 'No se pudo identificar unívocamente el componente del pedido original'; END IF;
     order_path:=ARRAY[order_item_index::text,'components',order_component_index::text];
     ol:=o.items#>order_path;
     order_revised:=jsonb_set(o.items,order_path,ol||jsonb_build_object('aroma',choice),false);
     SELECT p.name INTO order_parent FROM public.products p WHERE p.id=o.items->order_item_index->>'product_id';
     SELECT coalesce(order_parent,'Combo')||coalesce(' · '||string_agg(coalesce(c->>'product_name','Producto')||': '||(c->>'aroma'),' · ' order by ord),'') INTO order_parent
     FROM jsonb_array_elements(order_revised->order_item_index->'components') WITH ORDINALITY x(c,ord) WHERE nullif(c->>'aroma','') IS NOT NULL;
     order_revised:=jsonb_set(order_revised,ARRAY[order_item_index::text,'product_name'],to_jsonb(order_parent),true);
     IF jsonb_typeof(o.items->order_item_index->'component_aromas')='object' AND (SELECT count(*) FROM jsonb_array_elements(o.items->order_item_index->'components') c WHERE c->>'product_id'=pid)=1 THEN
       order_revised:=jsonb_set(order_revised,ARRAY[order_item_index::text,'component_aromas',pid],to_jsonb(choice),true);
     END IF;
   ELSIF o.items is distinct from s.items then
     ol:=o.items#>path;
     if ol is null or ol->>'product_id' is distinct from pid or ol->>'quantity_base' is distinct from (s.items#>path)->>'quantity_base' or lower(coalesce(ol->>'aroma','')) is distinct from lower(coalesce(old_aroma,'')) then
       raise exception 'El pedido original difiere de la venta. Revisalo antes de editar.';
     end if;
     order_revised:=jsonb_set(o.items,path,ol||jsonb_build_object('aroma',choice),false);
     if p_component_index is null then
       order_revised:=jsonb_set(order_revised,path||array['product_name'],item->'product_name',true);
     else
       order_revised:=jsonb_set(order_revised,array[p_line_index::text,'product_name'],to_jsonb(parent_name),true);
       if jsonb_typeof(o.items->p_line_index->'component_aromas')='object' and (select count(*) from jsonb_array_elements(o.items->p_line_index->'components') c where c->>'product_id'=pid)=1 then
         order_revised:=jsonb_set(order_revised,array[p_line_index::text,'component_aromas',pid],to_jsonb(choice),true);
       end if;
     end if;
   else order_revised:=revised;
   end if;
   update public.orders set items=order_revised,updated_at=now() where id=o.id;
 end loop;
 update public.sales set items=revised where id=s.id;
 insert into public.audit_log(id,user_id,user_name,user_role,action,module,reference_id,details)
 values(gen_random_uuid()::text,auth.uid()::text,auth.uid()::text,'STAFF','EDITAR_AROMA_VENTA','VENTAS',s.id,
 jsonb_build_object('product_id',pid,'line_index',p_line_index,'component_index',p_component_index,'previous_aroma',old_aroma,'new_aroma',choice,'quantity_base',item->'quantity_base')::text);
 return jsonb_build_object('changed',true,'items',revised);
end; $function$
;

