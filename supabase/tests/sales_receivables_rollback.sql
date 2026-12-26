-- Run with the project SQL administrator. Everything within the inner block is rolled back.
-- No external services or checkout are called. Existing rows are never edited.
DO $test$
DECLARE
  actor uuid; customer text; prod text; combo text; req uuid; payload jsonb; result jsonb;
  v public.sales; n integer; cash_before numeric; paid_before numeric; stock_before jsonb; stock_after jsonb;
  day_ar date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
  got_rejection boolean;
BEGIN
  SELECT user_id INTO STRICT actor FROM public.staff_access WHERE active AND role='ADMIN' LIMIT 1;
  SELECT id INTO STRICT customer FROM public.customers WHERE active AND NOT cost_price_list_enabled ORDER BY id LIMIT 1;
  SELECT p.id INTO STRICT prod FROM public.products p WHERE p.active AND p.sale_price>0 AND p.current_stock>=2*p.sale_to_base_factor
    AND NOT EXISTS(SELECT 1 FROM public.stayclean_combo_components c WHERE c.combo_sku=p.sku)
    ORDER BY p.current_stock DESC LIMIT 1;
  SELECT p.id INTO STRICT combo FROM public.products p WHERE p.active AND p.sale_price>0
    AND EXISTS(SELECT 1 FROM public.stayclean_combo_components c WHERE c.combo_sku=p.sku)
    AND NOT EXISTS(SELECT 1 FROM public.stayclean_combo_components c LEFT JOIN public.products cp ON cp.sku=c.component_sku
      WHERE c.combo_sku=p.sku AND (cp.id IS NULL OR cp.current_stock < c.quantity))
    ORDER BY p.sku LIMIT 1;
  BEGIN
    PERFORM set_config('request.jwt.claim.sub',actor::text,true);
    SELECT jsonb_object_agg(id,current_stock) INTO stock_before FROM public.products;
    cash_before:=(public.stayclean_staff_cash_register('read')->>'cash_sales')::numeric;
    SELECT coalesce(sum(total),0) INTO paid_before FROM public.sales WHERE status='COMPLETADA' AND upper(payment_status) IN ('PAGADO','PAGADA','COBRADO','COBRADA','APROBADO','APROBADA');
    req:=gen_random_uuid();
    payload:=jsonb_build_object('request_id',req,'customer_id',customer,'payment_method','Pendiente de pago','items',jsonb_build_array(jsonb_build_object('product_id',prod,'quantity',1),jsonb_build_object('product_id',combo,'quantity',1)));
    result:=public.stayclean_staff_record_sale(payload);
    SELECT * INTO STRICT v FROM public.sales WHERE id=result->>'sale_id';
    IF v.payment_status<>'PENDIENTE' OR v.paid_on IS NOT NULL OR v.customer_id IS DISTINCT FROM customer THEN RAISE EXCEPTION 'Pending creation failed'; END IF;
    SELECT count(*) INTO n FROM public.inventory_movements WHERE reference_id=v.id;
    IF n<2 THEN RAISE EXCEPTION 'Missing component inventory movements'; END IF;
    IF EXISTS(SELECT 1 FROM public.stayclean_inventory_lines(v.items) l JOIN public.products p ON p.id=l.product_id WHERE p.current_stock IS DISTINCT FROM (stock_before->>p.id)::numeric-l.quantity_base) THEN RAISE EXCEPTION 'Stock deduction incorrect'; END IF;
    result:=public.stayclean_staff_record_sale(payload);
    IF result->>'replayed'<>'true' OR (SELECT count(*) FROM public.inventory_movements WHERE reference_id=v.id)<>n THEN RAISE EXCEPTION 'Duplicate creation'; END IF;
    IF (public.stayclean_staff_cash_register('read')->>'cash_sales')::numeric<>cash_before THEN RAISE EXCEPTION 'Unpaid sale entered cash'; END IF;
    IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(public.stayclean_staff_sales_history()) h WHERE h->>'number'=v.sale_number AND h->>'payment_status'='PENDIENTE') THEN RAISE EXCEPTION 'Missing pending history'; END IF;
    SELECT jsonb_object_agg(id,current_stock) INTO stock_after FROM public.products;
    PERFORM public.cleansur_edit_sale_payment(v.sale_number,v.payment_revision,v.payment_status,'PAGADO','Transferencia',day_ar,NULL,'QA rollback collection',true);
    IF (SELECT coalesce(sum(total),0) FROM public.sales WHERE status='COMPLETADA' AND upper(payment_status) IN ('PAGADO','PAGADA','COBRADO','COBRADA','APROBADO','APROBADA'))<>paid_before+v.total THEN RAISE EXCEPTION 'Collection not reflected exactly once'; END IF;
    got_rejection:=false;
    BEGIN
      PERFORM public.cleansur_edit_sale_payment(v.sale_number,v.payment_revision,v.payment_status,'PAGADO','Transferencia',day_ar,NULL,NULL,true);
    EXCEPTION WHEN raise_exception THEN got_rejection:=true;
    END;
    IF NOT got_rejection THEN RAISE EXCEPTION 'Duplicate collection accepted'; END IF;
    SELECT * INTO STRICT v FROM public.sales WHERE id=v.id;
    IF v.payment_status<>'PAGADO' OR v.paid_on IS DISTINCT FROM day_ar THEN RAISE EXCEPTION 'Payment failed to persist'; END IF;
    IF stock_after IS DISTINCT FROM (SELECT jsonb_object_agg(id,current_stock) FROM public.products) THEN RAISE EXCEPTION 'Payment changed stock'; END IF;
    PERFORM public.cleansur_edit_sale_payment(v.sale_number,v.payment_revision,v.payment_status,'PENDIENTE',NULL,NULL,NULL,'QA rollback correction',false);
    IF (SELECT coalesce(sum(total),0) FROM public.sales WHERE status='COMPLETADA' AND upper(payment_status) IN ('PAGADO','PAGADA','COBRADO','COBRADA','APROBADO','APROBADA'))<>paid_before THEN RAISE EXCEPTION 'Reversal failed'; END IF;
    IF stock_after IS DISTINCT FROM (SELECT jsonb_object_agg(id,current_stock) FROM public.products) THEN RAISE EXCEPTION 'Reversal changed stock'; END IF;
    PERFORM public.stayclean_staff_manage_history(v.sale_number,'void',NULL);
    PERFORM public.stayclean_staff_manage_history(v.sale_number,'void',NULL);
    IF stock_before IS DISTINCT FROM (SELECT jsonb_object_agg(id,current_stock) FROM public.products) THEN RAISE EXCEPTION 'Cancellation did not restore stock exactly once'; END IF;
    IF (SELECT status FROM public.sales WHERE id=v.id)<>'ANULADA' THEN RAISE EXCEPTION 'Cancellation did not persist'; END IF;
    IF (SELECT count(*) FROM public.audit_log WHERE reference_id=v.id AND action IN ('REGISTRAR_COBRO','EDITAR_COBRO'))<>2 THEN RAISE EXCEPTION 'Missing or duplicate audit'; END IF;
    -- Immediate cash payment, then correction to pending, with the identical underlying sale.
    req:=gen_random_uuid();
    result:=public.stayclean_staff_record_sale(jsonb_build_object('request_id',req,'customer_id',customer,'payment_method','Efectivo','items',jsonb_build_array(jsonb_build_object('product_id',prod,'quantity',1))));
    SELECT * INTO STRICT v FROM public.sales WHERE id=result->>'sale_id';
    IF v.payment_status<>'PAGADO' OR (public.stayclean_staff_cash_register('read')->>'cash_sales')::numeric<>cash_before+v.total THEN RAISE EXCEPTION 'Immediate cash sale incorrect'; END IF;
    PERFORM public.cleansur_edit_sale_payment(v.sale_number,v.payment_revision,v.payment_status,'PENDIENTE',NULL,NULL,NULL,NULL,false);
    IF (public.stayclean_staff_cash_register('read')->>'cash_sales')::numeric<>cash_before THEN RAISE EXCEPTION 'Cash correction failed'; END IF;
    PERFORM public.stayclean_staff_manage_history(v.sale_number,'void',NULL);
    IF stock_before IS DISTINCT FROM (SELECT jsonb_object_agg(id,current_stock) FROM public.products) THEN RAISE EXCEPTION 'Stock not restored after cash sale'; END IF;
    -- Roll back every synthetic write (including audit, stock, sale and timestamps).
    RAISE EXCEPTION USING ERRCODE='P9999', MESSAGE='QA rollback';
  EXCEPTION WHEN SQLSTATE 'P9999' THEN NULL;
  END;
END
$test$;
SELECT 'PASS: pending + combo stock, idempotency, transfer, reversal, cancel, cash and audit; rollback completed' AS result;
