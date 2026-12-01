update public.products p set category_id = chosen.category_id
from (values
  ('2000107','cat-2'), ('2000091','cat-8'), ('2000116','cat-2'),
  ('10757','cat-2'), ('62550','cat-2'), ('2000099','cat-3'),
  ('OKEY-PLUS-3X50','cat-3'), ('PROMO-HOGAR','cat-2'),
  ('PROMO-LAVADERO','cat-8'), ('PROMO-PREMIUM','cat-2')
) chosen(sku, category_id)
where p.sku = chosen.sku and p.active is true and p.publish_online is true
  and p.category_id is distinct from chosen.category_id;

create function public.stayclean_public_catalog_with_categories()
returns table (
  id text, sku varchar, name varchar, brand text, description text,
  sale_unit text, presentation text, available_stock numeric,
  sale_price numeric, image_url text, category_id text
)
language sql stable security definer set search_path to ''
as $$
  select c.*, p.category_id
  from public.stayclean_public_catalog() c
  join public.products p on p.id = c.id
  order by c.name, c.id;
$$;
revoke execute on function public.stayclean_public_catalog_with_categories() from public;
grant execute on function public.stayclean_public_catalog_with_categories() to anon, authenticated, service_role;
