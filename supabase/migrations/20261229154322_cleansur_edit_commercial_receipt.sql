ALTER TABLE public.sales ADD COLUMN receipt_original_total numeric, ADD COLUMN receipt_original_items jsonb, ADD COLUMN receipt_adjusted_total numeric, ADD COLUMN receipt_revision integer NOT NULL DEFAULT 0;
ALTER TABLE public.orders ADD COLUMN receipt_revision integer NOT NULL DEFAULT 0;
CREATE OR REPLACE FUNCTION public.stayclean_sync_order_aromas()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE prev jsonb:='[]'; nxt jsonb:='[]'; ignored uuid; old_total numeric; new_total numeric; old_unknown boolean;
BEGIN
 IF TG_OP='UPDATE' AND OLD.stock_deducted AND NOT OLD.stock_restored THEN prev:=OLD.items; END IF;
 IF NEW.stock_deducted AND NOT NEW.stock_restored THEN nxt:=NEW.items; END IF;
 IF prev IS NOT DISTINCT FROM nxt THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' AND OLD.receipt_revision=NEW.receipt_revision AND OLD.created_at<'2026-12-27 13:40:51.224432+00'::timestamptz AND OLD.stock_deducted=NEW.stock_deducted AND OLD.stock_restored=NEW.stock_restored THEN
   SELECT coalesce(sum(qty),0),coalesce(bool_or(aroma_key IS NULL),false) INTO old_total,old_unknown FROM public.stayclean_aroma_lines(prev);
   SELECT coalesce(sum(qty),0) INTO new_total FROM public.stayclean_aroma_lines(nxt);
   IF old_unknown AND old_total=new_total THEN RETURN NEW; END IF;
 END IF;
 SELECT id INTO ignored FROM public.stayclean_mp_payment_intents WHERE request_id=NEW.request_id AND status='pending' LIMIT 1;
 PERFORM public.stayclean_move_aroma_delta(prev,nxt,ignored,TG_OP='INSERT' OR NEW.created_at>='2026-12-27 13:40:51.224432+00'::timestamptz);
 RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION public.stayclean_sync_sale_aromas()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE prev jsonb:='[]'; nxt jsonb:='[]'; old_unknown boolean; old_total numeric; new_total numeric;
BEGIN
 -- Converted orders are handled by the original order, never by its accounting sale.
 IF NEW.id LIKE 'order-%' OR EXISTS(SELECT 1 FROM public.orders WHERE converted_to_sale_number=NEW.sale_number) THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' AND OLD.status='COMPLETADA' THEN prev:=OLD.items; END IF;
 IF NEW.status='COMPLETADA' THEN nxt:=NEW.items; END IF;
 IF prev IS NOT DISTINCT FROM nxt THEN RETURN NEW; END IF;
 -- Adding historic metadata to an unidentified delivery does not move physical stock.
 IF TG_OP='UPDATE' AND OLD.receipt_revision=NEW.receipt_revision AND OLD.created_at<'2026-12-27 13:40:51.224432+00'::timestamptz AND OLD.status=NEW.status THEN
   SELECT coalesce(sum(qty),0),coalesce(bool_or(aroma_key IS NULL),false) INTO old_total,old_unknown FROM public.stayclean_aroma_lines(prev);
   SELECT coalesce(sum(qty),0) INTO new_total FROM public.stayclean_aroma_lines(nxt);
   IF old_unknown AND old_total=new_total THEN RETURN NEW; END IF;
 END IF;
 PERFORM public.stayclean_move_aroma_delta(prev,nxt,NULL,TG_OP='INSERT' OR NEW.created_at>='2026-12-27 13:40:51.224432+00'::timestamptz);
 RETURN NEW;
END $function$
;
CREATE OR REPLACE FUNCTION public.stayclean_staff_sales_history()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
select case when auth.uid() is not null and public.stayclean_is_staff() then
 coalesce((select jsonb_agg(to_jsonb(h) order by h.created_at desc)
 from (
  select s.sale_number as number,s.created_at,s.customer_name as customer,s.total,s.payment_method,s.payment_status,s.status,s.items,'Mostrador'::text as channel,
    coalesce(s.arca_invoice_id::text,'') as fiscal_reference,s.date as sale_date,s.paid_on,s.payment_revision,s.customer_id,true as is_sale,
    exists(select 1 from public.orders o where o.converted_to_sale_number=s.sale_number and (o.mercadopago_order_id is not null or lower(coalesce(o.payment_method,''))='mercado pago' or o.payment_method='Cuenta Corriente' or exists(select 1 from public.cleansur_transfer_accreditations a where a.order_id=o.id))) as external_payment,
    s.receipt_original_total,s.receipt_adjusted_total,s.receipt_revision,
    (s.status='COMPLETADA' and s.arca_invoice_id is null and not exists(select 1 from public.arca_pending_invoices i where i.sale_id=s.id) and s.payment_status in ('PAGADO','PENDIENTE','PAGADA','COBRADO','COBRADA','APROBADO','APROBADA') and coalesce(s.payment_method,'') <> 'Cuenta Corriente' and not exists(select 1 from public.orders o where o.converted_to_sale_number=s.sale_number and o.payment_method='Cuenta Corriente')) as receipt_editable
  from public.sales s
  union all
  select o.order_number,o.created_at,o.customer_name,o.total,o.payment_method,o.payment_status,o.status,o.items,'Tienda online','',o.date,null::date,0,o.customer_id,false,false,null::numeric,null::numeric,0,false
  from public.orders o
  where not exists (select 1 from public.sales s where s.sale_number=o.converted_to_sale_number)
  union all
  select q.order_number,q.created_at,q.customer_name,q.total,q.payment_method,q.payment_status,q.status,q.items,'Prueba · Mercado Pago','',q.date,null::date,0,null::text,false,false,null::numeric,null::numeric,0,false
  from public.stayclean_qa_orders q
 ) h),'[]'::jsonb)
 else null end
$function$
;
CREATE OR REPLACE FUNCTION public.cleansur_edit_sale_payment(p_number text, p_expected_revision integer, p_expected_status text, p_status text, p_method text, p_paid_on date, p_customer_id text, p_note text, p_collect boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
 v public.sales; o public.orders; c public.customers;
 v_day date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
 old_paid boolean; old_cash boolean; new_cash boolean; next_method text;
BEGIN
 IF auth.uid() IS NULL OR public.stayclean_is_staff() IS NOT TRUE THEN
   RAISE EXCEPTION 'Acceso no autorizado' USING ERRCODE='42501';
 END IF;
 IF p_status IS NULL OR p_status NOT IN ('PAGADO','PENDIENTE') THEN RAISE EXCEPTION 'Estado inválido'; END IF;
 -- Same lock order as order accreditation and cancellation.
 SELECT * INTO o FROM public.orders WHERE converted_to_sale_number=p_number FOR UPDATE;
 SELECT * INTO v FROM public.sales WHERE sale_number=p_number FOR UPDATE;
 IF NOT FOUND OR v.status IS DISTINCT FROM 'COMPLETADA' THEN RAISE EXCEPTION 'Venta no disponible'; END IF;
 IF v.payment_revision IS DISTINCT FROM p_expected_revision OR v.payment_status IS DISTINCT FROM p_expected_status THEN
   RAISE EXCEPTION 'La venta cambió. Actualizá el listado antes de continuar';
 END IF;
 IF v.receipt_adjusted_total IS NOT NULL AND v.receipt_adjusted_total <> v.total THEN
   RAISE EXCEPTION 'Hay una diferencia comercial pendiente; no se puede alterar el cobro original desde esta opción';
 END IF;
 old_paid:=coalesce(upper(v.payment_status) IN ('PAGADO','PAGADA','COBRADO','COBRADA','APROBADO','APROBADA'),false);
 IF p_collect AND (old_paid OR p_status<>'PAGADO') THEN RAISE EXCEPTION 'La venta ya fue cobrada o el estado no es válido'; END IF;
 IF o.id IS NOT NULL AND (o.mercadopago_order_id IS NOT NULL OR lower(coalesce(o.payment_method,''))='mercado pago' OR
     EXISTS(SELECT 1 FROM public.cleansur_transfer_accreditations WHERE order_id=o.id)) THEN
   RAISE EXCEPTION 'El pago tiene una acreditación externa: debe conciliarse por su circuito original';
 END IF;
 IF o.id IS NOT NULL AND (o.payment_method='Cuenta Corriente' OR v.payment_method='Cuenta Corriente') THEN
   RAISE EXCEPTION 'Pedido de cuenta corriente: conciliar por el circuito de cuenta corriente';
 END IF;
 IF o.id IS NOT NULL AND (o.payment_method='Transferencia Bancaria' OR p_method IN ('Transferencia','Transferencia Bancaria')) AND
    NOT EXISTS(SELECT 1 FROM public.staff_access WHERE user_id=auth.uid() AND active AND role='ADMIN') THEN
   RAISE EXCEPTION 'La acreditación de transferencias de pedidos requiere un administrador' USING ERRCODE='42501';
 END IF;
 IF p_status='PAGADO' THEN
   IF p_method IS NULL OR p_method NOT IN ('Efectivo','Efectivo contra entrega','Transferencia','Transferencia Bancaria','Débito','Crédito','Tarjeta','Mercado Pago','Otro') THEN RAISE EXCEPTION 'Medio real de cobro requerido'; END IF;
   IF p_paid_on IS NULL OR p_paid_on < v.date OR p_paid_on > v_day THEN RAISE EXCEPTION 'Fecha de cobro inválida'; END IF;
   next_method:=p_method;
 ELSE
   next_method:=NULL;
   p_paid_on:=NULL;
 END IF;
 -- For historical anonymous POS credit require an identified customer. Fiscal trigger prevents changing billed customer identity.
 IF p_status='PENDIENTE' OR p_customer_id IS NOT NULL THEN
   SELECT * INTO c FROM public.customers WHERE id=coalesce(v.customer_id,nullif(p_customer_id,'')) AND active;
   IF NOT FOUND THEN RAISE EXCEPTION 'Seleccioná un cliente registrado'; END IF;
 END IF;
 old_cash:=old_paid AND lower(coalesce(v.payment_method,'')) IN ('efectivo','efectivo contra entrega');
 new_cash:=p_status='PAGADO' AND lower(next_method) IN ('efectivo','efectivo contra entrega');
 IF old_cash OR new_cash THEN
   PERFORM pg_catalog.pg_advisory_xact_lock(629411784);
   IF EXISTS(SELECT 1 FROM public.cash_registers WHERE status='CERRADA' AND
      ((old_cash AND (open_date AT TIME ZONE 'America/Argentina/Buenos_Aires')::date=coalesce(v.paid_on,v.date))
       OR (new_cash AND (open_date AT TIME ZONE 'America/Argentina/Buenos_Aires')::date=p_paid_on))) THEN
     RAISE EXCEPTION 'La corrección afecta una caja cerrada; requiere conciliación antes de editar';
   END IF;
 END IF;
 -- Preserve customer identity unless it was missing. Do not change items/date/total/status.
 UPDATE public.sales SET payment_status=p_status,payment_method=next_method,paid_on=p_paid_on,
   customer_id=coalesce(v.customer_id,c.id),customer_name=case when v.customer_id is null and c.id is not null then c.name else v.customer_name end,
   payment_revision=v.payment_revision+1 WHERE id=v.id;
 IF o.id IS NOT NULL THEN
   -- Keep converted order aligned; do not write any gateway IDs or accreditation records.
   UPDATE public.orders SET payment_status=p_status,payment_method=coalesce(next_method,o.payment_method,'A coordinar'),updated_at=now() WHERE id=o.id;
 END IF;
 INSERT INTO public.audit_log(id,user_id,user_name,user_role,action,module,reference_id,details)
 VALUES(gen_random_uuid()::text,auth.uid()::text,auth.uid()::text,'STAFF',case when p_collect then 'REGISTRAR_COBRO' else 'EDITAR_COBRO' end,'VENTAS',v.id,
 jsonb_build_object('before',jsonb_build_object('status',v.payment_status,'method',v.payment_method,'date',v.paid_on,'customer_id',v.customer_id),
 'after',jsonb_build_object('status',p_status,'method',next_method,'date',p_paid_on,'customer_id',coalesce(v.customer_id,c.id)),
 'total',v.total,'note',left(coalesce(p_note,''),1000))::text);
 RETURN jsonb_build_object('success',true,'sale_id',v.id,'payment_status',p_status,'paid_on',p_paid_on);
END $function$
;
CREATE OR REPLACE FUNCTION public.stayclean_staff_manage_history(p_number text, p_action text, p_method text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  pedido public.orders;
  venta public.sales;
  linea record;
  stock numeric;
begin
  if auth.uid() is null or public.stayclean_is_staff() is not true then
    raise exception 'Acceso no autorizado' using errcode='42501';
  end if;
  if p_action is null or p_action not in ('edit','void') then raise exception 'Acción inválida'; end if;
  if p_action='edit' and (p_method is null or p_method not in ('Efectivo contra entrega','Transferencia Bancaria','Cuenta Corriente','Mercado Pago')) then
    raise exception 'Medio de pago inválido';
  end if;

  if p_number like 'POS-%' and p_action='void' then
    select * into venta from public.sales where sale_number=p_number and id like 'pos-%' for update;
    if not found then raise exception 'Venta inexistente'; end if;
    if venta.status='ANULADA' then return; end if;
    if venta.status<>'COMPLETADA' or venta.payment_status is distinct from 'PENDIENTE' or venta.arca_invoice_id is not null then
      raise exception 'La venta está cerrada, cobrada o tiene factura fiscal';
    end if;
    for linea in select * from public.stayclean_inventory_lines(venta.items) order by product_id loop
      select current_stock into strict stock from public.products where id=linea.product_id for update;
      update public.products set current_stock=stock+linea.quantity_base,updated_at=now() where id=linea.product_id;
      insert into public.inventory_movements(id,product_id,product_name,movement_type,quantity_base,unit_used,quantity_input,previous_stock,new_stock,reference_type,reference_id)
      values(gen_random_uuid()::text,linea.product_id,linea.product_name,'AJUSTE',linea.quantity_base,linea.unit_name,linea.quantity,stock,stock+linea.quantity_base,'ANULACION_VENTA',venta.id);
    end loop;
    perform public.stayclean_move_sealed(venta.items,1);
    update public.sales set status='ANULADA' where id=venta.id;
    return;
  end if;
  select * into pedido from public.orders
    where order_number=p_number or converted_to_sale_number=p_number for update;
  if not found or pedido.mercadopago_order_id is not null
    or coalesce(pedido.payment_status,'PENDIENTE') <> 'PENDIENTE' then
    raise exception 'Solo se admiten cambios en pedidos pendientes de pago sin operación de Mercado Pago';
  end if;
  if pedido.status='CANCELADO' then
    if p_action='void' then return; end if;
    raise exception 'El pedido está anulado';
  end if;

  if pedido.converted_to_sale_number is null then
    if p_action='edit' then
      perform public.stayclean_staff_edit_order_payment(pedido.order_number,p_method);
    else
      perform public.cancel_order_with_stock_restoration(pedido.id,'Anulado desde el historial de ventas');
    end if;
    return;
  end if;

  select * into venta from public.sales where sale_number=pedido.converted_to_sale_number for update;
  if not found or venta.status <> 'COMPLETADA' or venta.payment_status is distinct from 'PENDIENTE'
    or venta.arca_invoice_id is not null then
    raise exception 'La venta está cerrada, cobrada o tiene factura fiscal';
  end if;

  if p_action='edit' then
    update public.sales set payment_method=p_method where id=venta.id;
    update public.orders set payment_method=p_method,updated_at=now() where id=pedido.id;
    return;
  end if;

  if pedido.stock_deducted is not true or pedido.stock_restored is true then
    raise exception 'No se pudo comprobar la salida de stock del pedido';
  end if;
  for linea in
    select product_id,quantity_base as qty from public.stayclean_inventory_lines(venta.items) where venta.receipt_revision>0
    union all
    select product_id, sum(-quantity_base) as qty
    from public.inventory_movements where reference_type='PEDIDO_WEB'
      and reference_id=pedido.id and quantity_base<0 and venta.receipt_revision=0 group by product_id order by product_id
  loop
    select current_stock into strict stock from public.products where id=linea.product_id for update;
    update public.products set current_stock=stock+linea.qty,updated_at=now() where id=linea.product_id;
    insert into public.inventory_movements(id,product_id,product_name,movement_type,quantity_base,
      quantity_input,unit_used,previous_stock,new_stock,reference_type,reference_id,notes)
    select gen_random_uuid()::text,id,name,'REINTEGRO_PEDIDO',linea.qty,linea.qty,base_unit,stock,
      stock+linea.qty,'CANCELACION_PEDIDO',pedido.id,'Anulado desde el historial de ventas'
    from public.products where id=linea.product_id;
  end loop;
  if not found and venta.receipt_revision=0 then raise exception 'No se encontraron movimientos del pedido'; end if;
  perform public.stayclean_move_sealed(pedido.items,1);
  update public.sales set status='ANULADA' where id=venta.id;
  update public.orders set status='CANCELADO',stock_restored=true,updated_at=now(),
    cancellation_reason='Anulado desde el historial de ventas' where id=pedido.id;
end;
$function$
;

CREATE FUNCTION public.stayclean_staff_edit_receipt(p_number text,p_expected_items jsonb,p_expected_revision integer,p_expected_payment_revision integer,p_keep integer[],p_add jsonb,p_save boolean DEFAULT false,p_expected_total numeric DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE s public.sales; o public.orders; c public.customers; p public.products; x record; a jsonb; new_line jsonb;
 kept jsonb; removed jsonb; added jsonb:='[]'; revised jsonb; original numeric; revised_total numeric; new_sub numeric;
 old_sub numeric; multiplier numeric:=1; price numeric; qty numeric; factor numeric; old_stock numeric; paid boolean; external boolean; aroma text; v_unknown boolean;
BEGIN
 IF auth.uid() IS NULL OR public.stayclean_is_staff() IS NOT TRUE THEN RAISE EXCEPTION 'Acceso no autorizado' USING ERRCODE='42501'; END IF;
 SELECT * INTO o FROM public.orders WHERE converted_to_sale_number=p_number FOR UPDATE;
 SELECT * INTO s FROM public.sales WHERE sale_number=p_number FOR UPDATE;
 IF NOT FOUND OR s.status IS DISTINCT FROM 'COMPLETADA' OR s.payment_status NOT IN ('PAGADO','PENDIENTE','PAGADA','COBRADO','COBRADA','APROBADO','APROBADA') OR s.payment_status IS NULL THEN RAISE EXCEPTION 'Venta no disponible para editar'; END IF;
 IF s.arca_invoice_id IS NOT NULL OR EXISTS(SELECT 1 FROM public.arca_pending_invoices i WHERE i.sale_id=s.id) THEN RAISE EXCEPTION 'La factura fiscal requiere nota de crédito o débito'; END IF;
 IF s.payment_method='Cuenta Corriente' OR o.payment_method='Cuenta Corriente' THEN RAISE EXCEPTION 'Conciliá esta venta por cuenta corriente'; END IF;
 IF s.items IS DISTINCT FROM p_expected_items OR s.receipt_revision IS DISTINCT FROM p_expected_revision OR s.payment_revision IS DISTINCT FROM p_expected_payment_revision THEN RAISE EXCEPTION 'La venta cambió. Volvé a abrirla'; END IF;
 paid:=s.payment_status<>'PENDIENTE';
 external:=o.id IS NOT NULL AND (o.mercadopago_order_id IS NOT NULL OR lower(coalesce(o.payment_method,''))='mercado pago' OR EXISTS(SELECT 1 FROM public.cleansur_transfer_accreditations t WHERE t.order_id=o.id));
 IF external AND NOT paid THEN RAISE EXCEPTION 'El pedido tiene un pago externo pendiente de conciliación'; END IF;
 IF o.id IS NOT NULL AND (o.stock_deducted IS NOT TRUE OR o.stock_restored IS TRUE) THEN RAISE EXCEPTION 'No se pudo comprobar la salida de stock'; END IF;
 IF p_keep IS NULL OR jsonb_typeof(p_add) IS DISTINCT FROM 'array' OR jsonb_array_length(p_add)>100 OR EXISTS(SELECT 1 FROM unnest(p_keep) k WHERE k IS NULL OR k<0 OR k>=jsonb_array_length(s.items)) OR cardinality(p_keep)<>(SELECT count(DISTINCT k) FROM unnest(p_keep) k) THEN RAISE EXCEPTION 'Renglones inválidos'; END IF;
 SELECT coalesce(jsonb_agg(i ORDER BY n) FILTER(WHERE (n-1)::integer=ANY(p_keep)),'[]'),coalesce(jsonb_agg(i ORDER BY n) FILTER(WHERE NOT ((n-1)::integer=ANY(p_keep))),'[]'),coalesce(sum((i->>'subtotal')::numeric),0)
 INTO kept,removed,old_sub FROM jsonb_array_elements(s.items) WITH ORDINALITY t(i,n);
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(s.items) i WHERE i->>'subtotal' IS NULL OR i->>'quantity_base' IS NULL) THEN RAISE EXCEPTION 'El comprobante histórico no tiene suficiente detalle de precios o cantidades'; END IF;
 IF EXISTS(SELECT 1 FROM public.stayclean_aroma_lines(removed) WHERE aroma_key IS NULL) THEN RAISE EXCEPTION 'Identificá primero el aroma histórico del producto que devolvés con Editar aromas'; END IF;
 SELECT * INTO c FROM public.customers WHERE id=s.customer_id;
 SELECT 1-coalesce(discount_pct,0)/100 INTO multiplier FROM public.price_lists WHERE id=c.price_list_id;
 FOR a IN SELECT value FROM jsonb_array_elements(p_add) LOOP
   qty:=(a->>'quantity')::numeric;
   IF qty IS NULL OR qty<=0 OR qty<>trunc(qty) OR qty>10000 THEN RAISE EXCEPTION 'Cantidad inválida'; END IF;
   SELECT * INTO p FROM public.products WHERE id=a->>'product_id' AND active;
   IF NOT FOUND OR coalesce(p.sale_to_base_factor,0)<=0 OR coalesce(p.sale_price,0)<=0 THEN RAISE EXCEPTION 'Producto no disponible'; END IF;
   factor:=p.sale_to_base_factor;
   price:=round(CASE WHEN c.cost_price_list_enabled AND NOT EXISTS(SELECT 1 FROM public.stayclean_combo_components WHERE combo_sku=p.sku) THEN coalesce(nullif(p.caviahue_cost,0)*factor,p.sale_price) WHEN c.cost_price_list_enabled THEN p.sale_price ELSE p.sale_price*coalesce(multiplier,1) END,2);
   IF price<=0 THEN RAISE EXCEPTION 'Precio inválido'; END IF;
   aroma:=nullif(btrim(a->>'aroma'),'');
   new_line:=public.stayclean_attach_components(jsonb_build_object('product_id',p.id,'product_name',concat_ws(' · ',p.name,aroma),'aroma',aroma,'component_aromas',coalesce(a->'component_aromas','{}'),'quantity',qty,'quantity_base',qty*factor,'factor_to_base',factor,'unit_name',p.sale_unit,'unit_price',price,'subtotal',qty*price),p.sku);
   added:=added||jsonb_build_array(new_line);
 END LOOP;
 IF EXISTS(SELECT 1 FROM public.stayclean_aroma_lines(added) l WHERE l.aroma_key IS NULL OR NOT EXISTS(SELECT 1 FROM public.product_variants v WHERE v.product_id=l.product_id AND v.active AND public.stayclean_aroma_key(v.variant_name)=l.aroma_key)) THEN RAISE EXCEPTION 'Seleccioná un aroma válido para cada desinfectante agregado'; END IF;
 revised:=kept||added;
 IF jsonb_array_length(revised)>100 THEN RAISE EXCEPTION 'Demasiados artículos'; END IF;
 SELECT coalesce(sum((i->>'subtotal')::numeric),0) INTO new_sub FROM jsonb_array_elements(revised) i;
 original:=coalesce(s.receipt_original_total,s.total);
 revised_total:=round(coalesce(s.receipt_adjusted_total,s.total)+new_sub-old_sub,2);
 IF revised_total<0 THEN RAISE EXCEPTION 'El total no puede quedar negativo; revisá el descuento original'; END IF;
 IF NOT p_save THEN RETURN jsonb_build_object('items',revised,'original_total',original,'revised_total',revised_total,'accounted_total',s.total,'paid_amount',CASE WHEN paid THEN s.total ELSE 0 END,'balance',revised_total-CASE WHEN paid THEN s.total ELSE 0 END); END IF;
 IF p_expected_total IS DISTINCT FROM revised_total THEN RAISE EXCEPTION 'El precio cambió. Volvé a calcular la diferencia'; END IF;
 IF revised IS NOT DISTINCT FROM s.items THEN RAISE EXCEPTION 'No hay cambios'; END IF;
 IF o.id IS NOT NULL AND EXISTS(
   (SELECT product_id,quantity_base FROM public.stayclean_inventory_lines(o.items) EXCEPT SELECT product_id,quantity_base FROM public.stayclean_inventory_lines(s.items))
   UNION ALL (SELECT product_id,quantity_base FROM public.stayclean_inventory_lines(s.items) EXCEPT SELECT product_id,quantity_base FROM public.stayclean_inventory_lines(o.items))
 ) OR o.id IS NOT NULL AND EXISTS((SELECT product_id,aroma_key,qty FROM public.stayclean_aroma_lines(o.items) EXCEPT SELECT product_id,aroma_key,qty FROM public.stayclean_aroma_lines(s.items)) UNION ALL (SELECT product_id,aroma_key,qty FROM public.stayclean_aroma_lines(s.items) EXCEPT SELECT product_id,aroma_key,qty FROM public.stayclean_aroma_lines(o.items))
 ) THEN RAISE EXCEPTION 'El pedido y la venta tienen un detalle de stock diferente'; END IF;
 -- Lock products in deterministic order; apply only the quantity difference.
 FOR x IN SELECT product_id,sum(delta) delta FROM (
  SELECT product_id,quantity_base delta FROM public.stayclean_inventory_lines(removed)
  UNION ALL SELECT product_id,-quantity_base FROM public.stayclean_inventory_lines(added)
 ) t GROUP BY product_id ORDER BY product_id LOOP
  SELECT current_stock INTO STRICT old_stock FROM public.products WHERE id=x.product_id FOR UPDATE;
  IF x.delta<0 AND old_stock+x.delta<public.stayclean_reserved_stock(x.product_id) THEN RAISE EXCEPTION 'Stock insuficiente para %',(SELECT name FROM public.products WHERE id=x.product_id); END IF;
  IF x.delta<>0 THEN
   UPDATE public.products SET current_stock=old_stock+x.delta,updated_at=now() WHERE id=x.product_id;
   INSERT INTO public.inventory_movements(id,product_id,product_name,movement_type,quantity_base,unit_used,quantity_input,previous_stock,new_stock,unit_cost,reference_type,reference_id,notes,user_name)
   SELECT gen_random_uuid()::text,id,name,'AJUSTE',x.delta,base_unit,abs(x.delta),old_stock,old_stock+x.delta,caviahue_cost,'EDICION_COMPROBANTE',s.id,'Corrección de venta '||s.sale_number,auth.uid()::text FROM public.products WHERE id=x.product_id;
  END IF;
 END LOOP;
 PERFORM public.stayclean_move_sealed(removed,1);
 IF o.id IS NOT NULL THEN UPDATE public.orders SET items=revised,receipt_revision=receipt_revision+1,subtotal=CASE WHEN paid THEN subtotal ELSE new_sub END,total=CASE WHEN paid THEN total ELSE revised_total END,updated_at=now() WHERE id=o.id; END IF;
 UPDATE public.sales SET receipt_original_total=original,receipt_original_items=coalesce(receipt_original_items,s.items),receipt_adjusted_total=revised_total,receipt_revision=receipt_revision+1,
 items=revised,subtotal=CASE WHEN paid THEN subtotal ELSE new_sub END,total=CASE WHEN paid THEN total ELSE revised_total END,payment_revision=payment_revision+1 WHERE id=s.id;
 INSERT INTO public.audit_log(id,user_id,user_name,user_role,action,module,reference_id,details)
 VALUES(gen_random_uuid()::text,auth.uid()::text,auth.uid()::text,'STAFF','EDITAR_COMPROBANTE','VENTAS',s.id,jsonb_build_object('before_items',s.items,'after_items',revised,'before_order_items',o.items,'original_total',original,'before_total',coalesce(s.receipt_adjusted_total,s.total),'after_total',revised_total,'paid_amount',CASE WHEN paid THEN s.total ELSE 0 END)::text);
 RETURN jsonb_build_object('success',true,'original_total',original,'revised_total',revised_total,'paid_amount',CASE WHEN paid THEN s.total ELSE 0 END,'balance',revised_total-CASE WHEN paid THEN s.total ELSE 0 END);
END $function$;
REVOKE ALL ON FUNCTION public.stayclean_staff_edit_receipt(text,jsonb,integer,integer,integer[],jsonb,boolean,numeric) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.stayclean_staff_edit_receipt(text,jsonb,integer,integer,integer[],jsonb,boolean,numeric) TO authenticated;

