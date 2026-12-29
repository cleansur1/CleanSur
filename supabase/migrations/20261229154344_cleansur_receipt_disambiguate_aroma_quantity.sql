CREATE OR REPLACE FUNCTION public.stayclean_staff_edit_receipt(p_number text,p_expected_items jsonb,p_expected_revision integer,p_expected_payment_revision integer,p_keep integer[],p_add jsonb,p_save boolean DEFAULT false,p_expected_total numeric DEFAULT NULL)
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
 ) OR o.id IS NOT NULL AND EXISTS((SELECT l.product_id,l.aroma_key,l.qty FROM public.stayclean_aroma_lines(o.items) l EXCEPT SELECT l.product_id,l.aroma_key,l.qty FROM public.stayclean_aroma_lines(s.items) l) UNION ALL (SELECT l.product_id,l.aroma_key,l.qty FROM public.stayclean_aroma_lines(s.items) l EXCEPT SELECT l.product_id,l.aroma_key,l.qty FROM public.stayclean_aroma_lines(o.items) l)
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

