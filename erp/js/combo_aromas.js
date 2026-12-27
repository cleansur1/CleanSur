import { staycleanPublicComboAromas,staycleanPublicAromaStock } from './supabase_public.js?v=aroma-stock-1';
export const isTrackedAroma = p => ['2000086','2000107'].includes(p?.sku) || ['prod-1794400939366-4000','sys-7601-2000107'].includes(p?.id);
export async function loadAromaStock(){
  const rows=await staycleanPublicAromaStock();
  if(!Array.isArray(rows)) throw Error('No se pudo consultar el stock por aroma.');
  const byProduct=new Map();
  for(const row of rows){
    if(!byProduct.has(row.product_id))byProduct.set(row.product_id,new Map());
    byProduct.get(row.product_id).set(row.aroma,Number(row.available_stock));
  }
  return byProduct;
}
export function directAromaRequirement(stock,product){
  const amounts=stock.get(product.id)||new Map();
  if(!amounts.size)throw Error('No hay aromas habilitados para '+product.name);
  return {id:product.id,name:product.name,aromas:[...amounts.keys()],stock:amounts};
}
export const availableAroma=(requirement,aroma)=>requirement.stock?Number(requirement.stock.get(aroma)||0):Infinity;
export async function loadComboAromaOptions() {
  const [rows,stock]=await Promise.all([staycleanPublicComboAromas(),loadAromaStock()]);
  if(!Array.isArray(rows)) throw Error('No se pudieron consultar los aromas de los combos.');
  const result=new Map();
  for(const row of rows){
    if(!result.has(row.combo_id)) result.set(row.combo_id,new Map());
    const components=result.get(row.combo_id);
    if(!components.has(row.component_id)) components.set(row.component_id,{id:row.component_id,name:row.component_name,aromas:[],stock:stock.get(row.component_id)});
    const component=components.get(row.component_id);
    if(!component.aromas.includes(row.aroma)) component.aromas.push(row.aroma);
  }
  return result;
}
export const isCombo = p => p?.sale_unit==='combo' || /^PROMO-/i.test(p?.sku || '') || /^bundle-promo-/.test(p?.id || '');
export const comboRequirements=(options,id)=>[...(options.get(id)?.values() || [])];
export function validComboSelection(requirements,selected={},quantity=1){
  if(!selected || typeof selected!=='object' || Array.isArray(selected))return false;
  return Object.keys(selected).length===requirements.length && requirements.every(c=>c.aromas.includes(selected[c.id]) && availableAroma(c,selected[c.id])>=quantity);
}
export const selectionKey = selection => JSON.stringify(Object.entries(selection || {}).sort(([a],[b])=>a.localeCompare(b)));
export const selectionLabel=(requirements,selected={})=>requirements.map(c=>c.name+': '+selected[c.id]).join(' · ');
const esc=value=>String(value??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
export function comboAromaFields(requirements){
  return requirements.map(c=>`<label class="block text-sm font-semibold">${esc(c.name)} · Aroma<select data-combo-aroma="${esc(c.id)}" required class="block w-full rounded-lg border border-slate-300 bg-white p-2"><option value="">Seleccioná un aroma</option>${c.aromas.map(a=>`<option value="${esc(a)}" ${availableAroma(c,a)<=0?'disabled':''}>${esc(a)}${c.stock?(availableAroma(c,a)>0?' · '+availableAroma(c,a)+' disponibles':' · Agotado'):''}</option>`).join('')}</select></label>`).join('');
}
export function readComboSelection(container){
  const fields=[...container.querySelectorAll('[data-combo-aroma]')];
  if(fields.some(field=>!field.reportValidity()))return null;
  return Object.fromEntries(fields.map(field=>[field.dataset.comboAroma,field.value]));
}


