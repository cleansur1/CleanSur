create or replace function public.stayclean_staff_edit_sale_aroma(
 p_number text, p_line_index integer default null, p_component_index integer default null,
 p_expected_items jsonb default null, p_new_aroma text default null
) returns jsonb language plpgsql security definer set search_path to '' as $$
declare
 s public.sales%rowtype; o public.orders%rowtype; item jsonb; line jsonb; ol jsonb;
 path text[]; options jsonb; choice text; old_aroma text; pid text; pname text;
 revised jsonb; order_revised jsonb; parent_name text; label text; suffix text;
begin
 if auth.uid() is null or not public.stayclean_is_staff() then raise exception 'Acceso no autorizado' using errcode='42501'; end if;
 select * into s from public.sales where sale_number=p_number for update;
 if not found or s.status is distinct from 'COMPLETADA' then raise exception 'Venta no disponible para editar'; end if;
 if s.arca_invoice_id is not null or exists(select 1 from public.arca_pending_invoices where sale_id=s.id) then raise exception 'La venta tiene una factura fiscal o una solicitud fiscal pendiente'; end if;
 select coalesce(jsonb_object_agg(product_id,labels),'{}'::jsonb) into options
 from (
  select product_id,jsonb_agg(aroma order by aroma) labels from (
   select product_id,min(aroma) aroma from (
    select v.product_id,btrim(v.variant_name) aroma from public.product_variants v where v.active and nullif(btrim(v.variant_name),'') is not null
    union all
    select i->>'product_id',btrim(a->>'name') from public.purchases p
     cross join lateral jsonb_array_elements(p.items) i
     cross join lateral jsonb_array_elements(case when jsonb_typeof(i->'aromas')='array' then i->'aromas' else '[]'::jsonb end) a
     where p.status in ('RECIBIDA','CONFIRMADA') and nullif(btrim(a->>'name'),'') is not null
       and not exists(select 1 from public.product_variants v where v.product_id=i->>'product_id' and v.active)
   ) src group by product_id,lower(aroma)
  ) dedup group by product_id
 ) grouped;
 if p_new_aroma is null then return jsonb_build_object('items',s.items,'options',options); end if;
 if s.items is distinct from p_expected_items then raise exception 'La venta cambió; volvé a abrirla'; end if;
 if p_line_index is null or p_line_index<0 or coalesce(p_component_index,0)<0 then raise exception 'Renglón inválido'; end if;
 line := s.items->p_line_index;
 path := array[p_line_index::text];
 if p_component_index is not null then path:=path||array['components',p_component_index::text]; end if;
 item:=s.items#>path;
 if item is null or (p_component_index is null and jsonb_typeof(line->'components')='array' and jsonb_array_length(line->'components')>0) then raise exception 'Artículo inválido'; end if;
 pid:=item->>'product_id'; old_aroma:=nullif(btrim(item->>'aroma'),'');
 select p.name into pname from public.products p where p.id=pid;
 select value into choice from jsonb_array_elements_text(coalesce(options->pid,'[]'::jsonb)) where lower(value)=lower(btrim(p_new_aroma)) limit 1;
 if choice is null then raise exception 'Aroma no válido para este producto'; end if;
 if lower(choice)=lower(old_aroma) then return jsonb_build_object('changed',false,'items',s.items); end if;
 -- Preserve price, quantity and payment; update only the aroma and display labels.
 item:=item||jsonb_build_object('aroma',choice);
 if p_component_index is null then
   label:=coalesce(item->>'product_name',pname);
   suffix:=' · '||old_aroma;
   if old_aroma is not null and lower(right(label,length(suffix)))=lower(suffix) then label:=left(label,length(label)-length(suffix)); end if;
   item:=item||jsonb_build_object('product_name',label||' · '||choice);
 end if;
 revised:=jsonb_set(s.items,path,item,false);
 if p_component_index is not null then
   parent_name:=coalesce(line->>'product_name','');
   suffix:=' · '||pname||': '||old_aroma;
   if old_aroma is not null and strpos(lower(parent_name),lower(suffix))>0 then
     label:=substring(parent_name from strpos(lower(parent_name),lower(suffix)) for length(suffix));
     parent_name:=replace(parent_name,label,' · '||pname||': '||choice);
   else
     -- Reconstruct the component summary from the actual component choices, including custom combos.
     select coalesce(p.name,split_part(parent_name,' · ',1)) into parent_name from public.products p where p.id=line->>'product_id';
     parent_name:=coalesce(parent_name,split_part(coalesce(line->>'product_name','Combo'),' · ',1));
     select parent_name||coalesce(' · '||string_agg(coalesce(c->>'product_name','Producto')||': '||(c->>'aroma'),' · ' order by ord),'')
       into parent_name from jsonb_array_elements(revised->p_line_index->'components') with ordinality x(c,ord) where nullif(c->>'aroma','') is not null;
   end if;
   revised:=jsonb_set(revised,array[p_line_index::text,'product_name'],to_jsonb(parent_name),true);
   if jsonb_typeof(line->'component_aromas')='object' and (select count(*) from jsonb_array_elements(line->'components') c where c->>'product_id'=pid)=1 then
     revised:=jsonb_set(revised,array[p_line_index::text,'component_aromas',pid],to_jsonb(choice),true);
   end if;
 end if;
 for o in select * from public.orders where converted_to_sale_number=s.sale_number for update loop
   if o.items is distinct from s.items then
     ol:=o.items#>path;
     if ol is null or ol->>'product_id' is distinct from pid or ol->>'quantity_base' is distinct from (s.items#>path)->>'quantity_base' or lower(coalesce(ol->>'aroma','')) is distinct from lower(coalesce(old_aroma,'')) then
       raise exception 'El pedido original difiere de la venta. Revisalo antes de editar.';
     end if;
     order_revised:=jsonb_set(o.items,path,ol||jsonb_build_object('aroma',choice),false);
     if p_component_index is null then
       order_revised:=jsonb_set(order_revised,path||array['product_name'],item->'product_name',true);
     else
       order_revised:=jsonb_set(order_revised,array[p_line_index::text,'product_name'],to_jsonb(parent_name),true);
       if jsonb_typeof(o.items->p_line_index->'component_aromas')='object' and (select count(*) from jsonb_array_elements(o.items->p_line_index->'components') c where c->>'product_id'=pid)=1 then
         order_revised:=jsonb_set(order_revised,array[p_line_index::text,'component_aromas',pid],to_jsonb(choice),true);
       end if;
     end if;
   else order_revised:=revised;
   end if;
   update public.orders set items=order_revised,updated_at=now() where id=o.id;
 end loop;
 update public.sales set items=revised where id=s.id;
 insert into public.audit_log(id,user_id,user_name,user_role,action,module,reference_id,details)
 values(gen_random_uuid()::text,auth.uid()::text,auth.uid()::text,'STAFF','EDITAR_AROMA_VENTA','VENTAS',s.id,
 jsonb_build_object('product_id',pid,'line_index',p_line_index,'component_index',p_component_index,'previous_aroma',old_aroma,'new_aroma',choice,'quantity_base',item->'quantity_base')::text);
 return jsonb_build_object('changed',true,'items',revised);
end; $$;
revoke all on function public.stayclean_staff_edit_sale_aroma(text,integer,integer,jsonb,text) from public,anon,authenticated;
grant execute on function public.stayclean_staff_edit_sale_aroma(text,integer,integer,jsonb,text) to authenticated;