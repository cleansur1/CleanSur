import { getAdminSession, refreshAdminSession } from '../supabase_admin.js';
import { STAYCLEAN_SUPABASE_URL, STAYCLEAN_PUBLISHABLE_KEY } from '../supabase_public.js';
import { Formatter } from '../models.js';
import { salesDialog } from './sales_dialog.js';

async function call(path, { method = 'GET', body } = {}) {
  const token = getAdminSession()?.access_token;
  if (!token) throw new Error('Ingresá al ERP para consultar ARCA.');
  const response = await fetch(STAYCLEAN_SUPABASE_URL + path, {
    method,
    headers: {
      apikey: STAYCLEAN_PUBLISHABLE_KEY,
      Authorization: 'Bearer ' + token,
      'Content-Type': 'application/json'
    },
    body: body && JSON.stringify(body)
  });
  const payload = await response.json();
  if (!response.ok) throw new Error(payload.error || payload.message || 'No se pudo consultar la facturación.');
  return payload;
}

export const arca = (action, fields) => call('/functions/v1/cleansur-arca', { method: 'POST', body: { action, ...fields } });
const number = (point, receipt) => String(point).padStart(5, '0') + '-' + String(receipt).padStart(8, '0');

const authorizedInvoices = () => call('/rest/v1/arca_invoices?select=sale_id,punto_vta,nro_cbte,nombre_cliente,importe_total,cae,cae_vto,created_at&estado=eq.AUTORIZADA&order=created_at.desc');
const dateKey = value => String(value || '').slice(0, 10);
const orderNumberKey = (value, pattern) =>
  String(value || '').trim().match(pattern)?.[1].replace(/^0+(?=\d)/, '');

async function renderTransfers(container, invoiceRequest = authorizedInvoices()) {
  const summary = container.querySelector('[data-transfer-summary]');
  const list = container.querySelector('[data-transfer-list]');
  const message = container.querySelector('[data-transfer-message]');
  try {
    const [{ orders }, sales, invoices] = await Promise.all([
      arca('transfer_list'),
      call('/rest/v1/sales?' + new URLSearchParams({select:'id,sale_number,date,customer_name,total,status,payment_status,items,receipt_adjusted_total',payment_method:'eq.Transferencia Bancaria',order:'date.desc'})),
      invoiceRequest
    ]);
    if (!container.isConnected) return;

    const ordersBySale = new Map(orders.filter(order => order.saleNumber).map(order => [order.saleNumber, order]));
    const ordersByNumber = new Map();
    for (const order of orders.filter(order => !order.saleNumber)) {
      const key = orderNumberKey(order.number, /^PED-(\d+)$/i);
      if (key) ordersByNumber.set(key, ordersByNumber.has(key) ? null : order);
    }
    const invoicesBySale = new Map(invoices.filter(invoice => invoice.sale_id).map(invoice => [invoice.sale_id, invoice]));
    const linkedOrders = new Set();
    const linkedInvoices = new Set();
    const entries = sales.map(sale => {
      const key = orderNumberKey(sale.sale_number, /^VT-PED-(\d+)$/i);
      const candidate = ordersBySale.get(sale.sale_number) || ordersByNumber.get(key);
      const order = linkedOrders.has(candidate) ? undefined : candidate;
      const invoice = invoicesBySale.get(sale.id);
      if (order) linkedOrders.add(order);
      if (invoice) linkedInvoices.add(invoice);
      return { sale, order, invoice };
    });
    for (const order of orders) if (!linkedOrders.has(order)) entries.push({ order });
    for (const invoice of invoices) if (!linkedInvoices.has(invoice)) entries.push({ invoice });

    const entryDate = ({ sale, order, invoice }) => sale?.date || order?.date || invoice?.created_at;
    entries.sort((a, b) => dateKey(entryDate(b)).localeCompare(dateKey(entryDate(a))));

    const selected = ['state', 'from', 'to'].map(key => list.querySelector('[data-transfer-filter="' + key + '"]')?.value || '');
    const ledger = document.createElement('div');
    ledger.className = 'space-y-2';
    const filter = document.createElement('select');
    filter.dataset.transferFilter = 'state';
    filter.setAttribute('aria-label', 'Estado');
    filter.className = 'rounded border p-2';
    for (const [value, label] of [['','Todas las operaciones'],['paid','Pendientes de facturar'],['pending','Pendientes de pago'],['invoiced','Facturadas'],['cancelled','Anuladas']]) filter.add(new Option(label,value));
    const from = document.createElement('input');
    from.type = 'date'; from.setAttribute('aria-label','Desde'); from.dataset.transferFilter = 'from'; from.className = 'rounded border p-2';
    const to = document.createElement('input');
    to.type = 'date'; to.setAttribute('aria-label','Hasta'); to.dataset.transferFilter = 'to'; to.className = 'rounded border p-2';
    [filter, from, to].forEach((control, index) => { control.value = selected[index]; });
    list.replaceChildren(filter, from, to, ledger);
    summary.textContent = entries.length + ' operaciones';

    const draw = () => {
      ledger.replaceChildren();
      for (const { sale, order, invoice } of entries) {
        const state = invoice ? 'invoiced' : /ANUL|CANCEL/i.test(sale?.status) ? 'cancelled' :
          order?.accredited || sale?.payment_status === 'PAGADO' ? 'paid' : 'pending';
        if (filter.value && filter.value !== state) continue;
        const day = dateKey(entryDate({ sale, order, invoice }));
        if ((from.value && day < from.value) || (to.value && day > to.value)) continue;
        const row = document.createElement('form');
        row.dataset.fiscalTransfer = '';
        row.className = 'rounded-lg border p-3 space-y-2';
        const title = document.createElement('strong');
        title.textContent = [sale?.sale_number || order?.number, day, sale?.customer_name || order?.customer || invoice?.nombre_cliente,
          Formatter.money(Number(sale?.total ?? order?.total ?? invoice?.importe_total))].filter(Boolean).join(' · ');
        const status = document.createElement('p');
        status.className = state === 'invoiced' ? 'text-green-700 font-semibold' : state === 'cancelled' ? 'text-red-700' : 'text-amber-700';
        status.textContent = invoice
          ? ['Facturada · Factura C ' + number(invoice.punto_vta, invoice.nro_cbte), 'CAE ' + invoice.cae,
            invoice.cae_vto && 'Vencimiento ' + invoice.cae_vto].filter(Boolean).join(' · ')
          : ({ paid: order?.accredited && !order.delivered ? 'Acreditada · Pendiente de entrega' : 'Pendiente de facturar', pending: 'Pendiente de pago', cancelled: 'Anulada' })[state];
        row.append(title, status);

        if (Array.isArray(sale?.items) && sale.items.length) {
          const details = document.createElement('details');
          const label = document.createElement('summary');
          label.textContent = 'Ver detalle';
          details.append(label);
          for (const item of sale.items) {
            const line = document.createElement('p');
            line.textContent = (item.product_name || item.name || item.sku || '') + ' × ' + (item.quantity || 0);
            details.append(line);
          }
          row.append(details);
        }

        if (order && state !== 'invoiced' && state !== 'cancelled' && (!order.accredited || order.delivered)) {
          const button = document.createElement('button');
          button.type = 'submit';
          button.className = 'rounded-lg bg-[#0E3A6B] px-3 py-2 font-semibold text-white';
          button.textContent = order.accredited ? 'Reintentar / conciliar factura' : 'Confirmar acreditación';
          row.append(button);
          row.onsubmit = async event => {
            event.preventDefault();
            if (button.disabled || button.hidden) return;
            button.disabled = true;
            try {
              if (!order.accredited && !await salesDialog(
                'Confirmar acreditación',
                '¿Se acreditó el total de ' + Formatter.money(Number(order.total)) + ' para el pedido ' +
                  order.number + '? Esto habilita la emisión de la Factura C.',
                'Confirmar acreditación'
              )) return;
              if (!row.isConnected) return;
              message.textContent = '';
              await refreshAdminSession();
              const fields = { orderId: order.id };
              const result = await arca(order.accredited ? 'transfer_invoice' : 'transfer_confirm', fields);
              const status = result.state === 'invoiced' ? 'Factura C autorizada por ARCA.' :
                result.state === 'awaiting_delivery' ? 'Transferencia acreditada. La factura se solicitará al confirmar la entrega.' :
                  result.state === 'pending' ? 'Transferencia acreditada. Factura pendiente: ' + result.message :
                    'Este pedido sigue pendiente de acreditación.';
              await renderTransfers(container);
              message.textContent = status;
    
            } catch (error) {
              message.textContent = error.message;
            } finally { button.disabled = false; }
          };
        } else if (!order && !invoice && state === 'paid' && sale?.status === 'COMPLETADA' &&
          /^POS-/i.test(sale.sale_number) && Number(sale.total) > 0) {
          const button = document.createElement('button');
          button.type = 'submit';
          button.className = 'rounded-lg bg-[#0E3A6B] px-3 py-2 font-semibold text-white';
          button.textContent = 'Emitir Factura C';
          row.append(button);
          if (sale.receipt_adjusted_total != null && Number(sale.receipt_adjusted_total) !== Number(sale.total)) {
            button.disabled = true;
            const warning = document.createElement('p');
            warning.textContent = 'Conciliá la diferencia del comprobante antes de facturar.';
            row.append(warning);
          }
          row.onsubmit = async event => {
            event.preventDefault();
            if (button.disabled || button.hidden) return;
            button.disabled = true;
            try {
              if (!await salesDialog('Emitir Factura C',
                '¿Confirmás que se acreditó la transferencia de ' + Formatter.money(Number(sale.total)) +
                ' correspondiente a ' + sale.sale_number + ' y que el receptor es Consumidor Final? Se solicitará una factura real a ARCA.',
                'Solicitar CAE') || !row.isConnected) return;
              message.textContent = '';
              await refreshAdminSession();
              const result = await arca('pos_transfer_invoice', { saleId: sale.id, expectedTotal: Number(sale.total), confirmed: true });
              if (result.state !== 'invoiced') throw new Error('La factura no fue autorizada. Revisá la operación.');
              await renderTransfers(container);
              message.textContent = 'Factura C autorizada por ARCA.';
            } catch (error) {
              message.textContent = error.message;
            } finally { button.disabled = false; }
          };
        }
        ledger.append(row);
      }
      if (!ledger.childElementCount) ledger.textContent = 'No hay operaciones para estos filtros.';
    };
    filter.onchange = from.onchange = to.onchange = draw;
    draw();
  } catch (error) { summary.textContent = error.message; }
}

export const ArcaView = {
  async render(container) {
    container.innerHTML = `
      <section class="space-y-5 rounded-xl border bg-white p-5">
        <header class="flex flex-wrap items-center justify-between gap-3">
          <h1 class="text-xl font-bold">Facturación electrónica ARCA</h1>
          <button type="button" data-fiscal-refresh class="rounded-lg border px-3 py-2">Actualizar</button>
        </header>
        <p data-fiscal-status role="status">Consultando ARCA…</p>
        <p data-fiscal-error role="alert" class="text-red-700"></p>
        <section class="space-y-3 rounded-lg border p-4">
          <h2 class="font-semibold">Operaciones y comprobantes</h2>
          <p class="text-sm">Confirmá la acreditación solo cuando el total del pedido figure en tu cuenta.</p>
          <p data-transfer-summary>Cargando transferencias…</p>
          <p data-transfer-message role="status"></p>
          <div data-transfer-list class="space-y-3"></div>
        </section>
        <form data-fiscal-sale hidden class="space-y-3 rounded-lg border p-4">
          <h2 class="font-semibold">Primera Factura C autorizada para emitir</h2>
          <p data-fiscal-preview></p>
          <label class="block">Condición frente al IVA del receptor
            <select required class="ml-2 rounded border px-2 py-1"></select>
          </label>
          <p class="text-sm text-slate-600">Para Consumidor Final por debajo de $10.000.000, el documento es opcional.</p>
          <button type="submit" class="rounded-lg bg-emerald-700 px-3 py-2 text-white">Solicitar CAE</button>
        </form>
        <button type="button" data-fiscal-reconcile hidden class="rounded-lg border px-3 py-2">Conciliar solicitud pendiente</button>
      </section>`;
    const panel = container.firstElementChild;
    const find = (selector) => panel.querySelector(selector);
    find('[data-fiscal-refresh]').onclick = () => this.render(container);
    const status = find('[data-fiscal-status]');
    const error = find('[data-fiscal-error]');
    const form = find('[data-fiscal-sale]');
    const reconcile = find('[data-fiscal-reconcile]');
    try {
      await refreshAdminSession();
      const invoiceRequest = authorizedInvoices();
      void renderTransfers(panel, invoiceRequest);
      const [connection, invoices] = await Promise.allSettled([arca('status'), invoiceRequest]);
      if (!panel.isConnected) return;
      if (connection.status === 'rejected') throw connection.reason;
      const { production, point, last, vat, authorizedSale, pendingSale } = connection.value;
      status.textContent = 'WSAA y WSFEv1 operativos en ' + (production ? 'producción' : 'homologación') +
        ' · Punto ' + String(point).padStart(5, '0') + ' · ' +
        (last ? 'Última Factura C ' + number(point, last) : 'Sin Facturas C autorizadas') +
        (!authorizedSale ? ' · Emisión bloqueada hasta autorización.' : '');
      if (pendingSale) {
        reconcile.hidden = false;
        reconcile.onclick = async () => {
          reconcile.disabled = true;
          error.textContent = '';
          try {
            await arca('reconcile', { saleId: pendingSale });
            if (panel.isConnected) await this.render(container);
          } catch (failure) {
            error.textContent = failure.message;
            reconcile.disabled = false;
          }
        };
      }
      if (!authorizedSale || pendingSale || invoices.status !== 'fulfilled') return;
      const sales = await call('/rest/v1/sales?' + new URLSearchParams({
        select: 'sale_number,customer_name,customer_cuit_dni,total,status,arca_invoice_id', id: 'eq.' + authorizedSale
      }));
      if (!panel.isConnected) return;
      const sale = sales[0];
      if (!sale || sale.status !== 'COMPLETADA' || sale.arca_invoice_id) return;
      find('[data-fiscal-preview]').textContent = [sale.sale_number, sale.customer_name,
        sale.customer_cuit_dni || 'Sin documento', Formatter.money(Number(sale.total))].join(' · ');
      const select = form.querySelector('select');
      select.add(new Option('Seleccioná la condición fiscal', ''));
      for (const option of vat) select.add(new Option(option.label, option.id));
      form.hidden = false;
      form.onsubmit = async (event) => {
        event.preventDefault();
        const submit = form.querySelector('button[type="submit"]');
        if (submit.disabled) return;
        const iva = Number(select.value);
        submit.disabled = true;
        try {
          if (!await salesDialog(
            'Solicitar CAE',
            '¿Confirmás la emisión de una Factura C real para la venta ' + sale.sale_number + '?',
            'Solicitar CAE'
          ) || !form.isConnected) return;
          error.textContent = '';
          await arca('issue', { saleId: authorizedSale, iva });
          if (panel.isConnected) await this.render(container);
        } catch (failure) {
          error.textContent = failure.message;
          form.hidden = true;
        } finally {
          submit.disabled = false;
        }
      };
    } catch (failure) {
      status.textContent = 'Consulta ARCA pendiente.';
      error.textContent = failure.message;
    }
  }
};
