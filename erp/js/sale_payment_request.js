// Payment changes use the database's optimistic revision check. A retry can never record
// the same revision twice. Confirm the persisted result after a lost response.
export async function saveSalePayment(payload, {url,key,getToken,refresh,restore,fetcher=fetch}) {
  await refresh();
  const headers=()=> {
    const token=getToken();
    if(!token) throw Error('Sesión vencida. Volvé a ingresar al ERP antes de guardar.');
    return {apikey:key,Authorization:'Bearer '+token,'Content-Type':'application/json'};
  };
  const post=async()=> {
    const authorization=headers();
    let response;
    try {
      response=await fetcher(url+'/rest/v1/rpc/cleansur_edit_sale_payment',{
        method:'POST',headers:authorization,body:JSON.stringify(payload)
      });
    } catch(error){return {network:true};}
    const data=await response.json().catch(()=>null);
    if(response.ok&&data?.success===true)return {success:true};
    if(response.ok&&!data)return {network:true};
    return {status:response.status,message:data?.message||'El servidor no confirmó el guardado ('+response.status+').'};
  };
  const inspect=async()=> {
    try {
      const query=new URLSearchParams({select:'payment_revision,payment_status,payment_method,paid_on,customer_id',sale_number:'eq.'+payload.p_number,limit:'1'});
      const response=await fetcher(url+'/rest/v1/sales?'+query,{headers:headers(),cache:'no-store'});
      if(!response.ok)return 'unknown';
      const rows=await response.json();
      const row=rows[0];
      if(!row)return 'unknown';
      if(row.payment_revision===payload.p_expected_revision && row.payment_status===payload.p_expected_status)return 'unchanged';
      // An advanced revision with matching values still does not identify who made
      // the update. Report it as verified state, not a second recorded collection.
      if(row.payment_revision===payload.p_expected_revision+1&&row.payment_status===payload.p_status&&
        (row.payment_method||null)===(payload.p_method||null)&&(row.paid_on||null)===(payload.p_paid_on||null)&&
        (!payload.p_customer_id||row.customer_id===payload.p_customer_id))return 'saved';
      return 'changed';
    }catch{return 'unknown';}
  };
  let result=await post();
  if(result.status===401){
    await restore();
    if(!getToken())throw Error('Sesión vencida. Volvé a ingresar al ERP antes de guardar.');
    result=await post();
  }
  if(result.success)return {success:true};
  if(!result.network)throw Error(result.message);
  let state=await inspect();
  if(state==='saved')return {success:true,reconciled:true};
  if(state==='changed')throw Error('La venta cambió mientras se guardaba. Actualizá el listado antes de continuar.');
  if(state==='unchanged'){
    result=await post();
    if(result.success)return {success:true};
    state=await inspect();
    if(state==='saved')return {success:true,reconciled:true};
    if(state==='changed')throw Error('La venta cambió mientras se guardaba. Actualizá el listado antes de continuar.');
    if(!result.network&&state==='unchanged')throw Error(result.message);
  }
  if(state==='unchanged')throw Error('No se pudo comunicar con Supabase. La venta sigue sin cambios; podés volver a intentar.');
  throw Error('Se perdió la conexión y no se pudo verificar el guardado. Recargá el historial antes de intentar nuevamente.');
}
