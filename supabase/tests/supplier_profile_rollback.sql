do $test$
declare
 v_staff uuid;
 v_name text:='Proveedor prueba rollback '||gen_random_uuid()::text;
 v_new jsonb; v_duplicate jsonb; v_edit jsonb; v_other jsonb;
 v_cuit text;
 v_blocked boolean:=false;
begin
 select user_id into v_staff from public.staff_access where active limit 1;
 if v_staff is null then raise exception 'No hay personal activo para verificar'; end if;
 perform set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
 begin
   perform public.stayclean_staff_register_supplier(jsonb_build_object('name',v_name));
 exception when insufficient_privilege then v_blocked:=true;
 end;
 if not v_blocked then raise exception 'Falló control de acceso'; end if;
 perform set_config('request.jwt.claim.sub',v_staff::text,true);
 loop
   v_cuit:=lpad((floor(random()*99999999999)::bigint)::text,11,'0');
   exit when not exists(select 1 from public.suppliers where regexp_replace(coalesce(cuit,''),'[^0-9]','','g')=v_cuit);
 end loop;
 begin
   v_new:=public.stayclean_staff_register_supplier(jsonb_build_object('name',v_name,'cuit',''));
   if v_new->>'id' is null or v_new->>'cuit' is not null or (v_new->>'existing')::boolean then raise exception 'Falló alta sin CUIT'; end if;
   v_duplicate:=public.stayclean_staff_register_supplier(jsonb_build_object('name',upper(v_name),'cuit',''));
   if v_duplicate->>'id' is distinct from v_new->>'id' or not (v_duplicate->>'existing')::boolean then raise exception 'Falló deduplicación'; end if;
   v_edit:=public.stayclean_staff_register_supplier(jsonb_build_object('id',v_new->>'id','name',v_name||' actualizado','cuit',v_cuit,'phone','123'));
   if v_edit->>'id' is distinct from v_new->>'id' or v_edit->>'cuit' is distinct from v_cuit or v_edit->>'phone' is distinct from '123' then raise exception 'Falló edición'; end if;
   v_other:=public.stayclean_staff_register_supplier(jsonb_build_object('name',v_name||' segundo'));
   v_blocked:=false;
   begin
     perform public.stayclean_staff_register_supplier(jsonb_build_object('id',v_other->>'id','name',v_other->>'name','cuit',v_cuit));
   exception when raise_exception then v_blocked:=true;
   end;
   if not v_blocked then raise exception 'Falló protección de CUIT repetido'; end if;
   v_edit:=public.stayclean_staff_register_supplier(jsonb_build_object('id',v_new->>'id','name',v_name||' actualizado','cuit',''));
   if v_edit->>'cuit' is not null then raise exception 'Falló quitar CUIT'; end if;
   raise exception using errcode='ZX001',message='Rollback de pruebas';
 exception when sqlstate 'ZX001' then null;
 end;
 if exists(select 1 from public.suppliers where name like v_name||'%') then raise exception 'Falló rollback'; end if;
end
$test$;