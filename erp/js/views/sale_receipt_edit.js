import { Formatter } from '../models.js';
import { escapeHtml as esc } from '../customer_sales.js?v=receipt-edit-1';
import { loadComboAromaOptions,loadAromaStock,isTrackedAroma,directAromaRequirement,comboRequirements,comboAromaFields,readComboSelection } from '../combo_aromas.js?v=aroma-stock-1';
import { salesDialog } from './sales_dialog.js?v=store-account-1';

const money=n=>Formatter.money(Number(n));
export async function editSaleReceipt(row, products, connection){
  const body=document.createElement('div');
  const items=Array.isArray(row.items)?row.items:[];
  const keep=new Set(items.map((_,i)=>i)), additions=[];
  const catalog=products.filter(p=>p.active!==false&&Number(p.sale_price)>0).sort((a,b)=>a.name.localeCompare(b.name,'es'));
  let quote=null,saved=false,working=false;
  const [combos,aromas]=await Promise.all([loadComboAromaOptions(),loadAromaStock()]);
  body.innerHTML='<p>Los renglones conservados mantienen sus precios originales. Los nuevos usan la lista vigente del cliente.</p>'+
    '<div data-lines></div><div class="rounded-lg border p-3 space-y-2"><label class="block">Agregar producto<select data-product class="w-full rounded-lg border p-2"><option value="">Seleccioná un artículo</option></select></label>'+
    '<label class="block">Cantidad<input data-qty type="number" min="1" max="10000" step="1" value="1" class="w-full rounded-lg border p-2"></label><div data-aromas></div>'+
    '<button type="button" data-add class="rounded border px-3 py-2 font-semibold text-sky-800">Agregar al comprobante</button></div>'+
    '<div data-summary class="rounded-lg bg-sky-50 p-3 space-y-1"></div><p data-feedback role="status" class="text-sm text-amber-800"></p>'+
    '<button type="button" data-preview class="rounded-lg border px-4 py-2 font-bold">Calcular diferencia</button> <button type="button" data-save disabled class="rounded-lg bg-[#0E3A6B] px-4 py-2 text-white font-bold disabled:opacity-40">Guardar cambios</button>';
  const el=s=>body.querySelector(s), list=el('[data-lines]'), select=el('[data-product]'), qty=el('[data-qty]'), fields=el('[data-aromas]'), message=el('[data-feedback]'), save=el('[data-save]');
  catalog.forEach(p=>select.add(new Option(p.name,p.id)));
  const invalidate=()=>{quote=null;save.disabled=true;el('[data-summary]').innerHTML='<p>Importe original: <strong>'+money(row.receipt_original_total??row.total)+'</strong></p><p>Calculá la diferencia antes de guardar.</p>';};
  const render=()=>{
    list.innerHTML='<p class="font-bold">Productos del comprobante</p>'+items.map((i,n)=>'<div class="py-2 border-b flex justify-between gap-2 '+(keep.has(n)?'':'opacity-50 line-through')+'"><span>'+esc(i.quantity)+' × '+esc(i.product_name||i.name||i.product_id)+' · '+money(i.subtotal)+'</span><button type="button" data-keep="'+n+'" class="border rounded px-2">'+(keep.has(n)?'Quitar':'Restaurar')+'</button></div>').join('')+
      additions.map((a,n)=>'<div class="py-2 border-b flex justify-between gap-2"><span>'+esc(a.quantity)+' × '+esc(a.label)+' · Precio a calcular</span><button type="button" data-remove="'+n+'" class="border rounded px-2">Quitar</button></div>').join('');
    list.querySelectorAll('[data-keep]').forEach(b=>b.onclick=()=>{const n=Number(b.dataset.keep);keep.has(n)?keep.delete(n):keep.add(n);render();invalidate();});
    list.querySelectorAll('[data-remove]').forEach(b=>b.onclick=()=>{additions.splice(Number(b.dataset.remove),1);render();invalidate();});
  };
  let requirements=[];
  select.onchange=()=>{
    fields.innerHTML='';requirements=[];
    const p=catalog.find(x=>x.id===select.value);if(!p)return;
    try{requirements=isTrackedAroma(p)?[directAromaRequirement(aromas,p)]:comboRequirements(combos,p.id);fields.innerHTML=comboAromaFields(requirements);}
    catch(e){message.textContent=e.message;select.value='';}
  };
  el('[data-add]').onclick=()=>{
    const p=catalog.find(x=>x.id===select.value),n=Number(qty.value);if(!p||!qty.reportValidity()||!Number.isInteger(n)||n<=0){message.textContent='Seleccioná un producto y una cantidad válida.';return;}
    const values=readComboSelection(fields);if(values===null)return;
    if(requirements.some(r=>r.stock&&Number(r.stock.get(values[r.id])||0)<n)){message.textContent='No hay suficiente stock de ese aroma.';return;}
    const direct=isTrackedAroma(p);
    additions.push({product_id:p.id,quantity:n,aroma:direct?values[p.id]:null,component_aromas:direct?{}:values,label:p.name+(Object.keys(values).length?' · '+Object.values(values).join(' / '):'')});
    select.value='';qty.value='1';fields.innerHTML='';requirements=[];message.textContent='';render();invalidate();
  };
  async function request(commit){
    const payload={p_number:row.number,p_expected_items:items,p_expected_revision:row.receipt_revision||0,p_expected_payment_revision:row.payment_revision,p_keep:[...keep].sort((a,b)=>a-b),p_add:additions.map(({label,...rest})=>rest),p_save:commit,p_expected_total:commit?quote.revised_total:null};
    const response=await fetch(connection.url+'/rest/v1/rpc/stayclean_staff_edit_receipt',{method:'POST',headers:{apikey:connection.key,Authorization:'Bearer '+connection.token,'Content-Type':'application/json'},body:JSON.stringify(payload)});
    const result=await response.json();if(!response.ok)throw Error(result.message||'No se pudo editar el comprobante');return result;
  }
  const lock=value=>{
    working=value;const dialog=body.closest('dialog');if(!dialog)return;
    dialog.querySelectorAll('button,select,input').forEach(b=>b.disabled=value);
    if(!value)save.disabled=!quote;
  };
  const summarize=q=>{
    const change=Number(q.revised_total)-Number(q.original_total),balance=Number(q.balance);
    el('[data-summary]').innerHTML='<p>Importe original: <strong>'+money(q.original_total)+'</strong></p>'+
      '<p>Nuevo total: <strong>'+money(q.revised_total)+'</strong></p><p>Diferencia respecto del original: <strong>'+money(change)+'</strong></p>'+
      '<p>Ya cobrado: <strong>'+money(q.paid_amount)+'</strong></p><p class="font-bold '+(balance>0?'text-orange-800':balance<0?'text-indigo-800':'text-emerald-800')+'">'+(balance>0?'El cliente debe '+money(balance):balance<0?'Hay que devolver al cliente '+money(-balance):'Sin saldo pendiente')+'</p>';
  };
  el('[data-preview]').onclick=async()=>{
    if(working)return;message.textContent='Calculando…';lock(true);
    try{quote=await request(false);summarize(quote);message.textContent='Revisá el total antes de guardar.';}
    catch(e){quote=null;message.textContent=e.message;}finally{lock(false);}
  };
  save.onclick=async()=>{
    if(working||!quote)return;lock(true);message.textContent='Guardando cambios…';
    try{await request(true);saved=true;body.closest('dialog')?.close('accept');}
    catch(e){message.textContent=e.message;quote=null;}finally{lock(false);}
  };
  render();invalidate();
  const opened=salesDialog('Editar productos · '+row.number,body);
  body.closest('dialog').addEventListener('cancel',e=>{if(working)e.preventDefault();});
  await opened;return saved;
}
