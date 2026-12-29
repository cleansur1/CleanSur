CREATE OR REPLACE FUNCTION public.cleansur_arca_reserve(p_sale text, p_cuit text, p_punto integer, p_numero bigint, p_doc_tipo integer, p_doc_nro text, p_iva integer, p_total numeric)
 RETURNS arca_pending_invoices
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare s public.sales;
declare pending public.arca_pending_invoices;
declare document text;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_cuit || ':' || p_punto, 0));
  select * into strict s from public.sales where id = p_sale for update;
  if s.status is distinct from 'COMPLETADA' or s.total is distinct from p_total
     or s.arca_invoice_id is not null
     or exists (select 1 from public.arca_invoices where sale_id = p_sale) then
    raise exception 'La venta cambió o ya está facturada';
  end if;
  if s.receipt_adjusted_total is not null and s.receipt_adjusted_total is distinct from s.total then
    raise exception 'El comprobante comercial tiene una diferencia pendiente de conciliación; no se puede emitir factura fiscal con el importe anterior';
  end if;
  document := regexp_replace(coalesce(s.customer_cuit_dni, ''), '[[:space:].-]', '', 'g');
  if document is distinct from p_doc_nro then
    raise exception 'Cambió el documento de la venta';
  end if;
  if exists (select 1 from public.arca_pending_invoices where cuit = p_cuit and punto = p_punto) then
    raise exception 'Hay un comprobante pendiente de conciliación en este punto de venta';
  end if;
  if exists (select 1 from public.arca_invoices where cuit_emisor = p_cuit and punto_vta = p_punto
      and tipo_cbte = 'C' and nro_cbte >= p_numero) then
    raise exception 'La numeración consultada quedó desactualizada';
  end if;
  insert into public.arca_pending_invoices(sale_id,cuit,punto,numero,doc_tipo,doc_nro,receptor_iva_id,fecha,total,nombre)
  values(p_sale,p_cuit,p_punto,p_numero,p_doc_tipo,p_doc_nro,p_iva,
    (now() at time zone 'America/Argentina/Buenos_Aires')::date,s.total,s.customer_name)
  returning * into pending;
  return pending;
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
 'sales_total', (select coalesce(sum(coalesce(receipt_adjusted_total,total)),0) from public.sales where status='COMPLETADA' and payment_status is distinct from 'NO_APLICA'),
 'withdrawals_total', (select coalesce(sum(total),0) from public.sales where status='COMPLETADA' and payment_status='NO_APLICA'),
 'withdrawals', (select count(*) from public.sales where status='COMPLETADA' and payment_status='NO_APLICA'),
 'orders', (select count(*) from public.orders),
 'customers', (select count(*) from public.customers),
 'low_stock', (select count(*) from public.products where active and current_stock <= coalesce(min_stock,0))
) else null end
$function$
;

