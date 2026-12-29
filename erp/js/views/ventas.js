import {receiptTotal,receiptBalance} from '../receipt_balance.js?v=1';
import {editSaleReceipt} from './sale_receipt_edit.js?v=1';
import { loadComboAromaOptions,isCombo,comboRequirements,validComboSelection,selectionKey,selectionLabel,comboAromaFields,readComboSelection,loadAromaStock,isTrackedAroma,directAromaRequirement } from '../combo_aromas.js?v=aroma-stock-1';
import { staffPresentations, presentationOptions } from '../presentations.js?v=1';
let posPresentations=[];
let promoStock=new Map();
import { staycleanPublicCatalog } from '../supabase_public.js';
import { markOrderReviewed } from '../order_alerts.js';
import { bindArchive, isCancelled } from './archive.js?v=2';
import { statusColor } from './status_badge.js';
// Módulo de Ventas / POS para Limpieza Caviahue
// Cálculo en vivo, descuentos, listas de precios, unidades/conversiones, descuento automático de stock y anulación.

import { db } from '../db.js';
import { getAdminSession,refreshAdminSession,restoreAdminSession } from '../supabase_admin.js';
import { saveSalePayment } from '../sale_payment_request.js?v=1';
import { Formatter } from '../models.js';
import { PedidosView } from './pedidos.js?v=transfer-accreditation-1';
import { isPaid,isPending,paymentDateToday,isInternalWithdrawal,INTERNAL_WITHDRAWAL_METHOD } from '../sale_payment.js?v=withdrawals-1';
import { readCentral,readCentralDashboard } from '../supabase_erp_adapter.js';
import { matchesCustomer, matchesPayment, customerTotals, localSaleRow } from '../customer_sales.js?v=receipt-edit-1';
import { showSaleReceipt } from './sale_receipt.js?v=receipt-edit-1';
import { editSaleAroma } from './sale_aroma_edit.js?v=aroma-stock-1';
import { salesDialog } from './sales_dialog.js?v=store-account-1';

let cartItems = [];
let selectedCustomer = null;
let selectedPriceListId = 'list-minorista';
let discountPct = 0;
let paymentMethod = 'Efectivo';
let saleNotes = '';

export const VentasView = {
  async renderSalesHistory(container, filter='all', customerId='', initialQuery='', embedded=false) {
    const {STAYCLEAN_SUPABASE_URL,STAYCLEAN_PUBLISHABLE_KEY}=await import('../supabase_public.js');
    const esc=x=>String(x??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
    const token = getAdminSession()?.access_token;
    if (!token) {
      container.innerHTML = '<p class="rounded-xl bg-white p-5">Ingresá al ERP de CleanSur para consultar las ventas en línea.</p>';
      return;
    }
    try {
        const response = await fetch(STAYCLEAN_SUPABASE_URL + '/rest/v1/rpc/stayclean_staff_sales_history', {
          method: 'POST',
          headers: { apikey: STAYCLEAN_PUBLISHABLE_KEY, Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
          body: '{}'
        });
        const rows = await response.json();
        if (response.status === 401 || response.status === 403) throw Error('La sesión de CleanSur venció o perdió acceso. Volvé a ingresar al ERP.');
        if (!response.ok || !Array.isArray(rows)) throw Error('No se pudo cargar el historial.');
        const preparing = new Set(db.getOrders().filter(order => !isCancelled(order.status)
          && !order.converted_to_sale_number && String(order.status).toUpperCase() !== 'ENTREGADO')
          .map(order => order.order_number));
        const customers = db.getCustomers();
        const eligible = rows.filter(row => !preparing.has(row.number) && (!embedded || (!String(row.channel).startsWith('Prueba') && (row.is_sale || String(row.status).toUpperCase()==='ENTREGADO'))));
        container.innerHTML = '<section class="rounded-xl border border-slate-200 bg-white p-5"><h2 class="mb-2 font-bold">'+(embedded?'Historial de compras del cliente':'Historial de ventas y pedidos cerrados')+'</h2>' +
          '<div class="flex flex-wrap gap-3 items-end my-3">'+(embedded?'':'<label class="text-sm flex-1">Buscar cliente<input data-client-search type="search" placeholder="Nombre, CUIT o teléfono" class="block w-full rounded-lg border p-2"></label><label class="text-sm">Cliente específico<select data-client-select class="block w-full rounded-lg border p-2"><option value="">Todos los clientes</option></select></label>')+
          '<label class="text-sm">Estado de pago <select data-payment-filter class="block rounded-lg border p-2"><option value="all">Todas</option><option value="paid">Pagadas</option><option value="pending">Pendientes de pago</option><option value="withdrawal">Retiros de titular</option></select></label></div>'+
          '<div data-payment-summary aria-live="polite" class="mb-4"></div><div data-history-list></div></section>';
        const selector=container.querySelector('[data-payment-filter]'), search=container.querySelector('[data-client-search]'), client=container.querySelector('[data-client-select]'), list=container.querySelector('[data-history-list]');
        selector.value=filter;
        if(search)search.value=initialQuery;
        if(client){
          for(const c of [...customers].sort((a,b)=>String(a.name).localeCompare(String(b.name),'es'))) client.add(new Option(c.name,c.id));
          client.value=customerId;
        }
        const renderRows=()=>{
          filter=selector.value;
          initialQuery=search?.value || '';
          customerId=embedded?customerId:client?.value || '';
          const matching=eligible.filter(row=>matchesCustomer(row,initialQuery,customerId,customers));
          const totals=customerTotals(matching);
          const summary=container.querySelector('[data-payment-summary]');
          summary.innerHTML='<div class="grid grid-cols-2 md:grid-cols-4 gap-2">'+[
            ['Total comprado',totals.sales,'text-slate-800'],
            ['Pagado',totals.paid,'text-emerald-700'],
            ['Pendiente de pago ('+totals.pendingCount+')',totals.pending,'text-orange-800'],
            ['Retiros sin cobro',totals.withdrawals,'text-indigo-800']
          ].map(([label,amount,color])=>'<div class="rounded-lg border bg-slate-50 p-3"><p class="text-xs text-slate-600">'+label+'</p><strong class="'+color+'">'+Formatter.money(amount)+'</strong></div>').join('')+'</div>'+
          (totals.refund?'<p class="text-sm text-indigo-800">A devolver a clientes: '+Formatter.money(totals.refund)+'</p>':'')+
          (totals.unknown?'<p class="text-sm text-amber-800">Pago sin confirmar: '+Formatter.money(totals.unknown)+'</p>':'')+
          (totals.legacyPending?'<p class="text-xs text-amber-800 mt-2">'+totals.legacyPending+' comprobante(s) pendiente(s) histórico(s) a verificar.</p>':'');
          const cards = rows.map((row, index) => {
          if (!matching.includes(row) || !matchesPayment(row,filter)) return '';
          const completed=row.is_sale && row.status==='COMPLETADA';
          const paymentBadge=completed ? isInternalWithdrawal(row) ? '<span class="rounded px-2 py-0.5 bg-indigo-100 text-indigo-800 font-bold">Retiro de titular / Consumo propio · Sin cobro</span>' : isPaid(row) && receiptBalance(row)!==0 ? '<span class="rounded px-2 py-0.5 bg-amber-100 text-amber-800 font-bold">'+(receiptBalance(row)>0?'Saldo adicional pendiente':'Saldo a devolver')+'</span>' : isPaid(row) ? '<span class="rounded px-2 py-0.5 bg-emerald-100 text-emerald-800 font-bold">Pagado</span>' : isPending(row) ? '<span class="rounded px-2 py-0.5 bg-orange-100 text-orange-800 font-bold">Pendiente de pago</span>' : '<span class="rounded px-2 py-0.5 bg-slate-100">Pago sin confirmar</span>' : '';
          const aromaActions=completed && !row.fiscal_reference ? [['aroma','Editar aromas','pencil']] : [];
          const paymentActions=completed && !isInternalWithdrawal(row) && !row.external_payment && (isPending(row)||receiptBalance(row)===0) ? [['payment','Editar pago','pencil'],...(isPending(row)?[['collect','Registrar cobro','wallet']]:[])] : [];
          const editable = !row.is_sale && (row.channel === 'Tienda online' || String(row.number).startsWith('VT-PED-'))
            && !row.fiscal_reference && !['CANCELADO', 'ANULADA'].includes(row.status)
            && (!row.payment_status || row.payment_status === 'PENDIENTE');
          return `<article data-archive-row ${isCancelled(row.status) ? `data-archive-id="${esc(row.number)}"` : ''} class="flex flex-wrap items-center justify-between gap-3 border-b border-slate-200 py-3">
            <div><strong>${esc(row.number)} · ${esc(row.customer)}</strong>
              <p class="text-xs text-slate-600">${esc(row.is_sale && String(row.number).startsWith('VT-')?'Pedido convertido':row.channel)} · ${Formatter.money(receiptTotal(row))} · <span class="rounded px-2 py-0.5 font-semibold ${statusColor(row.status)}">${esc(row.status)}</span> · ${esc(row.sale_date || '')} ${paymentBadge}</p>
              ${row.external_payment ? '<p class="text-xs text-slate-500">Pago gestionado por su circuito original</p>' : ''}
              ${completed && receiptBalance(row)>0 ? '<p class="text-xs text-orange-800">Adeuda '+Formatter.money(receiptBalance(row))+(row.payment_revision===0?' · Estado histórico a verificar':'')+'</p>' : completed&&receiptBalance(row)<0?'<p class="text-xs text-indigo-800">A devolver '+Formatter.money(-receiptBalance(row))+'</p>':''}
            </div>
            <div class="flex flex-wrap gap-2" data-archive-actions>
              ${(embedded ? [['view','Ver comprobante','eye']] : [...paymentActions,...aromaActions,...(editable ? [['view','Ver','eye'],['edit','Editar pedido','pencil'],['void','Eliminar (anular)','trash-2']] : [['view','Ver','eye'], ...(completed && !row.external_payment && !row.fiscal_reference && isPending(row) && /^(POS-|VT-)/.test(row.number) ? [['void','Anular venta','trash-2']] : [])])]).map(([action,label,icon]) =>
                `<button type="button" data-history-action="${action}" data-history-row="${index}" aria-label="${label}" title="${label}" class="rounded-lg border p-2 text-[#0E3A6B] hover:bg-sky-50 flex items-center gap-1"><i data-lucide="${icon}" class="h-4 w-4"></i>${(embedded || ['payment','collect','aroma'].includes(action))?label:''}</button>`).join('')}
            </div>
          </article>`;
        }).join('');
        list.innerHTML = cards || '<p>No hay compras para este filtro.</p>';
        if(!embedded) bindArchive(list, 'sales');
        window.lucide?.createIcons();
        for (const button of container.querySelectorAll('[data-history-action]')) {
          button.onclick = async () => {
            const row = rows[Number(button.dataset.historyRow)];
            const action = button.dataset.historyAction;
            if (action === 'view') {
              const opened = showSaleReceipt(row,true);
              if (!embedded && row.channel === 'Tienda online') {
                markOrderReviewed(row.number).catch(() =>
                  window.app.showNotification('No se pudo marcar el pedido como revisado.', 'error'));
              }
              if(await opened){
                try{if(await editSaleReceipt(row,db.getProducts(),{url:STAYCLEAN_SUPABASE_URL,key:STAYCLEAN_PUBLISHABLE_KEY,token:getAdminSession()?.access_token})){
                  window.app.showNotification('Comprobante actualizado y stock conciliado','success');
                  await this.refreshCentralSales();
                  await this.renderSalesHistory(container,filter,customerId,initialQuery,embedded);
                }}catch(error){await salesDialog('No se pudo editar',error.message);}
              }
              return;
            }
            if (action==='aroma') {
              button.disabled=true;
              try {
                if(await editSaleAroma(row,{url:STAYCLEAN_SUPABASE_URL,key:STAYCLEAN_PUBLISHABLE_KEY,token:getAdminSession()?.access_token})){
                  window.app.showNotification('Aroma actualizado sin modificar el cobro','success');
                  await this.refreshCentralSales();
                  await this.renderSalesHistory(container,filter,customerId,initialQuery,embedded);
                }
              }catch(error){await salesDialog('No se pudo cambiar el aroma',error.message);}finally{button.disabled=false;}
              return;
            }
            if (action==='payment'||action==='collect') {
              button.disabled=true;
              try {
                const form=document.createElement('div');
                const methods=['Efectivo','Efectivo contra entrega','Transferencia','Transferencia Bancaria','Débito','Crédito','Tarjeta','Mercado Pago','Otro'];
                form.innerHTML=`<p>Importe: <strong>${Formatter.money(Number(row.total))}</strong> · Venta del ${esc(row.sale_date)}</p>
                  <label class="block">Estado <select data-state class="block w-full rounded-lg border p-2"><option value="PAGADO">Pagado</option><option value="PENDIENTE">Pendiente de pago</option></select></label>
                  <div data-fields class="space-y-2"><label class="block">Medio de cobro<select data-method class="block w-full rounded-lg border p-2"><option value="">Elegí el medio real</option>${methods.map(m=>`<option>${m}</option>`).join('')}</select></label>
                  <label class="block">Fecha efectiva de cobro<input type="date" data-date class="block w-full rounded-lg border p-2"></label></div>
                  ${row.customer_id?'':'<label data-customer-field class="block">Cliente registrado<select data-customer class="block w-full rounded-lg border p-2"><option value="">Elegí un cliente</option>'+db.getCustomers().filter(c=>c.active!==false).map(c=>'<option value="'+esc(c.id)+'">'+esc(c.name)+'</option>').join('')+'</select></label>'}
                  <label class="block">Observación<textarea data-note rows="2" maxlength="1000" class="block w-full rounded-lg border p-2"></textarea></label>
                  ${row.payment_revision===0?'<p class="text-xs text-amber-800">Estado histórico: verificá el cobro real antes de guardarlo.</p>':''}`;
                const state=form.querySelector('[data-state]'),method=form.querySelector('[data-method]'),date=form.querySelector('[data-date]'),customer=form.querySelector('[data-customer]');
                state.value=action==='collect'||isPaid(row)?'PAGADO':'PENDIENTE';
                if(action==='collect') state.disabled=true;
                method.value=methods.includes(row.payment_method)?row.payment_method:'';
                date.value=row.paid_on || (isPaid(row)?row.sale_date:paymentDateToday());
                date.min=row.sale_date;date.max=paymentDateToday();
                const sync=()=>{const paid=state.value==='PAGADO';form.querySelector('[data-fields]').hidden=!paid;method.required=paid;date.required=paid;if(customer)customer.required=!paid;};
                state.onchange=sync;sync();
                const accepted=await salesDialog(action==='collect'?'Registrar cobro '+row.number:'Editar venta '+row.number,form,'Guardar');
                if(!accepted)return;
                const payload={p_number:row.number,p_expected_revision:row.payment_revision,p_expected_status:row.payment_status,p_status:state.value,p_method:state.value==='PAGADO'?method.value:null,p_paid_on:state.value==='PAGADO'?date.value:null,p_customer_id:customer?.value||null,p_note:form.querySelector('[data-note]').value,p_collect:action==='collect'};
                const saved=await saveSalePayment(payload,{url:STAYCLEAN_SUPABASE_URL,key:STAYCLEAN_PUBLISHABLE_KEY,getToken:()=>getAdminSession()?.access_token,refresh:refreshAdminSession,restore:restoreAdminSession});
                window.app.showNotification(saved.reconciled?'Estado de pago verificado en Supabase':'Estado de pago actualizado','success');
                await this.refreshCentralSales();
                await this.renderSalesHistory(container,filter,customerId,initialQuery,embedded);
              }catch(error){await salesDialog('No se pudo guardar',error.message);}finally{button.disabled=false;}
              return;
            }
            const methods = ['Efectivo contra entrega','Transferencia Bancaria','Cuenta Corriente','Mercado Pago'];
            const field = action === 'edit' ? document.createElement('select') : null;
            if (field) {
              field.className = 'w-full rounded-lg border p-2';
              field.required = true;
              field.setAttribute('aria-label','Medio de pago');
              field.add(new Option('Elegí el medio de pago',''));
              for (const method of methods) field.add(new Option(method,method));
              field.value = methods.includes(row.payment_method) ? row.payment_method : '';
            }
            const result = await salesDialog((field ? 'Editar ' : 'Anular ') + row.number,
              field ? 'Actualizá el medio de pago del comprobante.' : 'Se reintegrará el stock y el comprobante quedará registrado como anulado.',
              field ? 'Guardar' : 'Anular', field);
            if (!result) return;
            try {
              const response = await fetch(STAYCLEAN_SUPABASE_URL + '/rest/v1/rpc/stayclean_staff_manage_history', {
                method: 'POST',
                headers: { apikey: STAYCLEAN_PUBLISHABLE_KEY, Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
                body: JSON.stringify({ p_number: row.number, p_action: action, p_method: field ? result : null })
              });
              if (!response.ok) throw Error((await response.json()).message || 'No se pudo guardar.');
              if (action === 'void') await this.refreshCentralSales();
              await this.renderSalesHistory(container,filter,customerId,initialQuery,embedded);
            } catch (error) {
              await salesDialog('No se pudo guardar', error.message);
            }
          };
        }
        };
        selector.onchange=renderRows;
        if(search)search.oninput=renderRows;
        if(client)client.onchange=()=>{if(search)search.value='';renderRows();};
        renderRows();
    } catch (error) {
      container.innerHTML = '<section class="rounded-xl border bg-white p-5"><p role="alert"></p><button type="button" data-retry-sales class="mt-2 text-blue-700 underline">Reintentar</button></section>';
      container.querySelector('[role="alert"]').textContent = error.message;
      container.querySelector('[data-retry-sales]').onclick = () => this.renderSalesHistory(container,filter,customerId,initialQuery,embedded);
    }
  },
  async refreshCentralSales() {
    if(!window.app.centralReadOnly)return;
    try {
      for(const name of ['sales','orders','products','inventory_movements','audit_log']) {
        db.centralSetTable(name,await readCentral(name,{order:'id.asc',limit:10000}));
      }
      window.app.centralDashboard=await readCentralDashboard();
    }catch(error){window.app.showNotification('Cambio guardado. Recargá para actualizar los datos.', 'error');}
  },
  render(container, params = {}) {
    const isNew = params.action === 'new';
    const sales = db.getSales();
    const customers = db.getCustomers();
    const products = db.getProducts().filter(p => p.active);
    const priceLists = db.getPriceLists();

    if (isNew) {
      this.renderNewSale(container, customers, products, priceLists);
    } else {
      container.innerHTML = `
        <section class="space-y-4">
          <header class="flex flex-wrap items-center justify-between gap-3">
            <h1 class="text-2xl font-bold">Ventas</h1>
            <button type="button" data-new-sale class="rounded-lg bg-emerald-700 px-4 py-2 text-white">Nueva venta</button>
          </header>
          <details data-order-preparation ${params.action==='pending'?'':'open'} class="scroll-mt-20 rounded-xl border border-slate-200 bg-white p-4"><summary class="cursor-pointer font-bold">Pedidos en preparación</summary><div class="mt-4" data-local-orders></div></details>
          <div data-sales-history><p>Cargando ventas y pedidos…</p></div>
          ${!window.app.centralReadOnly && sales.length ? '<details class="rounded-xl border border-slate-200 bg-white p-4"><summary class="cursor-pointer font-bold">Ventas anteriores de este dispositivo</summary><div class="mt-4" data-local-sales></div></details>' : ''}
        </section>`;
      container.querySelector('[data-new-sale]').onclick = () => window.app.navigate('ventas', { action: 'new' });
      const localSales = container.querySelector('[data-local-sales]');
      if (localSales) this.renderSalesList(localSales, sales);
      PedidosView.render(container.querySelector('[data-local-orders]'));
      this.renderSalesHistory(container.querySelector('[data-sales-history]'),params.action==='pending'?'pending':'all',params.customerId || '');
      if (params.action === 'prepare') {
        const preparation = container.querySelector('[data-order-preparation]');
        requestAnimationFrame(() => preparation.scrollIntoView({ block: 'start' }));
      }
    }
  },

  renderSalesList(container, sales) {
    container.innerHTML = `
      <div class="space-y-6 animate-fade-in">
        <div class="flex flex-col sm:flex-row sm:items-center justify-between gap-4 bg-white p-5 rounded-xl border border-slate-200 shadow-sm">
          <div>
            <h1 class="text-2xl font-bold text-slate-800 tracking-tight">Registro de Ventas & Comprobantes</h1><button onclick="window.app.navigate(&quot;ventas&quot;, {action: &quot;online&quot;})" class="text-blue-700 underline text-sm">Historial de pedidos</button>
            <p class="text-xs text-slate-500">Historial de ventas comerciales, facturación y control de márgenes.</p>
          </div>
          <button onclick="window.app.navigate('ventas', { action: 'new' })" class="inline-flex items-center gap-2 px-4 py-2.5 bg-emerald-600 hover:bg-emerald-700 text-white rounded-lg text-sm font-semibold shadow-sm transition">
            <i data-lucide="plus-circle" class="w-4 h-4"></i>
            + Nueva Venta (POS)
          </button>
        </div>

        <!-- Filtros y Búsqueda -->
        <div class="bg-white p-4 rounded-xl border border-slate-200 shadow-sm flex flex-col md:flex-row items-center justify-between gap-3">
          <div class="relative w-full md:w-80">
            <i data-lucide="search" class="w-4 h-4 absolute left-3 top-3 text-slate-400"></i>
            <input type="text" id="searchSalesInput" placeholder="Buscar por N° Venta, cliente..." class="w-full pl-9 pr-4 py-2 border border-slate-300 rounded-lg text-xs focus:ring-2 focus:ring-emerald-500 focus:outline-none">
          </div>
          <div class="flex items-center gap-2 w-full md:w-auto text-xs">
            <span class="text-slate-500">Filtro Estado:</span>
            <select id="filterSaleStatus" class="border border-slate-300 rounded-lg px-3 py-1.5 bg-white text-slate-700">
              <option value="TODOS">Todos</option>
              <option value="COMPLETADA">Completadas</option>
              <option value="ANULADA">Anuladas</option>
            </select>
          </div>
        </div>

        <!-- Tabla de Ventas -->
        <div class="bg-white rounded-xl border border-slate-200 shadow-sm overflow-hidden">
          <div class="overflow-x-auto">
            <table class="w-full text-left text-xs">
              <thead class="bg-slate-50 text-slate-600 uppercase tracking-wider font-semibold border-b border-slate-200">
                <tr>
                  <th class="py-3 px-4">N° Comprobante</th>
                  <th class="py-3 px-4">Fecha</th>
                  <th class="py-3 px-4">Cliente</th>
                  <th class="py-3 px-4">Medio Pago</th>
                  <th class="py-3 px-4 text-right">Subtotal</th>
                  <th class="py-3 px-4 text-right">IVA (21%)</th>
                  <th class="py-3 px-4 text-right">Total Factura</th>
                  <th class="py-3 px-4 text-right">Margen Bruto</th>
                  <th class="py-3 px-4 text-right">Margen %</th>
                  <th class="py-3 px-4 text-center">Estado</th>
                  <th class="py-3 px-4 text-center">Acciones</th>
                </tr>
              </thead>
              <tbody class="divide-y divide-slate-100" id="salesTableBody">
                ${sales.map(s => `
                  <tr class="hover:bg-slate-50 transition ${s.status === 'ANULADA' ? 'opacity-60 bg-slate-50/50' : ''}">
                    <td class="py-3 px-4 font-mono font-bold text-slate-800">${s.sale_number}</td>
                    <td class="py-3 px-4 text-slate-600">${Formatter.date(s.date)}</td>
                    <td class="py-3 px-4 font-medium text-slate-900">${s.customer_name}</td>
                    <td class="py-3 px-4 text-slate-600">${s.payment_method}</td>
                    <td class="py-3 px-4 text-right text-slate-600">${Formatter.money(s.subtotal)}</td>
                    <td class="py-3 px-4 text-right text-slate-600">${Formatter.money(s.vat_amount)}</td>
                    <td class="py-3 px-4 text-right font-bold text-slate-900">${Formatter.money(s.total)}</td>
                    <td class="py-3 px-4 text-right font-semibold ${s.gross_margin >= 0 ? 'text-emerald-600' : 'text-rose-600'}">
                      ${Formatter.money(s.gross_margin)}
                    </td>
                    <td class="py-3 px-4 text-right font-bold ${s.gross_margin_pct >= 40 ? 'text-emerald-700' : 'text-amber-600'}">
                      ${Formatter.percent(s.gross_margin_pct)}
                    </td>
                    <td class="py-3 px-4 text-center">
                      <span class="inline-flex px-2.5 py-0.5 rounded-full text-[10px] font-bold ${s.status === 'COMPLETADA' ? 'bg-emerald-100 text-emerald-800' : 'bg-rose-100 text-rose-800'}">
                        ${s.status}
                      </span>
                    </td>
                    <td class="py-3 px-4 text-center space-x-1.5 whitespace-nowrap">
                      <button onclick="window.ventasModule.showTicket('${s.id}')" title="Ver e Imprimir Comprobante" class="p-1.5 text-blue-600 hover:bg-blue-50 rounded">
                        <i data-lucide="printer" class="w-4 h-4"></i>
                      </button>
                      ${s.status === 'COMPLETADA' ? `
                        <button onclick="window.ventasModule.promptCancelSale('${s.id}')" title="Anular Venta y Revertir Stock" class="p-1.5 text-rose-600 hover:bg-rose-50 rounded">
                          <i data-lucide="rotate-ccw" class="w-4 h-4"></i>
                        </button>
                      ` : ''}
                    </td>
                  </tr>
                `).join('')}
              </tbody>
            </table>
          </div>
        </div>
      </div>
    `;

    if (window.lucide) window.lucide.createIcons();
    this.attachSalesListEvents();
  },

  async renderNewSale(container, customers, products, priceLists) {
    try {
      posPresentations=window.app.centralReadOnly ? await staffPresentations() : [];
      promoStock=new Map();
      if (window.app.centralReadOnly) {
        try { promoStock=new Map((await staycleanPublicCatalog()).filter(p=>/^PROMO-/i.test(p.sku || '')).map(p=>[p.id,Number(p.available_stock)])); }
        catch (error) { console.warn('No se pudo consultar la disponibilidad de promociones',error); }
      }
    }
    catch(error) { container.textContent=error.message; return; }
    if (window.app.currentRoute !== 'ventas') return;
    // Inicializar carro vacío si no tiene ítems
    if (!cartItems) cartItems = [];

    container.innerHTML = `
      <div class="space-y-6 animate-fade-in">
        <div class="flex items-center justify-between bg-white p-5 rounded-xl border border-slate-200 shadow-sm">
          <div class="flex items-center gap-3">
            <button onclick="window.app.navigate('ventas')" class="p-2 text-slate-500 hover:bg-slate-100 rounded-lg">
              <i data-lucide="arrow-left" class="w-5 h-5"></i>
            </button>
            <div>
              <h1 class="text-2xl font-bold text-slate-800 tracking-tight">Punto de Venta (POS Caviahue)</h1>
              <p class="text-xs text-slate-500">Emisión de nueva venta con cálculo automático de márgenes y descuento de stock.</p>
            </div>
          </div>
          <div class="text-right">
            <span class="text-xs font-semibold px-2.5 py-1 bg-emerald-50 text-emerald-800 rounded-lg border border-emerald-200">
              Terminal Mostrador / Móvil
            </span>
          </div>
        </div>

        <div class="grid grid-cols-1 lg:grid-cols-3 gap-6">
          <!-- Columna Izquierda: Búsqueda y Selección de Productos (2 cols) -->
          <div class="lg:col-span-2 min-w-0 space-y-4">
            <!-- Selector de Cliente y Lista de Precios -->
            <div class="bg-white p-4 rounded-xl border border-slate-200 shadow-sm grid grid-cols-1 md:grid-cols-2 gap-4">
              <div>
                <label class="block text-xs font-bold text-slate-700 mb-1">Cliente</label>
                <select id="posCustomerSelect" class="w-full border border-slate-300 rounded-lg px-3 py-2 text-xs bg-white focus:ring-2 focus:ring-emerald-500 focus:outline-none">
                  <option value="">Consumidor Final (Particular)</option>
                  ${customers.map(c => `
                    <option value="${c.id}" ${selectedCustomer && selectedCustomer.id === c.id ? 'selected' : ''}>
                      ${c.name} (${c.customer_type}) - ${c.credit_account_enabled ? `Saldo Cta Cte: ${Formatter.money(c.current_balance)}` : 'Sin Cta Cte'}
                    </option>
                  `).join('')}
                </select>
                <div id="customerInfoBadge" class="mt-1 text-[11px] text-slate-500"></div>
              </div>

              <div>
                <label class="block text-xs font-bold text-slate-700 mb-1">Lista de Precios Aplicada</label>
                <select id="posPriceListSelect" class="w-full border border-slate-300 rounded-lg px-3 py-2 text-xs bg-white focus:ring-2 focus:ring-emerald-500 focus:outline-none">
                  ${priceLists.map(pl => `
                    <option value="${pl.id}" ${selectedPriceListId === pl.id ? 'selected' : ''}>
                      ${pl.name} (${pl.code}) - Margen factor ${pl.margin_factor}x
                    </option>
                  `).join('')}
                </select>
              </div>
            </div>

            <!-- Buscador Rápido de Productos -->
            <div class="bg-white p-4 rounded-xl border border-slate-200 shadow-sm">
              <label class="block text-xs font-bold text-slate-700 mb-2">Buscar y Agregar Productos al Carrito</label>
              <div class="relative mb-3">
                <i data-lucide="search" class="w-4 h-4 absolute left-3 top-3 text-slate-400"></i>
                <input type="text" id="posProductSearch" placeholder="Escribí nombre, SKU o escaneá código de barras..." class="w-full pl-9 pr-4 py-2.5 border border-slate-300 rounded-lg text-xs focus:ring-2 focus:ring-emerald-500 focus:outline-none">
              </div>

              <!-- Resultados de Búsqueda Rápida -->
              <div id="posSearchResults" class="max-h-56 overflow-y-auto divide-y divide-slate-100 border border-slate-200 rounded-lg bg-slate-50/50">
                <div class="p-4 text-center text-xs text-slate-400">
                  Escribí en el buscador o seleccioná de la lista para agregar al carrito
                </div>
              </div>
            </div>

            <!-- Tabla de Ítems en Carrito -->
            <div class="bg-white rounded-xl border border-slate-200 shadow-sm overflow-hidden">
              <div class="p-3.5 bg-slate-50 border-b border-slate-200 flex items-center justify-between">
                <h3 class="text-xs font-bold text-slate-700 uppercase tracking-wider">Detalle del Pedido / Carrito</h3>
                <span id="cartCountBadge" class="text-xs font-semibold px-2 py-0.5 rounded bg-emerald-100 text-emerald-800">
                  0 ítems
                </span>
              </div>
              <div class="overflow-x-auto">
                <table class="w-full text-left text-xs">
                  <thead class="text-slate-500 uppercase tracking-wider font-semibold border-b border-slate-200 bg-white">
                    <tr>
                      <th class="py-2.5 px-3">Producto</th>
                      <th class="py-2.5 px-3">Unidad / Pres.</th>
                      <th class="py-2.5 px-3 text-center w-24">Cantidad</th>
                      <th class="py-2.5 px-3 text-right">Precio Unit.</th>
                      <th class="py-2.5 px-3 text-right">Costo Caviahue</th>
                      <th class="py-2.5 px-3 text-right">Subtotal</th>
                      <th class="py-2.5 px-3 text-center w-12"></th>
                    </tr>
                  </thead>
                  <tbody id="cartTableBody" class="divide-y divide-slate-100">
                    <!-- Se llena dinámicamente -->
                  </tbody>
                </table>
              </div>
            </div>
          </div>

          <!-- Columna Derecha: Resumen Financiero, Métricas y Cobro (1 col) -->
          <div class="space-y-4">
            <div class="bg-white p-5 rounded-xl border border-slate-200 shadow-sm space-y-4 sticky top-6">
              <h2 class="text-sm font-bold text-slate-800 uppercase tracking-wider pb-2 border-b border-slate-200">
                Resumen de la Venta
              </h2>

              <div class="space-y-2 text-xs">
                <div class="flex justify-between text-slate-600">
                  <span>Subtotal Mercadería</span>
                  <span id="summarySubtotal" class="font-semibold text-slate-800">$ 0,00</span>
                </div>
                <div class="flex items-center justify-between text-slate-600">
                  <span>Descuento Especial (%)</span>
                  <input type="number" id="posDiscountInput" min="0" max="100" value="0" class="w-16 text-right px-2 py-1 border border-slate-300 rounded text-xs">
                </div>
                <div class="flex justify-between text-slate-600">
                  <span>Descuento Monto</span>
                  <span id="summaryDiscountAmount" class="font-semibold text-rose-600">- $ 0,00</span>
                </div>
                <div class="flex justify-between text-slate-600">
                  <span>IVA (21%)</span>
                  <span id="summaryVat" class="font-semibold text-slate-800">$ 0,00</span>
                </div>
                <div class="pt-2 border-t border-slate-200 flex justify-between items-baseline">
                  <span class="text-sm font-bold text-slate-800">TOTAL FINAL</span>
                  <span id="summaryTotal" class="text-xl font-extrabold text-emerald-700">$ 0,00</span>
                </div>
              </div>

              <!-- Indicadores de Rentabilidad en Vivo de la Operación -->
              <div class="p-3 bg-indigo-50/60 rounded-lg border border-indigo-100 space-y-1.5 text-xs">
                <div class="flex items-center justify-between">
                  <span class="text-slate-600">Costo Mercadería (CMV):</span>
                  <span id="summaryCost" class="font-medium text-slate-800">$ 0,00</span>
                </div>
                <div class="flex items-center justify-between">
                  <span class="text-slate-600">Margen Estimado de la Venta:</span>
                  <span id="summaryMargin" class="font-bold text-indigo-700">$ 0,00</span>
                </div>
                <div class="flex items-center justify-between">
                  <span class="text-slate-600">Margen Porcentual (%):</span>
                  <span id="summaryMarginPct" class="font-bold text-indigo-700">0,00 %</span>
                </div>
              </div>

              <!-- Medio de Pago -->
              <div>
                <label class="block text-xs font-bold text-slate-700 mb-1">Medio de Pago</label>
                <select id="posPaymentMethod" class="w-full border border-slate-300 rounded-lg px-3 py-2 text-xs bg-white focus:ring-2 focus:ring-emerald-500 focus:outline-none">
                  <option value="Efectivo">Efectivo</option>
                  <option value="Transferencia">Transferencia Bancaria</option>
                  <option value="Débito">Tarjeta Débito</option>
                  <option value="Crédito">Tarjeta Crédito</option>
                  <option value="Cuenta Corriente">Cuenta Corriente (A plazo)</option>
                  <option value="Mercado Pago">Mercado Pago</option>
                  <option value="Otro">Otro</option>
                  <option value="Pendiente de pago">Pendiente de pago</option>
                  <option value="${INTERNAL_WITHDRAWAL_METHOD}" ${selectedCustomer?.internal_withdrawal_enabled ? '' : 'disabled'}>Retiro de titular / Consumo propio</option>
                </select>
              </div>

              <!-- Observaciones -->
              <div>
                <label class="block text-xs font-bold text-slate-700 mb-1">Notas u Observaciones</label>
                <textarea id="posNotes" rows="2" placeholder="N° remito, entrega en cabaña..." class="w-full border border-slate-300 rounded-lg p-2 text-xs focus:ring-2 focus:ring-emerald-500 focus:outline-none"></textarea>
              </div>

              <!-- Botón Confirmar Venta -->
              <button id="btnConfirmSale" onclick="window.ventasModule.confirmSale()" class="w-full py-3 bg-emerald-600 hover:bg-emerald-700 text-white rounded-xl text-sm font-bold shadow-md transition flex items-center justify-center gap-2 disabled:opacity-50">
                <i data-lucide="check-circle" class="w-5 h-5"></i>
                Confirmar venta
              </button>
            </div>
          </div>
        </div>
      </div>

      <!-- Modal de Ticket / Comprobante -->
      <div id="ticketModal" class="hidden fixed inset-0 z-50 bg-slate-900/60 flex items-center justify-center p-4">
        <div class="bg-white rounded-2xl max-w-md w-full p-6 shadow-2xl space-y-4 max-h-[90vh] overflow-y-auto">
          <div class="flex items-center justify-between pb-3 border-b border-slate-200">
            <h3 class="text-base font-bold text-slate-800">Comprobante de Venta</h3>
            <button onclick="document.getElementById('ticketModal').classList.add('hidden')" class="text-slate-400 hover:text-slate-600">
              <i data-lucide="x" class="w-5 h-5"></i>
            </button>
          </div>
          <div id="ticketModalContent" class="text-xs font-mono bg-slate-50 p-4 rounded-lg border border-slate-200 space-y-2">
            <!-- Contenido dinámico del ticket -->
          </div>
          <div class="flex gap-2">
            <button onclick="window.print()" class="flex-1 py-2 bg-blue-600 hover:bg-blue-700 text-white rounded-lg text-xs font-bold flex items-center justify-center gap-1.5">
              <i data-lucide="printer" class="w-4 h-4"></i> Imprimir Comprobante
            </button>
            <button onclick="document.getElementById('ticketModal').classList.add('hidden')" class="px-4 py-2 border border-slate-300 rounded-lg text-xs font-medium text-slate-700 hover:bg-slate-50">
              Cerrar
            </button>
          </div>
        </div>
      </div>
    `;

    if (window.lucide) window.lucide.createIcons();
    this.attachPOSInteractions(products, customers, priceLists);
  },

  attachPOSInteractions(products, customers, priceLists) {
    const searchInput = document.getElementById('posProductSearch');
    const resultsContainer = document.getElementById('posSearchResults');
    const customerSelect = document.getElementById('posCustomerSelect');
    const priceListSelect = document.getElementById('posPriceListSelect');
    const discountInput = document.getElementById('posDiscountInput');

    // Manejo de cambio de cliente
    if (customerSelect) {
      customerSelect.addEventListener('change', (e) => {
        const custId = e.target.value;
        selectedCustomer = customers.find(c => c.id === custId) || null;
        const pay=document.getElementById('posPaymentMethod');
        const withdrawal=pay?.querySelector('option[value="'+INTERNAL_WITHDRAWAL_METHOD+'"]');
        if(withdrawal){withdrawal.disabled=!selectedCustomer?.internal_withdrawal_enabled;if(withdrawal.disabled&&pay.value===INTERNAL_WITHDRAWAL_METHOD)pay.value='Efectivo';}
        if (selectedCustomer) {
          if (selectedCustomer.price_list_id && priceListSelect) {
            priceListSelect.value = selectedCustomer.price_list_id;
            selectedPriceListId = selectedCustomer.price_list_id;
          }
          if (selectedCustomer.special_discount_pct && discountInput) {
            discountInput.value = selectedCustomer.special_discount_pct;
            discountPct = Number(selectedCustomer.special_discount_pct);
          }
        }
        window.ventasModule.recalcPOS();
      });
    }

    // Manejo de cambio de lista de precios
    if (priceListSelect) {
      priceListSelect.addEventListener('change', (e) => {
        selectedPriceListId = e.target.value;
        // Recalcular precios unitarios del carrito según la lista seleccionada
        const list = priceLists.find(pl => pl.id === selectedPriceListId);
        const factor = list ? list.margin_factor : 1.0;
        cartItems.forEach(item => {
          const prod = products.find(p => p.id === item.product_id);
          if (prod) {
            const presentation=posPresentations.find(form=>form.id===item.presentation_id);
            item.unit_price=selectedCustomer?.cost_price_list_enabled ? (/^PROMO-/i.test(prod.sku || '') ? Number(prod.sale_price) : item.unit_cost) :
              Number(presentation?.price ?? prod.sale_price ?? 0)*(list?.discount_pct == null ? factor : 1-Number(list.discount_pct)/100);
          }
        });
        window.ventasModule.renderCart();
      });
    }

    // Búsqueda de productos en tiempo real
    if (searchInput) {
      searchInput.addEventListener('input', (e) => {
        const query = e.target.value.toLowerCase().trim();
        if (query.length === 0) {
          resultsContainer.innerHTML = `
            <div class="p-4 text-center text-xs text-slate-400">
              Escribí para buscar productos...
            </div>
          `;
          return;
        }

        const filtered = products.filter(p => 
          p.name.toLowerCase().includes(query) ||
          p.sku.toLowerCase().includes(query) ||
          (p.barcode && p.barcode.includes(query)) ||
          (p.subcategory || '').toLowerCase().includes(query) || posPresentations.some(form=>form.product_id===p.id && form.code.toLowerCase().includes(query))
        );

        if (filtered.length === 0) {
          resultsContainer.innerHTML = `
            <div class="p-4 text-center text-xs text-rose-500 font-medium">
              No se encontraron productos coincidentes.
            </div>
          `;
          return;
        }

        const list = priceLists.find(pl => pl.id === selectedPriceListId);
        const factor = list ? list.margin_factor : 1.0;

        resultsContainer.innerHTML = filtered.slice(0, 10).map(p => {
          const price = (p.sale_price || 0) * factor;
          const isPromo = /^PROMO-/i.test(p.sku || '');
          const stock = isPromo ? promoStock.get(p.id) : Number(p.current_stock);
          const isLow = Number.isFinite(stock) && stock <= (p.min_stock || 5);
          return `
            <div class="p-2.5 flex items-center justify-between hover:bg-emerald-50/60 transition cursor-pointer"  >
              <div class="min-w-0 pr-2">
                <div class="text-xs font-bold text-slate-800 truncate">${p.name}</div>
                <div class="text-[11px] text-slate-500 flex items-center gap-2">
                  <span class="font-mono">${p.sku}</span>
                  <span>•</span>
                  <span>Unidad: ${p.sale_unit}</span>
                  <span>•</span>
                  <span class="font-semibold ${isLow ? 'text-amber-600' : 'text-emerald-600'}">${isPromo ? 'Armables' : 'Stock'}: ${Number.isFinite(stock) ? stock : 'Consultar'}</span>
                </div>
              </div>
              <div class="text-right whitespace-nowrap">
                <div class="text-xs font-bold text-emerald-700">${Formatter.money(price)}</div>
                <select aria-label="Presentación" class="block max-w-48 rounded border p-1">${presentationOptions(posPresentations,p.id)}</select>
                <button type="button" data-pos-add onclick="window.ventasModule.addToCart('${p.id}', this.previousElementSibling.value)" class="mt-1 px-2.5 py-1 bg-emerald-600 hover:bg-emerald-700 text-white rounded text-[10px] font-bold">
                  + Agregar
                </button>
              </div>
            </div>
          `;
        }).join('');
      });
    }

    if (discountInput) {
      discountInput.addEventListener('input', (e) => {
        discountPct = Math.min(100, Math.max(0, Number(e.target.value) || 0));
        window.ventasModule.recalcPOS();
      });
    }

    // Inicializar carro vacío en UI
    window.ventasModule.renderCart();
  },

  attachSalesListEvents() {
    const searchInput = document.getElementById('searchSalesInput');
    const statusSelect = document.getElementById('filterSaleStatus');

    const filterRows = () => {
      const q = (searchInput?.value || '').toLowerCase().trim();
      const st = statusSelect?.value || 'TODOS';
      const rows = document.querySelectorAll('#salesTableBody tr');

      rows.forEach(r => {
        const text = r.textContent.toLowerCase();
        const matchesQ = text.includes(q);
        const matchesSt = st === 'TODOS' || text.includes(st.toLowerCase());
        r.style.display = matchesQ && matchesSt ? '' : 'none';
      });
    };

    if (searchInput) searchInput.addEventListener('input', filterRows);
    if (statusSelect) statusSelect.addEventListener('change', filterRows);
  }
};

// Objeto global de acciones para Ventas
window.ventasModule = {
  async addToCart(productId, presentationId = '') {
    const prod = db.getProduct(productId);
    if (!prod) return;
    let componentAromas={}, requirements=[], aroma=null;
    if(isCombo(prod)||isTrackedAroma(prod)){
      try{
        requirements=isTrackedAroma(prod)?[directAromaRequirement(await loadAromaStock(),prod)]:comboRequirements(await loadComboAromaOptions(),prod.id);
        if(requirements.length){
          const content=document.createElement('div');
          content.innerHTML=comboAromaFields(requirements);
          if(!await salesDialog('Seleccionar aromas · '+prod.name,content,'Agregar combo'))return;
          componentAromas=readComboSelection(content);
          if(!componentAromas||!validComboSelection(requirements,componentAromas))return;
        }
      }catch(error){await salesDialog('No se pudo consultar los aromas',error.message);return;}
      if(window.app.currentRoute!=='ventas')return;
      if(isTrackedAroma(prod)){aroma=componentAromas[prod.id];componentAromas={};}
    }

    const priceLists = db.getPriceLists();
    const list = priceLists.find(pl => pl.id === selectedPriceListId);
    const factor = list ? list.margin_factor : 1.0;
    const presentation=posPresentations.find(form=>form.id===presentationId && form.product_id===productId);
    const unitFactor=Number(presentation?.factor || prod.sale_to_base_factor || 1);
    const basePrice=selectedCustomer?.cost_price_list_enabled
      ? (/^PROMO-/i.test(prod.sku || '') ? Number(prod.sale_price) : Number(prod.caviahue_cost || 0)*unitFactor)
      : Number(presentation?.price ?? prod.sale_price ?? 0)*(list?.discount_pct == null ? factor : 1-Number(list.discount_pct)/100);

    const existing = cartItems.find(it => it.product_id === productId && (it.presentation_id || '') === presentationId && selectionKey(it.componentAromas)===selectionKey(componentAromas)&&(it.aroma||null)===aroma);
    if (existing) {
      existing.quantity += 1;
    } else {
      cartItems.push({
        product_id: prod.id,
        presentation_id: presentationId || null,
        product_name: (presentation ? prod.name + ' · ' + presentation.name : prod.name)+(aroma?' · '+aroma:requirements.length?' · '+selectionLabel(requirements,componentAromas):''),
        aroma,
        componentAromas,
        sku: presentation?.code || prod.sku,
        unit_name: presentation?.name || prod.sale_unit || 'Unidad',
        factor_to_base: unitFactor,
        quantity: 1,
        unit_price: basePrice,
        unit_cost: Number(prod.caviahue_cost || 0)*unitFactor
      });
    }

    this.renderCart();
  },

  updateCartQty(index, qty) {
    const val = Number(qty);
    if (val <= 0) {
      cartItems.splice(index, 1);
    } else {
      cartItems[index].quantity = val;
    }
    this.renderCart();
  },

  removeFromCart(index) {
    cartItems.splice(index, 1);
    this.renderCart();
  },

  renderCart() {
    const tbody = document.getElementById('cartTableBody');
    const countBadge = document.getElementById('cartCountBadge');
    if (!tbody) return;

    if (countBadge) countBadge.textContent = `${cartItems.length} ítems`;

    if (cartItems.length === 0) {
      tbody.innerHTML = `
        <tr>
          <td colspan="7" class="py-8 text-center text-xs text-slate-400">
            <i data-lucide="shopping-bag" class="w-8 h-8 mx-auto mb-2 text-slate-300"></i>
            El carrito de ventas está vacío. Agregá productos para comenzar.
          </td>
        </tr>
      `;
      if (window.lucide) window.lucide.createIcons();
      this.recalcPOS();
      return;
    }

    tbody.innerHTML = cartItems.map((item, idx) => {
      const subtotal = item.quantity * item.unit_price;
      return `
        <tr class="hover:bg-slate-50 transition">
          <td class="py-2.5 px-3">
            <div class="font-bold text-slate-800 text-xs">${String(item.product_name).replace(/[&<>]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;'}[c]))}</div>
            <div class="text-[10px] text-slate-400 font-mono">${item.sku}</div>
          </td>
          <td class="py-2.5 px-3 text-slate-600">${item.unit_name}</td>
          <td class="py-2.5 px-3 text-center">
            <input type="number" min="1" value="${item.quantity}" onchange="window.ventasModule.updateCartQty(${idx}, this.value)" class="w-16 px-2 py-1 border border-slate-300 rounded text-center text-xs font-bold">
          </td>
          <td class="py-2.5 px-3 text-right font-medium text-slate-800">${Formatter.money(item.unit_price)}</td>
          <td class="py-2.5 px-3 text-right text-slate-500">${Formatter.money(item.unit_cost)}</td>
          <td class="py-2.5 px-3 text-right font-bold text-emerald-700">${Formatter.money(subtotal)}</td>
          <td class="py-2.5 px-3 text-center">
            <button onclick="window.ventasModule.removeFromCart(${idx})" class="text-rose-500 hover:text-rose-700 p-1">
              <i data-lucide="trash-2" class="w-3.5 h-3.5"></i>
            </button>
          </td>
        </tr>
      `;
    }).join('');

    if (window.lucide) window.lucide.createIcons();
    this.recalcPOS();
  },

  recalcPOS() {
    const rawSubtotal = cartItems.reduce((sum, it) => sum + (it.quantity * it.unit_price), 0);
    const rawCost = cartItems.reduce((sum, it) => sum + (it.quantity * it.unit_cost), 0);

    const discountAmount = rawSubtotal * (discountPct / 100);
    const netSubtotal = rawSubtotal - discountAmount;
    const vatAmount = netSubtotal * 0.21;
    const total = netSubtotal + vatAmount;

    const grossMargin = total - rawCost;
    const grossMarginPct = total > 0 ? (grossMargin / total) * 100 : 0;

    // Actualizar elementos visuales
    const elSub = document.getElementById('summarySubtotal');
    const elDisc = document.getElementById('summaryDiscountAmount');
    const elVat = document.getElementById('summaryVat');
    const elTot = document.getElementById('summaryTotal');
    const elCost = document.getElementById('summaryCost');
    const elMarg = document.getElementById('summaryMargin');
    const elMargPct = document.getElementById('summaryMarginPct');
    const btnConfirm = document.getElementById('btnConfirmSale');

    if (elSub) elSub.textContent = Formatter.money(rawSubtotal);
    if (elDisc) elDisc.textContent = `- ${Formatter.money(discountAmount)}`;
    if (elVat) elVat.textContent = Formatter.money(vatAmount);
    if (elTot) elTot.textContent = Formatter.money(total);
    if (elCost) elCost.textContent = Formatter.money(rawCost);
    if (elMarg) elMarg.textContent = Formatter.money(grossMargin);
    if (elMargPct) elMargPct.textContent = Formatter.percent(grossMarginPct);

    if (btnConfirm) {
      btnConfirm.disabled = cartItems.length === 0;
    }
  },

  async confirmSale() {
    if (cartItems.length === 0) {
      alert('Agregá al menos un producto a la venta.');
      return;
    }

    const payMethod = document.getElementById('posPaymentMethod')?.value || 'Efectivo';
    const notes = document.getElementById('posNotes')?.value || '';

    if(payMethod==='Pendiente de pago'&&!selectedCustomer){alert('Seleccioná un cliente registrado para dejar la venta pendiente.');return;}
    if(payMethod===INTERNAL_WITHDRAWAL_METHOD&&!selectedCustomer?.internal_withdrawal_enabled){alert('Seleccioná un cliente habilitado para retiro de titular.');return;}
    if(this.savingSale)return;
    // Validar límite de crédito si es en Cuenta Corriente
    if (payMethod === 'Cuenta Corriente') {
      if (!selectedCustomer) {
        alert('Para vender en Cuenta Corriente debés seleccionar un cliente registrado.');
        return;
      }
      if (!selectedCustomer.credit_account_enabled) {
        alert(`El cliente ${selectedCustomer.name} no tiene habilitada cuenta corriente.`);
        return;
      }
    }

    this.savingSale=true;
    try {
      if (discountPct !== 0) throw Error('Los descuentos requieren validación y todavía no están habilitados en la venta central.');
      const {STAYCLEAN_SUPABASE_URL,STAYCLEAN_PUBLISHABLE_KEY}=await import('../supabase_public.js');
      const token = getAdminSession()?.access_token;
      if (!token) throw Error('Iniciá sesión de personal desde Ventas antes de registrar una venta.');
      const requestId=this.pendingPosId||(this.pendingPosId=crypto.randomUUID());
      const response=await fetch(STAYCLEAN_SUPABASE_URL+'/rest/v1/rpc/stayclean_staff_record_sale',{method:'POST',headers:{apikey:STAYCLEAN_PUBLISHABLE_KEY,Authorization:'Bearer '+token,'Content-Type':'application/json'},body:JSON.stringify({p_sale:{request_id:requestId,customer_id:selectedCustomer?.id,customer_name:selectedCustomer?.name||'Consumidor Final',payment_method:payMethod,notes,items:cartItems.map(it=>({product_id:it.product_id||it.id,quantity:it.quantity,presentation_id:it.presentation_id,component_aromas:it.componentAromas||{},aroma:it.aroma||null}))}})});
      const sale=await response.json();
      if (!response.ok||!sale.success) throw Error(sale.message||'No se pudo registrar la venta');
      this.pendingPosId=null;
      cartItems=[];selectedCustomer=null;discountPct=0;
      window.app.showNotification(payMethod===INTERNAL_WITHDRAWAL_METHOD?'Retiro de titular registrado sin cobro. Stock descontado.':payMethod==='Pendiente de pago'?'Venta pendiente de pago registrada. Stock descontado.':'Venta central confirmada. Stock descontado en Supabase.', 'success');
      await this.refreshCentralSales();
      window.app.navigate('ventas');
    } catch(e) {alert('No se registró la venta: '+e.message);} finally {this.savingSale=false;}

  },

  showTicket(saleId) {
    const sale = db.getSale(saleId);
    if (!sale) return;

    return showSaleReceipt(localSaleRow(sale));
  },

  promptCancelSale(saleId) {
    const sale = db.getSale(saleId);
    if (!sale) return;

    if (confirm(`¿Estás seguro de anular la venta ${sale.sale_number}? Esta acción devolverá todos los productos al inventario y revertirá la deuda del cliente si fue en Cuenta Corriente.`)) {
      try {
        db.cancelSale(saleId);
        window.app.showNotification(`Venta ${sale.sale_number} anulada correctamente y stock restaurado.`, 'info');
        window.app.navigate('ventas');
      } catch (e) {
        alert(e.message);
      }
    }
  }
};





