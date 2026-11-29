import { getAdminSession, refreshAdminSession } from '../supabase_admin.js';
import { STAYCLEAN_SUPABASE_URL, STAYCLEAN_PUBLISHABLE_KEY } from '../supabase_public.js';
import { Formatter } from '../models.js';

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

async function renderTransfers(container) {
  const summary = container.querySelector('[data-transfer-summary]');
  const list = container.querySelector('[data-transfer-list]');
  const message = container.querySelector('[data-transfer-message]');
  try {
    const { orders } = await arca('transfer_list');
    const sales = await call('/rest/v1/sales?' + new URLSearchParams({select:'id,sale_number,date,customer_name,total,status,payment_status,items,arca_invoice_id',payment_method:'eq.Transferencia Bancaria',order:'date.desc'}));
    const invoices = await call('/rest/v1/arca_invoices?select=sale_id,punto_vta,nro_cbte,cae,estado&estado=eq.AUTORIZADA');
    list.replaceChildren();
    const ledger = document.createElement('div');
    ledger.className = 'space-y-2';
    const filter = document.createElement('select');
    filter.className = 'rounded border p-2';
    for (const [v,t] of [['','Todas las ventas'],['paid','Pendientes de facturar'],['pending','Pendientes de pago'],['invoiced','Facturadas'],['cancelled','Anuladas']]) filter.add(new Option(t,v));
    const from = document.createElement('input'); from.type='date'; from.title='Desde'; from.className='rounded border p-2';
    const to = document.createElement('input'); to.type='date'; to.title='Hasta'; to.className='rounded border p-2';
    list.append(filter,from,to,ledger);
    const draw = () => {
      ledger.replaceChildren();
      for (const sale of sales) {
        const invoice = invoices.find(i => i.sale_id === sale.id);
        const state = invoice ? 'invoiced' : /ANUL|CANCEL/i.test(sale.status) ? 'cancelled' : sale.payment_status === 'PAGADO' ? 'paid' : 'pending';
        if (filter.value && filter.value !== state) continue;
        const day=String(sale.date||'').slice(0,10);
        if ((from.value && day<from.value)||(to.value && day>to.value)) continue;
        const row = document.createElement('div');
        row.className = 'rounded-lg border p-3 space-y-2';
        const title = document.createElement('strong');
        title.textContent = [sale.sale_number,sale.date,sale.customer_name,Formatter.money(Number(sale.total))].join(' · ');
        const status = document.createElement('p');
        status.className = state === 'invoiced' ? 'text-green-700 font-semibold' : state === 'cancelled' ? 'text-red-700' : 'text-amber-700';
        status.textContent = invoice ? 'Facturada · Factura C '+number(invoice.punto_vta,invoice.nro_cbte)+' · CAE '+invoice.cae : ({paid:'Pendiente de facturar',pending:'Pendiente de pago',cancelled:'Anulada'})[state];
        const details = document.createElement('details');
        const label = document.createElement('summary'); label.textContent = 'Ver detalle'; details.append(label);
        for (const item of Array.isArray(sale.items) ? sale.items : []) {
          const line = document.createElement('p'); line.textContent = (item.product_name || item.name || item.sku || '')+' × '+(item.quantity || 0); details.append(line);
        }
        const actions=document.createElement('div'); actions.className='flex flex-wrap gap-2';
        const action=(label,icon,fn)=>{const b=document.createElement('button');b.type='button';b.title=label;b.setAttribute('aria-label',label);b.className='rounded border p-2';const i=document.createElement('i');i.setAttribute('data-lucide',icon);b.append(i);b.onclick=fn;actions.append(b);};
        action('Ver','eye',()=>{details.open=!details.open;});
        if(state==='pending' && !sale.arca_invoice_id){
          action('Editar medio de pago','pencil',async()=>{
            const method=prompt('Medio de pago: Transferencia Bancaria, Efectivo contra entrega, Cuenta Corriente o Mercado Pago','Transferencia Bancaria');
            if(!method || !['Transferencia Bancaria','Efectivo contra entrega','Cuenta Corriente','Mercado Pago'].includes(method))return;
            try{await call('/rest/v1/rpc/stayclean_staff_manage_history',{method:'POST',body:{p_number:sale.sale_number,p_action:'edit',p_method:method}});await renderTransfers(container);}catch(e){message.textContent=e.message;}
          });
          action('Anular venta','trash-2',async()=>{
            if(!confirm('¿Anular '+sale.sale_number+'? Se reintegrará el stock.'))return;
            try{await call('/rest/v1/rpc/stayclean_staff_manage_history',{method:'POST',body:{p_number:sale.sale_number,p_action:'void',p_method:null}});await renderTransfers(container);}catch(e){message.textContent=e.message;}
          });
        }
        row.append(title,status,actions,details); ledger.append(row);
      }
    };
    filter.onchange = from.onchange = to.onchange = ()=>{draw();window.lucide?.createIcons();}; draw(); window.lucide?.createIcons();
    if (!container.isConnected) return;
    summary.textContent = sales.length + ' ventas por transferencia · ' + orders.length + ' pedidos pendientes de gestión.';
    for (const order of orders) {
      const row = document.createElement('form');
      row.dataset.fiscalTransfer = '';
      row.className = 'grid gap-2 rounded-lg border p-3';
      const title = document.createElement('strong');
      title.textContent = [order.number, order.customer, Formatter.money(Number(order.total))].join(' · ');
      row.append(title);
      const controls = document.createElement('div');
      controls.className = 'flex flex-wrap items-end gap-2';
      controls.innerHTML = order.accredited ? '<p>Transferencia acreditada.</p>' :
        '<label class="text-sm">Referencia bancaria<input name="reference" required minlength="4" maxlength="100" class="block rounded border p-2"></label>' +
        '<label class="text-sm">Importe acreditado<input name="amount" type="number" required min="0.01" step="0.01" class="block rounded border p-2"></label>';
      const button = document.createElement('button');
      button.type = 'submit';
      button.className = 'rounded-lg bg-[#0E3A6B] px-3 py-2 font-semibold text-white';
      button.textContent = order.accredited ? 'Reintentar / conciliar factura' : 'Confirmar acreditación';
      button.hidden = order.accredited && !order.delivered;
      if (button.hidden) {
        const wait = document.createElement('p');
        wait.textContent = 'La factura se solicitará al registrar la entrega.';
        controls.append(wait);
      }
      controls.append(button);
      row.append(controls);
      row.onsubmit = async event => {
        event.preventDefault();
        if (button.disabled || button.hidden) return;
        if (!order.accredited && !confirm('¿Verificaste el ingreso del dinero de ' + order.number +
          ' en tu cuenta? Esto habilita la emisión real de una Factura C para Consumidor Final.')) return;
        button.disabled = true;
        message.textContent = '';
        try {
          await refreshAdminSession();
          const fields = { orderId: order.id };
          if (!order.accredited) Object.assign(fields, {
            reference: row.elements.reference.value.trim(), amount: row.elements.amount.valueAsNumber
          });
          const result = await arca(order.accredited ? 'transfer_invoice' : 'transfer_confirm', fields);
          const status = result.state === 'invoiced' ? 'Factura C autorizada por ARCA.' :
            result.state === 'awaiting_delivery' ? 'Transferencia acreditada. La factura se solicitará al confirmar la entrega.' :
              result.state === 'pending' ? 'Transferencia acreditada. Factura pendiente: ' + result.message :
                'Este pedido sigue pendiente de acreditación.';
          list.replaceChildren();
          await renderTransfers(container);
          message.textContent = status;
          if (result.state === 'invoiced') container.querySelector('[data-fiscal-refresh]').click();
        } catch (error) {
          message.textContent = error.message;
        } finally { button.disabled = false; }
      };
      list.append(row);
    }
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
          <h2 class="font-semibold">Transferencias y facturas</h2>
          <p class="text-sm">Confirmá la acreditación solo cuando el importe aparezca en tu cuenta. Usá la referencia de la operación bancaria.</p>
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
        <div class="overflow-x-auto">
          <h2 class="mb-2 font-semibold">Comprobantes autorizados</h2>
          <p data-fiscal-empty></p>
          <table data-fiscal-history hidden class="w-full text-left text-sm">
            <thead><tr><th>Factura C</th><th>Receptor</th><th>Total</th><th>CAE</th><th>Vencimiento CAE</th></tr></thead>
            <tbody></tbody>
          </table>
        </div>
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
      void renderTransfers(panel);
      const [connection, invoices] = await Promise.allSettled([
        arca('status'),
        call('/rest/v1/arca_invoices?select=sale_id,punto_vta,nro_cbte,nombre_cliente,importe_total,cae,cae_vto&estado=eq.AUTORIZADA&order=created_at.desc&limit=250')
      ]);
      if (!panel.isConnected) return;
      if (invoices.status === 'fulfilled') {
        const history = find('[data-fiscal-history]');
        history.hidden = !invoices.value.length;
        if (history.hidden) find('[data-fiscal-empty]').textContent = 'Todavía no hay comprobantes autorizados en el ERP.';
        for (const invoice of invoices.value) {
          const row = history.tBodies[0].insertRow();
          for (const value of [number(invoice.punto_vta, invoice.nro_cbte), invoice.nombre_cliente,
            Formatter.money(Number(invoice.importe_total)), invoice.cae, invoice.cae_vto]) {
            row.insertCell().textContent = value ?? '';
          }
        }
      } else {
        find('[data-fiscal-empty]').textContent = 'No se pudo cargar el historial fiscal.';
      }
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
        if (!confirm('¿Confirmás la solicitud de una Factura C real para la venta ' + sale.sale_number + '?')) return;
        const submit = form.querySelector('button');
        submit.disabled = true;
        error.textContent = '';
        try {
          await arca('issue', { saleId: authorizedSale, iva: Number(select.value) });
          if (panel.isConnected) await this.render(container);
        } catch (failure) {
          error.textContent = failure.message;
          form.hidden = true;
        }
      };
    } catch (failure) {
      status.textContent = 'Consulta ARCA pendiente.';
      error.textContent = failure.message;
    }
  }
};
