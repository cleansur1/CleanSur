import { loadAromaStock,isTrackedAroma } from '../combo_aromas.js?v=aroma-stock-1';
import { salesDialog } from './sales_dialog.js?v=store-account-1';
export function aromaLines(items, options) {
  const lines=[];
  for (const [i,line] of (items||[]).entries()) {
    const parts=Array.isArray(line.components)&&line.components.length ? line.components : [line];
    for(const [j,part] of parts.entries()) {
      const choices=options[part.product_id]||[];
      if(choices.length) lines.push({i,j:parts===line.components?j:null,part,choices});
    }
  }
  return lines;
}
export async function editSaleAroma(row,{url,key,token}) {
  const rpc=async payload=>{
    const response=await fetch(url+'/rest/v1/rpc/stayclean_staff_edit_sale_aroma',{
      method:'POST',headers:{apikey:key,Authorization:'Bearer '+token,'Content-Type':'application/json'},body:JSON.stringify(payload)
    });
    const result=await response.json();
    if(!response.ok)throw Error(result.message||'No se pudo actualizar el aroma.');
    return result;
  };
  const data=await rpc({p_number:row.number});
  const lines=aromaLines(data.items,data.options||{});
  const stock=await loadAromaStock();
  if(!lines.length){await salesDialog('Editar aromas','Esta venta no contiene productos con aromas registrados.');return false;}
  const form=document.createElement('div');
  form.className='space-y-3';
  const hint=document.createElement('p');
  hint.textContent='Se modifica el aroma de las unidades del renglón seleccionado. El importe, el cobro y la cantidad total no cambian.';
  form.append(hint);
  const label=document.createElement('label');label.className='block';label.textContent='Producto o componente del combo';
  const select=document.createElement('select');select.className='block w-full rounded-lg border p-2';select.required=true;label.append(select);form.append(label);
  lines.forEach(({part,i,j},index)=>select.add(new Option((j!==null?'Combo · ':'')+part.product_name+' · '+(part.quantity_base??part.quantity??1)+' unidad(es) · '+(part.aroma||'Sin aroma registrado'),String(index))));
  const newLabel=document.createElement('label');newLabel.className='block';newLabel.textContent='Nuevo aroma';
  const choice=document.createElement('select');choice.className='block w-full rounded-lg border p-2';choice.required=true;newLabel.append(choice);form.append(newLabel);
  const fill=()=>{
    const entry=lines[Number(select.value)];
    choice.replaceChildren(new Option('Elegí el nuevo aroma',''));
    for(const aroma of entry.choices) if(aroma.toLowerCase()!==String(entry.part.aroma||'').toLowerCase()){const qty=stock.get(entry.part.product_id)?.get(aroma);const option=new Option(qty==null?aroma:aroma+' · '+qty+' disponibles',aroma);if(isTrackedAroma({id:entry.part.product_id}) && (qty||0)<Number(entry.part.quantity_base??entry.part.quantity??1))option.disabled=true;choice.add(option);}
  };
  select.onchange=fill;fill();
  if(!await salesDialog('Editar aromas · '+row.number,form,'Guardar aroma'))return false;
  const entry=lines[Number(select.value)];
  if(!entry||!choice.value)return false;
  const result=await rpc({p_number:row.number,p_line_index:entry.i,p_component_index:entry.j,p_expected_items:data.items,p_new_aroma:choice.value});
  return result.changed===true;
}

