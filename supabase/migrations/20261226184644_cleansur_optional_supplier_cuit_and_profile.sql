create or replace function public.stayclean_staff_register_supplier(p_supplier jsonb)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
 v_name text;
 v_cuit text;
 v_raw_cuit text;
 v_id text;
 v_row public.suppliers%rowtype;
 v_count integer;
begin
 if auth.uid() is null or not public.stayclean_is_staff() then
  raise exception 'No autorizado' using errcode='42501';
 end if;
 if jsonb_typeof(p_supplier) is distinct from 'object' then raise exception 'Proveedor inválido'; end if;
 v_name:=btrim(coalesce(p_supplier->>'name',''));
 v_raw_cuit:=btrim(coalesce(p_supplier->>'cuit',''));
 v_cuit:=regexp_replace(v_raw_cuit,'[^0-9]','','g');
 v_id:=nullif(btrim(p_supplier->>'id'),'');
 if length(v_name) not between 1 and 200 then raise exception 'Ingresá el nombre del proveedor'; end if;
 if v_raw_cuit<>'' and (length(v_cuit)<>11 or v_raw_cuit !~ '^[0-9[:space:]-]+$') then
  raise exception 'El CUIT debe tener 11 dígitos o quedar vacío';
 end if;
 -- Serializa altas y edición, también con el alta desde productos.
 lock table public.suppliers in share row exclusive mode;
 if v_id is not null then
  select * into v_row from public.suppliers where id=v_id;
  if not found then raise exception 'Proveedor inexistente'; end if;
  if exists (select 1 from public.suppliers s where s.id<>v_id and
     (lower(regexp_replace(btrim(s.name),'[[:space:]]+',' ','g'))=lower(regexp_replace(v_name,'[[:space:]]+',' ','g'))
       or (v_cuit<>'' and regexp_replace(coalesce(s.cuit,''),'[^0-9]','','g')=v_cuit)))
  then raise exception 'Ya existe otro proveedor con ese nombre o CUIT'; end if;
  update public.suppliers set
   name=v_name,
   cuit=case when p_supplier ? 'cuit' then nullif(v_cuit,'') else cuit end,
   address=case when p_supplier ? 'address' then nullif(btrim(p_supplier->>'address'),'') else address end,
   city=case when p_supplier ? 'city' then nullif(btrim(p_supplier->>'city'),'') else city end,
   phone=case when p_supplier ? 'phone' then nullif(btrim(p_supplier->>'phone'),'') else phone end,
   email=case when p_supplier ? 'email' then nullif(btrim(p_supplier->>'email'),'') else email end,
   commercial_name=case when p_supplier ? 'commercial_name' then nullif(btrim(p_supplier->>'commercial_name'),'') else commercial_name end,
   contact_person=case when p_supplier ? 'contact_person' then nullif(btrim(p_supplier->>'contact_person'),'') else contact_person end,
   payment_condition=case when p_supplier ? 'payment_condition' then nullif(btrim(p_supplier->>'payment_condition'),'') else payment_condition end,
   notes=case when p_supplier ? 'notes' then nullif(btrim(p_supplier->>'notes'),'') else notes end,
   updated_at=now()
  where id=v_id returning * into v_row;
  return to_jsonb(v_row)||jsonb_build_object('existing',true);
 end if;
 select count(*) into v_count from public.suppliers s where
   lower(regexp_replace(btrim(s.name),'[[:space:]]+',' ','g'))=lower(regexp_replace(v_name,'[[:space:]]+',' ','g'))
   or (v_cuit<>'' and regexp_replace(coalesce(s.cuit,''),'[^0-9]','','g')=v_cuit);
 if v_count>1 then raise exception 'Hay varios proveedores coincidentes. Seleccioná el proveedor existente'; end if;
 select * into v_row from public.suppliers s where
   lower(regexp_replace(btrim(s.name),'[[:space:]]+',' ','g'))=lower(regexp_replace(v_name,'[[:space:]]+',' ','g'))
   or (v_cuit<>'' and regexp_replace(coalesce(s.cuit,''),'[^0-9]','','g')=v_cuit);
 if found then
  if v_cuit<>'' and regexp_replace(coalesce(v_row.cuit,''),'[^0-9]','','g') not in ('',v_cuit) then
   raise exception 'Ya existe un proveedor con ese nombre y otro CUIT';
  end if;
  if v_row.active is not true then raise exception 'El proveedor existente está inactivo'; end if;
  return to_jsonb(v_row)||jsonb_build_object('existing',true);
 end if;
 insert into public.suppliers(id,name,cuit,address,city,phone,email,active,created_at,updated_at)
 values(gen_random_uuid()::text,v_name,nullif(v_cuit,''),nullif(btrim(p_supplier->>'address'),''),
   nullif(btrim(p_supplier->>'city'),''),nullif(btrim(p_supplier->>'phone'),''),nullif(btrim(p_supplier->>'email'),''),true,now(),now())
 returning * into v_row;
 return to_jsonb(v_row)||jsonb_build_object('existing',false);
end
$function$;

revoke all on function public.stayclean_staff_register_supplier(jsonb) from public, anon;
grant execute on function public.stayclean_staff_register_supplier(jsonb) to authenticated, service_role;