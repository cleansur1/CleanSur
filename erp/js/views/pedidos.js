import { arca } from './arca.js?v=transfer-accreditation-1';
// Módulo de Pedidos de Clientes para Limpieza Caviahue
// Estados: Nuevo, Preparando, Listo, Entregado. Conversión directa a Venta Facturada.

import { bindArchive, isCancelled } from './archive.js?v=2';
import { escapePresentation as escapeHtml } from '../presentations.js?v=1';
import { salesDialog } from './sales_dialog.js?v=store-account-1';
import { markOrderReviewed, orderAlertRequest } from '../order_alerts.js';
import { db } from '../db.js';
import { getAdminSession } from '../supabase_admin.js';
import { STAYCLEAN_SUPABASE_URL, STAYCLEAN_PUBLISHABLE_KEY } from '../supabase_public.js';
import { Formatter } from '../models.js';

export const PedidosView = {
  render(container) {
    const orders = db.getOrders().filter(order => !order.converted_to_sale_number && String(order.status).toUpperCase() !== 'ENTREGADO');

    container.innerHTML = `
      <div class="space-y-6 animate-fade-in">
        <div class="flex flex-col sm:flex-row sm:items-center justify-between gap-4 bg-white p-5 rounded-xl border border-slate-200 shadow-sm">
          <div>
            <h1 class="text-2xl font-bold text-slate-800 tracking-tight">Gestión de Pedidos & Preparación</h1>
            <p class="text-xs text-slate-500">Recepción de pedidos de hoteles, aparts y restaurantes antes de la facturación y despacho.</p>
          </div>
        </div>

        <!-- Tabla de Pedidos -->
        <div class="bg-white rounded-xl border border-slate-200 shadow-sm overflow-hidden">
          <div class="p-4 border-b border-slate-200 flex items-center justify-between">
            <h3 class="text-xs font-bold text-slate-700 uppercase tracking-wider">Listado de Pedidos</h3>
            <span class="text-xs text-slate-500">${orders.length} registrados</span>
          </div>
          <div class="overflow-x-auto">
            <table class="w-full text-left text-xs">
              <thead class="bg-slate-50 font-semibold text-slate-600">
                <tr>
                  <th class="py-3 px-4">N° Pedido</th>
                  <th class="py-3 px-4">Fecha</th>
                  <th class="py-3 px-4">Cliente</th>
                  <th class="py-3 px-4">Estado</th>
                  <th class="py-3 px-4">Forma Pago Prevista</th>
                  <th class="py-3 px-4 text-right">Total Estimado</th>
                  <th class="py-3 px-4 text-center">Acciones</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-100">
                ${orders.map(o => {
                  const cancelled = isCancelled(o.status);
                  let badge = 'bg-blue-100 text-blue-800';
                  if (o.status === 'Preparando') badge = 'bg-amber-100 text-amber-800';
                  if (o.status === 'Listo') badge = 'bg-indigo-100 text-indigo-800';
                  if (o.status === 'Entregado') badge = 'bg-emerald-100 text-emerald-800';
                  if (cancelled) badge = 'bg-rose-100 text-rose-800';

                  return `
                    <tr data-archive-row ${cancelled ? `data-archive-id="${escapeHtml(o.id)}"` : ''} class="hover:bg-slate-50 transition">
                      <td class="py-3 px-4 font-mono font-bold text-slate-800">${escapeHtml(o.order_number)}</td>
                      <td class="py-3 px-4 text-slate-600">${Formatter.date(o.date)}</td>
                      <td class="py-3 px-4 font-bold text-slate-900">${escapeHtml(o.customer_name)}</td>
                      <td class="py-3 px-4">
                        <span class="inline-flex px-2.5 py-0.5 rounded-full text-[10px] font-bold ${badge}">
                          ${escapeHtml(o.status)}
                        </span>
                      </td>
                      <td data-preparation-method class="py-3 px-4 text-slate-600">${escapeHtml(o.payment_method)}</td>
                      <td class="py-3 px-4 text-right font-bold text-slate-900">${Formatter.money(o.total)}</td>
                      <td data-archive-actions class="py-3 px-4 text-center space-x-2">
                        ${!cancelled && String(o.status).toUpperCase() !== 'ENTREGADO' && !o.converted_to_sale_number ? `
                          <button onclick="window.pedidosModule.convertOrder('${o.id}', this)" class="px-2.5 py-1 bg-emerald-600 hover:bg-emerald-700 text-white rounded text-[11px] font-bold shadow-sm">
                            Ver y confirmar entrega
                          </button>
                          ${window.app.centralReadOnly && ['','PENDING','PENDIENTE','UNPAID','REJECTED','RECHAZADO'].includes(String(o.payment_status || '').toUpperCase()) ? `<button onclick="window.pedidosModule.cancelOrder('${o.id}', this)" title="Eliminar pedido" aria-label="Eliminar pedido" class="inline-flex p-2 text-rose-700 hover:bg-rose-100 rounded"><i data-lucide="trash-2" class="w-4 h-4"></i></button>` : ''}
                        ` : `
                          <span class="text-slate-400 text-[10px]">${escapeHtml(o.converted_to_sale_number || o.status)}</span>
                        `}
                      </td>
                    </tr>
                  `;
                }).join('')}
              </tbody>
            </table>
          </div>
        </div>
      </div>
    `;

    bindArchive(container, 'preparation-orders');
    if (window.lucide) window.lucide.createIcons();
  }
};

window.pedidosModule = {
  async cancelOrder(orderId, button) {
    if (!await salesDialog('Eliminar pedido', '¿Anular este pedido y reintegrar el stock descontado? Se conservará el historial.', 'Eliminar pedido')) return;
    button.disabled = true;
    try {
      const token = getAdminSession()?.access_token;
      if (!token) throw Error('Volvé a iniciar sesión en CleanSur.');
      const response = await fetch(STAYCLEAN_SUPABASE_URL + '/rest/v1/rpc/stayclean_staff_cancel_preparation', {
        method: 'POST',
        headers: { apikey: STAYCLEAN_PUBLISHABLE_KEY, Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
        body: JSON.stringify({ p_order_id: orderId })
      });
      const result = await response.json();
      if (!response.ok) throw Error(result.message || 'No se pudo eliminar el pedido.');
      db.centralSetTable('orders', db.getOrders().map(o => o.id === orderId ? {...o, status:'CANCELADO', stock_restored:true} : o));
      window.app.showNotification('Pedido anulado', 'success');
      window.app.navigate('ventas', {action:'prepare'});
    } catch(error) {
      await salesDialog('No se pudo eliminar el pedido', error.message);
    } finally { button.disabled = false; }
  },
  async convertOrder(orderId, button) {
    const central = window.app.centralReadOnly;
    if (button.disabled) return;
    const order = db.getOrders().find(row => row.id === orderId);
    if (!order) return;
    const items = Array.isArray(order.items) ? order.items : [];
    const detail = document.createElement('div');
    detail.className = 'space-y-3';
    const address = [order.delivery_address, order.delivery_city].filter(Boolean).join(', ');
    detail.innerHTML = `
      <p class="font-semibold">${escapeHtml(order.customer_name)}</p>
      ${address ? `<p>${escapeHtml(address)}</p>` : ''}
      <p data-current-payment>${escapeHtml(order.payment_method || 'Pago a coordinar')} · ${escapeHtml(order.payment_status || order.status)}</p>
      <ul class="space-y-2 border-y py-3">${items.map(item =>
        `<li class="flex justify-between gap-2"><span>${escapeHtml(item.quantity)} × ${escapeHtml(item.product_name || item.name || '')} ${escapeHtml(item.unit_name || '')}</span><span>${item.subtotal == null ? '' : Formatter.money(Number(item.subtotal))}</span></li>`).join('')}</ul>
      <p class="text-right font-bold">Total ${Formatter.money(Number(order.total))}</p>
      <p class="text-xs text-slate-600">Confirmá cuando hayas entregado el pedido. Se registrará como venta.</p>`;
    if (central && !order.mercadopago_order_id && (!order.payment_status || order.payment_status === 'PENDIENTE')) {
      const section = document.createElement('div');
      section.className = 'space-y-2 rounded-lg border p-3';
      section.innerHTML = '<label class="block font-semibold">Medio de pago <select class="block w-full rounded border p-2"></select></label>'
        + '<button type="button" data-preparation-payment class="rounded border px-3 py-2">Guardar medio de pago</button><p role="status"></p>';
      const select = section.querySelector('select');
      for (const method of ['Efectivo contra entrega', 'Transferencia Bancaria', 'Cuenta Corriente', 'Mercado Pago']) {
        select.add(new Option(method, method));
      }
      select.value = order.payment_method;
      const save = section.querySelector('button');
      const status = section.querySelector('[role="status"]');
      save.onclick = async () => {
        if (!select.value || save.disabled) return;
        const dialog = detail.closest('dialog');
        const confirm = dialog.querySelector('[value="accept"]');
        const method = select.value;
        save.disabled = confirm.disabled = true;
        try {
          await orderAlertRequest('rpc/stayclean_staff_manage_history', {
            p_number: order.order_number, p_action: 'edit', p_method: method
          });
          db.centralSetTable('orders', db.getOrders().map(row => row.id === orderId
            ? { ...row, payment_method: method } : row));
          detail.querySelector('[data-current-payment]').textContent = method + ' · ' + (order.payment_status || order.status);
          const tablePayment = button.closest('tr')?.querySelector('[data-preparation-method]');
          if (tablePayment) tablePayment.textContent = method;
          status.textContent = 'Medio de pago guardado.';
        } catch (error) { status.textContent = error.message; }
        finally { save.disabled = confirm.disabled = false; }
      };
      detail.append(section);
    }
    button.disabled = true;
    const confirmation = salesDialog('Pedido ' + order.order_number, detail, 'Confirmar entrega');
    if (central) markOrderReviewed(order.order_number).catch(console.warn);
    if (!await confirmation) { button.disabled = false; return; }
    try {
      let sale;
      if (central) {
        const token = getAdminSession()?.access_token;
        if (!token) throw Error('Volvé a iniciar sesión en CleanSur.');
        const response = await fetch(STAYCLEAN_SUPABASE_URL + '/rest/v1/rpc/stayclean_staff_convert_order', {
          method: 'POST',
          headers: { apikey: STAYCLEAN_PUBLISHABLE_KEY, Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
          body: JSON.stringify({ p_order_id: orderId })
        });
        sale = await response.json();
        if (!response.ok) throw Error(sale.message || 'No se pudo convertir el pedido.');
        db.centralSetTable('orders', db.getOrders().map(order => order.id === orderId
          ? { ...order, status: 'ENTREGADO', converted_to_sale_number: sale.sale_number } : order));
      } else {
        sale = db.convertOrderToSale(orderId);
      }
      window.app.showNotification('Venta ' + sale.sale_number + ' registrada', 'success');
      if (central && order.payment_method === 'Transferencia Bancaria') {
        try {
          const fiscal = await arca('transfer_invoice', { orderId });
          if (fiscal.state === 'invoiced') window.app.showNotification('Factura C autorizada.', 'success');
          else if (fiscal.state === 'pending') window.app.showNotification(
            'Factura pendiente. Revisala en Facturación ARCA.', 'info');
        } catch {
          window.app.showNotification('Revisá la facturación de la transferencia en Facturación ARCA.', 'info');
        }
      }
      window.app.navigate('ventas');
    } catch (error) {
      await salesDialog('No se pudo convertir el pedido', error.message);
    } finally {
      button.disabled = false;
    }
  }
};
