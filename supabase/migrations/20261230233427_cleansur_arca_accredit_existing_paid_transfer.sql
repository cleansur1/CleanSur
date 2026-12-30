-- Permit explicit fiscal accreditation of transfers already recorded as paid,
-- without rewriting payment status or creating a new cash movement.
CREATE OR REPLACE FUNCTION public.cleansur_confirm_transfer_total(p_order text, p_actor uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $function$
DECLARE
  o public.orders%rowtype;
  s public.sales%rowtype;
  prior public.cleansur_transfer_accreditations%rowtype;
  internal_reference text;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.staff_access WHERE user_id = p_actor AND active AND role = 'ADMIN'
  ) THEN
    RAISE EXCEPTION 'Acceso fiscal restringido' USING errcode = '42501';
  END IF;

  SELECT * INTO STRICT o FROM public.orders WHERE id = p_order FOR UPDATE;
  SELECT * INTO prior FROM public.cleansur_transfer_accreditations WHERE order_id = p_order;
  IF FOUND THEN
    -- Preserve existing idempotency and amount validation.
    PERFORM public.cleansur_confirm_transfer(p_order, prior.reference, o.total, p_actor);
    RETURN;
  END IF;

  internal_reference := upper('CLEANSUR:' || md5(p_order));
  IF o.payment_status IS DISTINCT FROM 'PAGADO' THEN
    -- Existing flow: staff explicitly confirms a pending transfer.
    PERFORM public.cleansur_confirm_transfer(p_order, internal_reference, o.total, p_actor);
    RETURN;
  END IF;

  -- Legacy/ERP-paid orders: only reconcile accreditation for matching completed sales.
  IF o.payment_method IS DISTINCT FROM 'Transferencia Bancaria'
     OR o.status IS DISTINCT FROM 'ENTREGADO'
     OR o.stock_restored IS TRUE
     OR o.mercadopago_order_id IS NOT NULL
     OR o.converted_to_sale_number IS NULL
     OR o.total IS NULL OR NOT (o.total > 0 AND o.total < 'Infinity'::numeric) THEN
    RAISE EXCEPTION 'El pedido pagado requiere revisión antes de acreditar fiscalmente';
  END IF;

  SELECT * INTO s FROM public.sales
    WHERE sale_number = o.converted_to_sale_number FOR UPDATE;
  IF NOT FOUND OR s.status IS DISTINCT FROM 'COMPLETADA'
     OR s.payment_status IS DISTINCT FROM 'PAGADO'
     OR s.payment_method IS DISTINCT FROM o.payment_method
     OR s.total IS DISTINCT FROM o.total THEN
    RAISE EXCEPTION 'La venta pagada no coincide con el pedido; revisá importe y estado de pago';
  END IF;
  IF s.arca_invoice_id IS NOT NULL OR EXISTS (
    SELECT 1 FROM public.arca_invoices WHERE sale_id = s.id
  ) THEN
    RAISE EXCEPTION 'La venta ya tiene una factura fiscal';
  END IF;
  IF s.receipt_adjusted_total IS NOT NULL AND s.receipt_adjusted_total IS DISTINCT FROM s.total THEN
    RAISE EXCEPTION 'El comprobante comercial tiene una diferencia pendiente de conciliación';
  END IF;

  -- Only accreditation metadata; no change to orders, sales, cash or inventory.
  INSERT INTO public.cleansur_transfer_accreditations(order_id,reference,amount,actor)
    VALUES(p_order,internal_reference,o.total,p_actor);
END;
$function$;

REVOKE EXECUTE ON FUNCTION public.cleansur_confirm_transfer_total(text, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cleansur_confirm_transfer_total(text, uuid) TO service_role;
