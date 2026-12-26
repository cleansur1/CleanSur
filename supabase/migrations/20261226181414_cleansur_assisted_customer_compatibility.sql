CREATE OR REPLACE FUNCTION public.stayclean_staff_assisted_create_customer_with_dni(p_name text, p_phone text, p_address text, p_city text, p_email text DEFAULT NULL::text, p_dni text DEFAULT NULL::text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 RETURN public.stayclean_staff_assisted_create_customer(p_name,p_phone,p_address,p_city,p_email,p_dni);
END;
$function$;

REVOKE EXECUTE ON FUNCTION public.stayclean_staff_assisted_create_customer(text,text,text,text,text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.stayclean_staff_assisted_create_customer(text,text,text,text,text,text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.stayclean_staff_assisted_create_customer_with_dni(text,text,text,text,text,text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.stayclean_staff_assisted_order(jsonb) FROM PUBLIC, anon;
