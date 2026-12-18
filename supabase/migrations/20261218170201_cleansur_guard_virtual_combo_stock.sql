CREATE OR REPLACE FUNCTION public.stayclean_guard_sealed_stock()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if new.current_stock is distinct from old.current_stock and new.current_stock<>0 and exists(select 1 from public.stayclean_combo_components where combo_sku=new.sku) then
  raise exception 'La promo tiene stock calculado: ajustá sus productos componentes';
 end if;
 if new.current_stock<old.current_stock and public.stayclean_loose_stock(new.id,new.current_stock)<0 then
  raise exception 'Stock suelto insuficiente. Registrá la apertura del embalaje antes de usar sus unidades';
 end if;
 return new;
end $function$;
