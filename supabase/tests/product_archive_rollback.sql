do $test$
declare
 v_staff uuid;
 v_id text:='test-archive-'||gen_random_uuid()::text;
 v_sku text:='TEST-'||left(gen_random_uuid()::text,16);
 v_combo_id text:='test-combo-'||gen_random_uuid()::text;
 v_combo_sku text:='PROMO-TEST-'||left(gen_random_uuid()::text,12);
 v_result jsonb;
 v_blocked boolean:=false;
begin
 select user_id into v_staff from public.staff_access where active limit 1;
 if v_staff is null then raise exception 'No hay personal activo para la prueba'; end if;
 perform set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
 begin
  perform public.stayclean_staff_set_product_active(v_id,false);
 exception when insufficient_privilege then v_blocked:=true;
 end;
 if not v_blocked then raise exception 'Falló autorización'; end if;
 perform set_config('request.jwt.claim.sub',v_staff::text,true);
 begin
  insert into public.products(id,sku,name,current_stock,active,publish_online,sale_price,sale_to_base_factor)
  values(v_id,v_sku,'Prueba temporal archivo',22,true,true,100,1);
  insert into public.products(id,sku,name,current_stock,active,publish_online,sale_price,sale_to_base_factor)
  values(v_combo_id,v_combo_sku,'Prueba temporal combo',0,true,false,100,1);
  insert into public.stayclean_combo_components(combo_sku,component_sku,quantity) values(v_combo_sku,v_sku,1);
  v_blocked:=false;
  begin
   perform public.stayclean_staff_set_product_active(v_id,false);
  exception when raise_exception then v_blocked:=true;
  end;
  if not v_blocked then raise exception 'Falló protección promoción activa'; end if;
  perform public.stayclean_staff_set_product_active(v_combo_id,false);
  v_result:=public.stayclean_staff_set_product_active(v_id,false);
  if (v_result->>'active')::boolean is distinct from false or (v_result->>'publish_online')::boolean is distinct from false or (v_result->>'current_stock')::numeric is distinct from 22 then raise exception 'Falló baja reversible'; end if;
  if exists(select 1 from public.stayclean_public_catalog() where id=v_id) then raise exception 'El producto sigue publicado'; end if;
  if exists(select 1 from public.inventory_movements where product_id=v_id) then raise exception 'Se escribió movimiento de stock'; end if;
  if not exists(select 1 from public.audit_log where reference_id=v_id and action='ARCHIVAR_PRODUCTO') then raise exception 'Falta registro de auditoría'; end if;
  v_blocked:=false;
  begin
   perform public.stayclean_staff_set_product_active(v_combo_id,true);
  exception when raise_exception then v_blocked:=true;
  end;
  if not v_blocked then raise exception 'Falló protección de reactivación de promoción'; end if;
  v_result:=public.stayclean_staff_set_product_active(v_id,true);
  if (v_result->>'active')::boolean is distinct from true or (v_result->>'publish_online')::boolean is distinct from false or (v_result->>'current_stock')::numeric is distinct from 22 then raise exception 'Falló reactivación'; end if;
  perform public.stayclean_staff_set_product_active(v_combo_id,true);
  raise exception using errcode='ZX001',message='Rollback de pruebas';
 exception when sqlstate 'ZX001' then null;
 end;
 if exists(select 1 from public.products where id in (v_id,v_combo_id)) then raise exception 'Falló rollback'; end if;
end
$test$;