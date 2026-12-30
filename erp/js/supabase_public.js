// Clave publicable (NO service_role). Las reglas de acceso se aplican en Supabase.
export const STAYCLEAN_SUPABASE_URL = 'https://zesdbnbijoqjjmwhuttp.supabase.co';
export const STAYCLEAN_PUBLISHABLE_KEY = 'sb_publishable_2KBHXft_-XN5uXakphSaTw_0ANg9Oy3';

async function rpc(name, payload = {}) {
  const response = await fetch(`${STAYCLEAN_SUPABASE_URL}/rest/v1/rpc/${name}`, {
    method: 'POST',
    headers: { apikey: STAYCLEAN_PUBLISHABLE_KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify(payload)
  });
  const data = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(data.message || 'No se pudo comunicar con Supabase');
  return data;
}

export const staycleanPublicCatalog = () => rpc('stayclean_public_catalog');
export const staycleanPublicCatalogWithCategories = () => rpc('stayclean_public_catalog_with_categories');
export const staycleanPublicComboAromas = () => rpc('stayclean_public_combo_aromas');
export const staycleanPublicAromaStock = () => rpc('stayclean_public_aroma_stock');
export const staycleanPublicCatalogAromas = () => rpc('stayclean_public_catalog_aromas');
export const staycleanCreateOrder = order => rpc('create_web_order_with_stock_deduction', { p_order: order });

export const staycleanStaffOrders = async (token) => {
 if (!token) throw Error('Se requiere sesión de personal autorizado');
 const response=await fetch(STAYCLEAN_SUPABASE_URL+'/rest/v1/rpc/stayclean_staff_orders',{method:'POST',headers:{apikey:STAYCLEAN_PUBLISHABLE_KEY,Authorization:'Bearer '+token,'Content-Type':'application/json'},body:'{}'});
 const data=await response.json();if(!response.ok)throw Error(data.message||'Acceso no autorizado');return data;
};

const AUTH_KEY='stayclean_customer_auth_v1';
export const staycleanAuthSession=()=>{try{return JSON.parse(localStorage.getItem(AUTH_KEY)||'null')}catch{return null}};
const authFetch=async(path,body,token,method='POST')=>{const r=await fetch(STAYCLEAN_SUPABASE_URL+path,{method,headers:{apikey:STAYCLEAN_PUBLISHABLE_KEY,'Content-Type':'application/json',...(token?{Authorization:'Bearer '+token}:{})},body:JSON.stringify(body)});const x=await r.json().catch(()=>({}));if(!r.ok){const e=Error(x.msg||x.error_description||x.message||'Error de autenticación');e.code=x.error_code||x.code||x.error;throw e;}return x};
// The published shop is a GitHub Pages project, not the owner site's root.
export const staycleanAuthRedirect = () => new URL('../../tienda/', import.meta.url).href;
const authRedirectPath = path => path + '?' + new URLSearchParams({redirect_to: staycleanAuthRedirect()});
export const staycleanAuthSignUp=async(email,password)=>{
  const s=await authFetch(authRedirectPath('/auth/v1/signup'),{email,password});
  if(s?.access_token && s?.refresh_token) localStorage.setItem(AUTH_KEY,JSON.stringify(s));
  return s;
};
export const staycleanAuthResend = email => authFetch(authRedirectPath('/auth/v1/resend'), { email, type: 'signup' });
export const staycleanAuthSignIn=async(email,password)=>{const s=await authFetch('/auth/v1/token?grant_type=password',{email,password});localStorage.setItem(AUTH_KEY,JSON.stringify(s));return s};
export const staycleanAuthSignOut=async()=>{const s=staycleanAuthSession();if(s?.access_token)await authFetch('/auth/v1/logout',{},s.access_token).catch(()=>{});localStorage.removeItem(AUTH_KEY)};
export const staycleanAuthReset = (email, redirectTo) => authFetch(
  '/auth/v1/recover?' + new URLSearchParams({ redirect_to: redirectTo }),
  { email }
);
export const staycleanAuthUpdatePassword = (password, recoveryToken) =>
  authFetch('/auth/v1/user', { password }, recoveryToken, 'PUT');
export const staycleanAuthToken=async()=>{let s=staycleanAuthSession();if(!s?.access_token)return null;if(s.expires_at&&s.expires_at<Date.now()/1000+90){try{s=await authFetch('/auth/v1/token?grant_type=refresh_token',{refresh_token:s.refresh_token});localStorage.setItem(AUTH_KEY,JSON.stringify(s))}catch{localStorage.removeItem(AUTH_KEY);return null}}return s.access_token};
export const staycleanCustomerRpc=async(name,payload={})=>{const token=await staycleanAuthToken();if(!token)throw Error('Iniciá sesión con tu cuenta');const r=await fetch(STAYCLEAN_SUPABASE_URL+'/rest/v1/rpc/'+name,{method:'POST',headers:{apikey:STAYCLEAN_PUBLISHABLE_KEY,Authorization:'Bearer '+token,'Content-Type':'application/json'},body:JSON.stringify(payload)});const x=await r.json().catch(()=>({}));if(!r.ok)throw Error(x.message||'No se pudo completar la operación');return x};
export const staycleanCustomerProfile=profile=>staycleanCustomerRpc('stayclean_customer_profile',{p_profile:profile??null});
export const staycleanCustomerOrders=()=>staycleanCustomerRpc('stayclean_customer_orders');
export const staycleanAuthenticatedOrder=order=>staycleanCustomerRpc('create_web_order_with_stock_deduction',{p_order:order});

export const staycleanUploadPurchaseDocument=async(file,path)=>{
 const token=sessionStorage.getItem('stayclean_staff_access_token');
 if(!token)throw Error('Iniciá sesión como personal autorizado');
 const safe=String(path).replace(/[^a-zA-Z0-9_./-]/g,'_');
 const r=await fetch(STAYCLEAN_SUPABASE_URL+'/storage/v1/object/stayclean-purchase-documents/'+safe,{method:'POST',headers:{apikey:STAYCLEAN_PUBLISHABLE_KEY,Authorization:'Bearer '+token,'Content-Type':file.type||'application/octet-stream','x-upsert':'false'},body:file});
 const x=await r.json().catch(()=>({}));
 if(!r.ok)throw Error(x.message||'No se pudo guardar el comprobante original');
 return safe;
};
export const staycleanPurchaseDocumentUrl=async(path)=>{
 const token=sessionStorage.getItem('stayclean_staff_access_token');
 if(!token)throw Error('Iniciá sesión como personal autorizado');
 const r=await fetch(STAYCLEAN_SUPABASE_URL+'/storage/v1/object/sign/stayclean-purchase-documents/'+path,{method:'POST',headers:{apikey:STAYCLEAN_PUBLISHABLE_KEY,Authorization:'Bearer '+token,'Content-Type':'application/json'},body:JSON.stringify({expiresIn:300})});
 const x=await r.json();if(!r.ok)throw Error(x.message||'No se pudo abrir el documento');
 return STAYCLEAN_SUPABASE_URL+'/storage/v1'+x.signedURL;
};


