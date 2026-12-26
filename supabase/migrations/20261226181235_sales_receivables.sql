-- Sales payments: preserve historical statuses and all inventory movements.
ALTER TABLE public.sales ADD COLUMN IF NOT EXISTS paid_on date;
ALTER TABLE public.sales ADD COLUMN IF NOT EXISTS payment_revision integer NOT NULL DEFAULT 0;
-- Historical records retain revision 0; actual collection date is not invented.
CREATE OR REPLACE FUNCTION public.cleansur_sale_payment_revision()
RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND row(OLD.payment_status,OLD.payment_method,OLD.paid_on,OLD.customer_id)
       IS DISTINCT FROM row(NEW.payment_status,NEW.payment_method,NEW.paid_on,NEW.customer_id) THEN
    NEW.payment_revision := OLD.payment_revision + 1;
    IF upper(NEW.payment_status) IN ('PAGADO','PAGADA','COBRADO','COBRADA','APROBADO','APROBADA') THEN
      IF OLD.payment_status IS DISTINCT FROM NEW.payment_status AND NEW.paid_on IS NULL THEN
        NEW.paid_on := (now() AT TIME ZONE 'America/Argentina/Buenos_Aires')::date;
      END IF;
    ELSE
      NEW.paid_on := NULL;
    END IF;
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.cleansur_sale_payment_revision() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS cleansur_sale_payment_revision ON public.sales;
CREATE TRIGGER cleansur_sale_payment_revision BEFORE UPDATE ON public.sales
FOR EACH ROW EXECUTE FUNCTION public.cleansur_sale_payment_revision();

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
  if v_payment not in ('Efectivo','Transferencia','Transferencia Bancaria','Efectivo contra entrega','Débito','Crédito','Tarjeta','Mercado Pago','Otro','Cuenta Corriente','Pendiente de pago','A coordinar') then raise exception 'Medio de pago inválido'; end if;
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
  values(v_id,'POS-'||left(v_req::text,8),v_day,v_customer.id,coalesce(v_customer.name,v_name,'Consumidor final'),v_lines,v_total,v_total,case when v_payment='Pendiente de pago' then null else v_payment end,case when v_pending then 'PENDIENTE' else 'PAGADO' end,'COMPLETADA',null,auth.uid()::text,left(coalesce(p_sale->>'notes',''),500),case when not v_pending then v_day end,1);
  insert into public.audit_log(id,user_id,user_name,user_role,action,module,reference_id,details)
  values(gen_random_uuid()::text,auth.uid()::text,auth.uid()::text,'STAFF','CREAR_VENTA','VENTAS',v_id,
      jsonb_build_object('payment_status',case when v_pending then 'PENDIENTE' else 'PAGADO' end,'total',v_total,'payment_method',v_payment)::text);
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
  insert into public.sales(id,sale_number,date,customer_id,customer_name,items,subtotal,discount_amount,total,payment_method,payment_status,status,user_id,user_name,notes,paid_on,payment_revision)
  values('pos-'||v_id,v_sale_number,v_date,v_customer,v_name,v_items,v_sub,0,v_total,nullif(v_payment,'Pendiente de pago'),case when v_payment='Pendiente de pago' then 'PENDIENTE' else 'PAGADO' end,'COMPLETADA',null,auth.uid()::text,left(coalesce(p_sale->>'notes',''),500),case when v_payment<>'Pendiente de pago' then v_date end,1);
  insert into public.audit_log(id,user_id,user_name,user_role,action,module,reference_id,details)
  values(gen_random_uuid()::text,auth.uid()::text,auth.uid()::text,'STAFF','CREAR_VENTA','VENTAS','pos-'||v_id,'Venta POS por '||v_total::text);
  return jsonb_build_object('success',true,'sale_id','pos-'||v_id,'sale_number',v_sale_number,'total',v_total,'replayed',false);
end;
$function$;


-- Atomic payment edit. Same sale, no inventory or fiscal operations.
CREATE OR REPLACE FUNCTION public.cleansur_edit_sale_payment(
 p_number text,p_expected_revision integer,p_expected_status text,p_status text,p_method text,
 p_paid_on date,p_customer_id text,p_note text,p_collect boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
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
END $$;
REVOKE ALL ON FUNCTION public.cleansur_edit_sale_payment(text,integer,text,text,text,date,text,text,boolean) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.cleansur_edit_sale_payment(text,integer,text,text,text,date,text,text,boolean) TO authenticated;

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
    exists(select 1 from public.orders o where o.converted_to_sale_number=s.sale_number and (o.mercadopago_order_id is not null or lower(coalesce(o.payment_method,''))='mercado pago' or o.payment_method='Cuenta Corriente' or exists(select 1 from public.cleansur_transfer_accreditations a where a.order_id=o.id))) as external_payment
  from public.sales s
  union all
  select o.order_number,o.created_at,o.customer_name,o.total,o.payment_method,o.payment_status,o.status,o.items,'Tienda online','',o.date,null::date,0,o.customer_id,false,false
  from public.orders o
  where not exists (select 1 from public.sales s where s.sale_number=o.converted_to_sale_number)
  union all
  select q.order_number,q.created_at,q.customer_name,q.total,q.payment_method,q.payment_status,q.status,q.items,'Prueba · Mercado Pago','',q.date,null::date,0,null::text,false,false
  from public.stayclean_qa_orders q
 ) h),'[]'::jsonb)
 else null end
$function$;

CREATE OR REPLACE FUNCTION public.stayclean_staff_cash_register(p_action text DEFAULT 'read'::text, p_cash numeric DEFAULT NULL::numeric, p_notes text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  day_ar date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
  register public.cash_registers;
  cash_sales numeric;
  cash_expenses numeric;
  expected numeric;
  register_day date;
begin
  if auth.uid() is null or public.stayclean_is_staff() is not true then
    raise exception 'Acceso no autorizado' using errcode='42501';
  end if;
  if p_action is null or p_action not in ('read','open','close') then
    raise exception 'Acción inválida';
  end if;
  if p_action <> 'read' and not coalesce(p_cash between 0 and 999999999 and p_cash=round(p_cash,2),false) then
    raise exception 'Ingresá un importe válido';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(629411784);
  select * into register from public.cash_registers
  where status='ABIERTA' or (open_date at time zone 'America/Argentina/Buenos_Aires')::date=day_ar
  order by (status='ABIERTA') desc, open_date desc limit 1;

  if p_action='open' then
    if register.id is not null then raise exception 'Ya hay una caja registrada'; end if;
    insert into public.cash_registers(id,open_date,initial_cash,status)
    values(gen_random_uuid()::text,now(),p_cash,'ABIERTA') returning * into register;
  end if;

  register_day := coalesce((register.open_date at time zone 'America/Argentina/Buenos_Aires')::date,day_ar);
  select coalesce(sum(total),0) into cash_sales from public.sales
    where coalesce(paid_on,date)=register_day and status='COMPLETADA' and upper(payment_status) in ('PAGADO','PAGADA','COBRADO','COBRADA','APROBADO','APROBADA')
      and lower(payment_method) in ('efectivo','efectivo contra entrega');
  select coalesce(sum(amount),0) into cash_expenses from public.expenses
    where date=register_day and lower(payment_method)='efectivo';
  expected := coalesce(register.initial_cash,0)+cash_sales-cash_expenses;

  if p_action='close' then
    if register.status is distinct from 'ABIERTA' then raise exception 'No hay una caja abierta'; end if;
    update public.cash_registers set close_date=now(),status='CERRADA',final_cash_expected=expected,
      final_cash_counted=p_cash,difference=p_cash-expected,notes=left(p_notes,500)
    where id=register.id returning * into register;
  end if;
  return jsonb_build_object('date',register_day,'register',to_jsonb(register),
    'cash_sales',cash_sales,'cash_expenses',cash_expenses,
    'expected',coalesce(register.final_cash_expected,expected),
    'history',(select coalesce(jsonb_agg(to_jsonb(r) order by open_date desc),'[]'::jsonb)
       from (select * from public.cash_registers where status='CERRADA' order by open_date desc limit 30) r));
end;
$function$;

