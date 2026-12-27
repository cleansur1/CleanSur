import { Formatter } from '../models.js';
import { downloadSaleReceipt } from '../order_remito.js?v=receipt-1';
import { paymentLabel, escapeHtml as esc } from '../customer_sales.js?v=1';
import { salesDialog } from './sales_dialog.js?v=store-account-1';

export function showSaleReceipt(row) {
  const detail = document.createElement('div');
  const items = Array.isArray(row.items) ? row.items : [];
  const status = paymentLabel(row);
  detail.innerHTML = `<div class="rounded-lg bg-sky-50 p-3"><strong>CleanSur · ${esc(row.number)}</strong>
    <p>${esc(row.customer)} · ${esc(row.sale_date || row.created_at || '')}</p>
    <p>Estado de pago: <strong>${esc(status)}</strong></p>
    <p>Medio de pago: ${esc(row.payment_method || 'Sin medio de cobro')}</p>
    ${row.paid_on ? '<p>Fecha de cobro: '+esc(row.paid_on)+'</p>' : ''}
    ${row.payment_revision===0 && status==='Pendiente de pago' ? '<p>Estado histórico a verificar.</p>' : ''}</div>
    <ul class="my-3 divide-y border-y">${items.map(item => `<li class="py-2 flex justify-between gap-2">
      <span>${esc(item.quantity)} × ${esc(item.product_name || item.name || item.product_id)} ${esc(item.unit_name || '')} ${esc(item.aroma || '')}
      ${item.unit_price == null ? '' : '<br><span class="text-xs">'+Formatter.money(Number(item.unit_price))+' por unidad</span>'}</span>
      <strong>${item.subtotal == null ? '—' : Formatter.money(Number(item.subtotal))}</strong></li>`).join('')}</ul>
    <p class="text-right text-lg font-bold">${row.is_sale && row.status==='COMPLETADA' && status==='Pendiente de pago'?'Saldo pendiente':'Total'}: ${Formatter.money(Number(row.total))}</p>
    ${row.fiscal_reference ? '<p>Referencia ARCA: '+esc(row.fiscal_reference)+'</p>' : ''}
    <p class="text-xs text-slate-500">Comprobante comercial no fiscal.</p>
    <button type="button" data-receipt-download class="w-full rounded-lg bg-[#0E3A6B] px-4 py-3 font-bold text-white">Descargar comprobante membretado (PDF)</button>
    <p role="status" class="text-xs"></p>`;
  const button=detail.querySelector('[data-receipt-download]');
  button.onclick=async()=>{
    button.disabled=true;
    const feedback=detail.querySelector('[role=status]');
    feedback.textContent='Generando PDF…';
    try { await downloadSaleReceipt(row,status); feedback.textContent='PDF generado. Podés compartirlo con el cliente.'; }
    catch(error){feedback.textContent=error.message || 'No se pudo generar el PDF.';}
    finally{button.disabled=false;}
  };
  return salesDialog('Comprobante '+row.number, detail);
}
