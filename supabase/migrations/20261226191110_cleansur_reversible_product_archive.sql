create schema if not exists cleansur_product_internal;
revoke all on schema cleansur_product_internal from public, anon;
grant usage on schema cleansur_product_internal to authenticated, service_role;

create or replace function cleansur_product_internal.set_product_active(p_product_id text, p_active boolean)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
 v_product public.products%rowtype;
 v_action text;
begin
 if auth.uid() is null or public.stayclean_is_staff() is not true then
   raise exception 'No autorizado' using errcode='42501';
 end if;
 if p_product_id is null or btrim(p_product_id)='' or p_active is null then raise exception 'Producto o estado inválido'; end if;
 select * into v_product from public.products where id=p_product_id for update;
 if not found then raise exception 'Producto inexistente'; end if;
 if v_product.active is not distinct from p_active and (p_active or v_product.publish_online is false) then return to_jsonb(v_product); end if;
 if not p_active then
   if exists(select 1 from public.stayclean_combo_components c
      join public.products p on p.sku=c.combo_sku and p.active is true
      where c.component_sku=v_product.sku and p.id<>v_product.id)
   then raise exception 'El producto forma parte de una promoción activa. Desactivá primero la promoción o modificá sus componentes.'; end if;
   if public.stayclean_reserved_stock(v_product.id)>0 or exists(
     select 1 from public.stayclean_mp_payment_intents i where i.status='pending' and i.expires_at>now() and
       (strpos(i.items_snapshot::text,to_jsonb(v_product.id)::text)>0 or strpos(i.items_snapshot::text,to_jsonb(v_product.sku)::text)>0)
   ) then raise exception 'El producto tiene una reserva de pago pendiente. Resolvela antes de desactivarlo.'; end if;
   if exists(select 1 from public.orders o where upper(coalesce(o.status,'')) not in ('CANCELADO','ENTREGADO','ANULADO','COMPLETADO')
        and (strpos(o.items::text,to_jsonb(v_product.id)::text)>0 or strpos(o.items::text,to_jsonb(v_product.sku)::text)>0))
   then raise exception 'El producto tiene pedidos pendientes. Resolvelos antes de desactivarlo.'; end if;
   if exists(select 1 from public.purchase_orders o where upper(coalesce(o.status,'')) not in ('CANCELADA','CANCELADO','RECIBIDA','RECIBIDO','ANULADA','ANULADO','COMPLETADA','COMPLETADO','CERRADA','CERRADO')
        and (strpos(o.items::text,to_jsonb(v_product.id)::text)>0 or strpos(o.items::text,to_jsonb(v_product.sku)::text)>0))
     or exists(select 1 from public.stayclean_pending_purchases o where upper(coalesce(o.status,'')) not in ('CANCELADO','CANCELADA','RECIBIDO','RECIBIDA','ANULADO','ANULADA','COMPLETADO','COMPLETADA','CONFIRMADO','CONFIRMADA')
        and (strpos(o.items::text,to_jsonb(v_product.id)::text)>0 or strpos(o.items::text,to_jsonb(v_product.sku)::text)>0))
   then raise exception 'El producto tiene compras pendientes. Resolvelas antes de desactivarlo.'; end if;
 else
   if exists(select 1 from public.stayclean_combo_components c where c.combo_sku=v_product.sku
     and not exists(select 1 from public.products p where p.sku=c.component_sku and p.active is true))
   then raise exception 'La promoción tiene componentes inactivos. Reactivalos antes.'; end if;
 end if;
 -- Una baja nunca borra ni ajusta stock. La reactivación no publica automáticamente.
 update public.products set active=p_active,publish_online=false,updated_at=now()
 where id=v_product.id returning * into v_product;
 v_action:=case when p_active then 'REACTIVAR_PRODUCTO' else 'ARCHIVAR_PRODUCTO' end;
 insert into public.audit_log(id,user_id,user_name,user_role,action,module,reference_id,details)
 values(gen_random_uuid()::text,auth.uid()::text,auth.uid()::text,'STAFF',v_action,'PRODUCTOS',v_product.id,
  v_product.name||' (SKU '||v_product.sku||'). Stock sin cambios: '||coalesce(v_product.current_stock,0)::text);
 return to_jsonb(v_product);
end
$function$;
revoke all on function cleansur_product_internal.set_product_active(text,boolean) from public, anon;
grant execute on function cleansur_product_internal.set_product_active(text,boolean) to authenticated, service_role;

create or replace function public.stayclean_staff_set_product_active(p_product_id text,p_active boolean)
returns jsonb
language sql
security invoker
set search_path to ''
as $function$
 select cleansur_product_internal.set_product_active(p_product_id,p_active)
$function$;
revoke all on function public.stayclean_staff_set_product_active(text,boolean) from public, anon;
grant execute on function public.stayclean_staff_set_product_active(text,boolean) to authenticated, service_role;
