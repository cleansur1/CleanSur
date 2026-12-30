import { bindPasswordVisibility } from './password-visibility.js?v=1';
// Controlador Principal & Router para Limpieza Caviahue ERP v6.0
import { orderAlertRequest, setupOrderPush, stopOrderPush, markOrderReviewed } from './order_alerts.js';
import { salesDialog } from './views/sales_dialog.js?v=store-account-1';
import { Formatter } from './models.js';
import { db } from './db.js';
import { signInAdmin, signOutAdmin, restoreAdminSession, refreshAdminSession } from './supabase_admin.js';
import { readCentral, readCentralDashboard, centralTables } from './supabase_erp_adapter.js?v=order-alert-1';
import { DashboardView } from './views/dashboard.js?v=weighted-sales-margin-1';
import { VentasView } from './views/ventas.js?v=receipt-edit-1';
import { ComprasView } from './views/compras.js?v=product-status-1';
import { ProductosView } from './views/productos.js?v=product-status-1';
import { StockView } from './views/stock.js?v=product-status-1';
import { PreciosView } from './views/precios.js?v=6.0';
import { ClientesView } from './views/clientes.js?v=aroma-stock-1';
import { CuentasCorrientesView } from './views/cuentas_corrientes.js?v=6.0';
import { ComparadorView } from './views/comparador.js?v=product-status-1';
import { ReposicionView } from './views/reposicion.js?v=product-status-1';
import { EstacionalidadView } from './views/estacionalidad.js?v=6.0';
import { GastosView } from './views/gastos.js?v=6.0';
import { OrdenesCompraView } from './views/ordenes_compra.js?v=commercial-presentations-1';
import { ReportesView } from './views/reportes.js?v=actual-combo-cost-1';
import { AuditoriaView } from './views/auditoria.js?v=6.0';
import { ConfiguracionView } from './views/configuracion.js?v=6.0';
import { UsuariosView } from './views/usuarios.js?v=6.1';
import { OcrFacturasView } from './views/ocr_facturas.js?v=invoice-dialogs-1';
import { CajaView } from './views/caja.js?v=receivables-1';
import { ArcaView } from './views/arca.js?v=pos-transfer-invoice-1';
import { TiendaView } from './views/tienda.js?v=product-status-1';

class App {
  constructor() {
    this.currentRoute = 'dashboard';
    this.routeParams = {};
    this.views = {
      dashboard: DashboardView,
      ventas: VentasView,
      pedidos: VentasView,
      caja: CajaView,
      arca: ArcaView,
      compras: ComprasView,
      ocr_facturas: OcrFacturasView,
      productos: ProductosView,
      stock: StockView,
      precios: PreciosView,
      clientes: ClientesView,
      cuentas_corrientes: CuentasCorrientesView,
      proveedores: ComparadorView,
      comparador: ComparadorView,
      ordenes_compra: OrdenesCompraView,
      gastos: GastosView,
      reposicion: ReposicionView,
      estacionalidad: EstacionalidadView,
      reportes: ReportesView,
      tienda: TiendaView,
      usuarios: UsuariosView,
      auditoria: AuditoriaView,
      configuracion: ConfiguracionView
    };
  }

  init() {
    // Normalización comercial V2 automática e idempotente (con snapshot de respaldo previo)
    try {
      if (!this.centralReadOnly) db.runDataNormalizations();
    } catch (normErr) {
      console.warn('Advertencia en normalización V2:', normErr);
    }

    this.setupNavigation();
    this.setupGlobalSearch();
    this.updateUserHeader();
    this.applyRolePermissions();
    this.navigate('dashboard');

    // Manejar atajo de teclado Ctrl+K
    window.addEventListener('keydown', (e) => {
      if ((e.ctrlKey || e.metaKey) && e.key === 'k') {
        e.preventDefault();
        this.openGlobalSearch();
      }
    });
  }

  applyRolePermissions() {
    const user = db.getCurrentUser();
    document.querySelectorAll('.nav-link').forEach(link => {
      const route = link.getAttribute('data-route');
      const hasAccess = db.hasPermission(route);
      const li = link.closest('li');
      if (li) {
        if (!hasAccess && route !== 'dashboard') {
          li.style.display = 'none';
        } else {
          li.style.display = '';
        }
      }
    });
  }

  navigate(route, params = {}) {
    // Unificar ocr_facturas dentro de la pestaña compras
    if (route === 'ocr_facturas') {
      route = 'compras';
      params = { ...params, action: 'ocr' };
    }
    if (!this.views[route]) {
      route = 'dashboard';
    }

    // Verificar permisos del rol
    if (!db.hasPermission(route) && route !== 'dashboard') {
      const u = db.getCurrentUser();
      alert(`Acceso denegado: Tu perfil (${u.role}) no tiene permisos para acceder al módulo "${route}".`);
      route = 'dashboard';
    }

    this.currentRoute = route;
    this.routeParams = params;

    // Actualizar sidebar activo con identidad StayClean
    document.querySelectorAll('.nav-link').forEach(link => {
      const target = link.getAttribute('data-route');
      if (target === route) {
        link.className = 'nav-link flex items-center gap-3 px-3 py-2 rounded-lg text-xs font-semibold bg-[#0E3A6B] text-white shadow-md border-l-4 border-[#4EA1DD]';
      } else {
        link.className = 'nav-link flex items-center gap-3 px-3 py-2 rounded-lg text-xs font-medium text-slate-300 hover:bg-[#0E3A6B]/40 hover:text-white transition';
      }
    });

    // Cerrar sidebar móvil si está abierto
    const mobileSidebar = document.getElementById('sidebar');
    if (window.innerWidth < 1024 && mobileSidebar && !mobileSidebar.classList.contains('-translate-x-full')) {
      mobileSidebar.classList.add('-translate-x-full');
      document.getElementById('btnMobileMenu')?.setAttribute('aria-expanded', 'false');
    }

    // Renderizar vista
    const mainContainer = document.getElementById('mainContent');
    if (mainContainer) {
      mainContainer.innerHTML = '';
      try {
        this.views[route].render(mainContainer, params);
        window.scrollTo(0, 0);
      } catch (err) {
        console.error(`Error renderizando la vista ${route}:`, err);
        mainContainer.innerHTML = `
          <div class="p-6 bg-rose-50 border border-rose-200 rounded-xl text-rose-800 shadow-sm">
            <div class="flex items-center gap-3 mb-3">
              <span class="w-8 h-8 rounded-lg bg-rose-600 text-white flex items-center justify-center font-bold">!</span>
              <div>
                <h3 class="font-bold text-base">Error al cargar el módulo "${route}"</h3>
                <p class="text-xs text-rose-600">Se produjo una excepción durante la inicialización de esta pantalla.</p>
              </div>
            </div>
            <div class="text-xs font-mono bg-white p-3 rounded-lg border border-rose-200 text-slate-800 break-all mb-4">
              ${err.message || err}
            </div>
            <div class="flex gap-2">
              <button onclick="window.location.reload()" class="px-4 py-2 bg-rose-600 hover:bg-rose-700 text-white rounded-lg text-xs font-semibold shadow-sm transition">
                Recargar Sistema (F5)
              </button>
              <button onclick="window.app.navigate('dashboard')" class="px-4 py-2 bg-white border border-rose-200 text-rose-700 rounded-lg text-xs font-semibold hover:bg-rose-50 transition">
                Ir al Dashboard
              </button>
            </div>
          </div>
        `;
      }
    }
  }

  setupNavigation() {
    document.querySelectorAll('.nav-link').forEach(link => {
      link.addEventListener('click', (e) => {
        e.preventDefault();
        const route = link.getAttribute('data-route');
        this.navigate(route);
      });
    });

    const header = document.getElementById('erpHeader');
    const toggles = [...header.querySelectorAll('[data-header-toggle]')];
    const setMenu = (toggle, open) => {
      toggle.setAttribute('aria-expanded', String(open));
      document.getElementById(toggle.getAttribute('aria-controls')).hidden = !open;
    };
    header.addEventListener('click', event => {
      const toggle = event.target.closest('[data-header-toggle]');
      const open = toggle?.getAttribute('aria-expanded') === 'false';
      toggles.forEach(button => setMenu(button, button === toggle && open));
    });
    document.addEventListener('click', event => {
      if (!header.contains(event.target)) toggles.forEach(button => setMenu(button, false));
    });
    header.addEventListener('keydown', event => {
      if (event.key !== 'Escape') return;
      const open = toggles.find(button => button.getAttribute('aria-expanded') === 'true');
      if (open) {
        setMenu(open, false);
        open.focus();
      }
    });

    const menuBtn = document.getElementById('btnMobileMenu');
    const sidebar = document.getElementById('sidebar');
    if (menuBtn && sidebar) {
      menuBtn.addEventListener('click', () => {
        const closed = sidebar.classList.toggle('-translate-x-full');
        menuBtn.setAttribute('aria-expanded', String(!closed));
      });
      document.getElementById('btnCloseMobileMenu')?.addEventListener('click', () => {
        sidebar.classList.add('-translate-x-full');
        menuBtn.setAttribute('aria-expanded', 'false');
        menuBtn.focus();
      });
    }
  }

  updateUserHeader() {
    const user = db.getCurrentUser();
    const nameEl = document.getElementById('headerUserName');
    const roleEl = document.getElementById('headerUserRole');
    const avatarEl = document.getElementById('headerUserAvatar');

    if (nameEl) nameEl.textContent = user.name;
    if (roleEl) roleEl.textContent = user.role;
    if (avatarEl) {
      const initials = user.name.split(' ').map(n => n[0]).join('').substring(0, 2).toUpperCase();
      avatarEl.textContent = initials;
    }
  }

  showNotification(message, type = 'info') {
    const toast = document.createElement('div');
    let bg = 'bg-slate-900 text-white border-slate-700';
    if (type === 'success') bg = 'bg-emerald-700 text-white border-emerald-600';
    if (type === 'error') bg = 'bg-rose-700 text-white border-rose-600';

    toast.className = `fixed bottom-5 right-5 z-50 px-4 py-3 rounded-xl border shadow-xl text-xs font-medium flex items-center gap-2 animate-bounce-in ${bg}`;
    toast.innerHTML = `
      <i data-lucide="${type === 'success' ? 'check-circle' : 'info'}" class="w-4 h-4"></i>
      <span>${message}</span>
    `;
    document.body.appendChild(toast);

    if (window.lucide) window.lucide.createIcons();

    setTimeout(() => {
      toast.classList.add('opacity-0', 'transition-opacity', 'duration-300');
      setTimeout(() => toast.remove(), 300);
    }, 3500);
  }

  setupGlobalSearch() {
    const modal = document.getElementById('globalSearchModal');
    const input = document.getElementById('globalSearchInput');
    const results = document.getElementById('globalSearchResults');

    if (input) {
      input.addEventListener('input', (e) => {
        const q = e.target.value.toLowerCase().trim();
        if (q.length === 0) {
          results.innerHTML = '<div class="p-6 text-center text-xs text-slate-400">Escribí para buscar productos, clientes, ventas...</div>';
          return;
        }

        const products = db.getProducts().filter(p => String(p.name || '').toLowerCase().includes(q) || String(p.sku || '').toLowerCase().includes(q));
        const purchases = db.getPurchases().filter(p => String(p.invoice_number || '').toLowerCase().includes(q) || String(p.supplier_name || '').toLowerCase().includes(q));
        const customers = db.getCustomers().filter(c => String(c.name || '').toLowerCase().includes(q) || (c.cuit_dni && c.cuit_dni.includes(q)));
        const sales = db.getSales().filter(s => String(s.sale_number || '').toLowerCase().includes(q) || String(s.customer_name || '').toLowerCase().includes(q));

        let html = '';
        if (products.length > 0) {
          html += '<div class="p-2 text-[10px] font-bold uppercase text-slate-400">Artículos (por Código o Descripción)</div>';
          products.slice(0, 6).forEach(p => {
            html += `
              <div onclick="window.app.navigate('productos', { viewId: '${p.id}' }); window.app.closeGlobalSearch();" class="p-2.5 hover:bg-slate-50 rounded-lg cursor-pointer flex justify-between items-center text-xs">
                <div>
                  <span class="font-mono font-bold text-blue-800 bg-blue-50 px-1.5 py-0.5 rounded mr-2">${p.sku}</span>
                  <span class="font-bold text-slate-800">${p.name}</span>
                </div>
                <span class="font-bold text-emerald-700">Stock: ${p.current_stock} ${p.base_unit || 'u.'}</span>
              </div>
            `;
          });
        }

        if (purchases.length > 0) {
          html += '<div class="p-2 text-[10px] font-bold uppercase text-slate-400 mt-2">Facturas de Compra</div>';
          purchases.slice(0, 4).forEach(pur => {
            html += `
              <div onclick="window.app.navigate('compras', { supplier_id: '${pur.supplier_id}' }); window.app.closeGlobalSearch();" class="p-2.5 hover:bg-slate-50 rounded-lg cursor-pointer flex justify-between items-center text-xs">
                <div>
                  <span class="font-mono font-bold text-slate-900">${pur.invoice_number}</span>
                  <span class="text-slate-600 ml-2 font-semibold">${pur.supplier_name}</span>
                </div>
                <span class="font-bold text-blue-700">$ ${(Number(pur.total_final) || 0).toLocaleString('es-AR', { minimumFractionDigits: 2 })}</span>
              </div>
            `;
          });
        }

        if (customers.length > 0) {
          html += '<div class="p-2 text-[10px] font-bold uppercase text-slate-400 mt-2">Clientes</div>';
          customers.slice(0, 4).forEach(c => {
            html += `
              <div onclick="window.app.navigate('clientes', { viewId: '${c.id}' }); window.app.closeGlobalSearch();" class="p-2.5 hover:bg-slate-50 rounded-lg cursor-pointer flex justify-between items-center text-xs">
                <div>
                  <span class="font-bold text-slate-800">${c.name}</span>
                  <span class="text-slate-400 ml-2 text-[11px]">${c.customer_type}</span>
                </div>
                <span class="text-indigo-600 font-semibold text-[11px]">${c.phone || ''}</span>
              </div>
            `;
          });
        }

        if (sales.length > 0) {
          html += '<div class="p-2 text-[10px] font-bold uppercase text-slate-400 mt-2">Ventas</div>';
          sales.slice(0, 3).forEach(s => {
            html += `
              <div onclick="window.ventasModule.showTicket('${s.id}'); window.app.closeGlobalSearch();" class="p-2.5 hover:bg-slate-50 rounded-lg cursor-pointer flex justify-between items-center text-xs">
                <span class="font-mono font-bold text-slate-800">${s.sale_number} - ${s.customer_name}</span>
                <span class="font-bold text-slate-900">$ ${s.total.toFixed(2)}</span>
              </div>
            `;
          });
        }

        if (html === '') {
          html = '<div class="p-6 text-center text-xs text-rose-500">No se encontraron resultados coincidentes.</div>';
        }

        results.innerHTML = html;
      });
    }
  }

  openGlobalSearch() {
    const modal = document.getElementById('globalSearchModal');
    const input = document.getElementById('globalSearchInput');
    if (modal) modal.classList.remove('hidden');
    if (input) {
      input.value = '';
      input.focus();
    }
    if (window.lucide) window.lucide.createIcons();
  }

  closeGlobalSearch() {
    const modal = document.getElementById('globalSearchModal');
    if (modal) modal.classList.add('hidden');
  }


}

export const app = new App();
window.app = app;

// Modo central de validación: reutiliza las 22 pantallas originales sin escrituras locales.
// Activación explícita: index.html?central=1. No es todavía el ERP transaccional.
async function startOrderAlerts() {
  const button = document.getElementById('new-orders-alert');
  const badge = button.querySelector('[data-order-count]');
  let loading = false;
  async function refresh() {
    if (document.hidden || loading) return;
    loading = true;
    try {
      const count = await orderAlertRequest('rpc/cleansur_count_unreviewed_orders', {});
      const label = count === 1 ? '1 pedido sin revisar' : `${count} pedidos sin revisar`;
      badge.hidden = count === 0;
      badge.textContent = count > 99 ? '99+' : String(count);
      button.setAttribute('aria-label', label);
      button.title = label;
      button.hidden = false;
    } catch {
      if (!button.hidden) button.title = 'Pedidos nuevos · actualización pendiente';
    } finally {
      loading = false;
    }
  }

  button.onclick = async () => {
    button.disabled = true;
    try {
      db.centralSetTable('orders', await readCentral('orders', { order: 'id.desc', limit: 1000 }));
      app.navigate('ventas', { action: 'prepare' });
    } catch {
      app.showNotification('No se pudieron actualizar los pedidos. Volvé a intentar.', 'error');
    } finally {
      button.disabled = false;
      refresh();
    }
  };
  document.addEventListener('visibilitychange', refresh);
  window.addEventListener('online', refresh);
  window.addEventListener('cleansur-order-reviewed', refresh);
  window.setInterval(refresh, 20_000);
  refresh();
}

async function openLinkedOrder() {
  const url = new URL(location.href);
  const id = url.searchParams.get('pedido');
  if (!id) return;
  try {
    const fields = 'id,order_number,customer_name,status,payment_method,items,total';
    const params = new URLSearchParams({ id: 'eq.' + id, select: fields, limit: '1' });
    const [order] = await orderAlertRequest('orders?' + params);
    if (!order) throw new Error('El pedido ya no está disponible.');
    app.navigate('ventas', { action: 'online' });
    const detail = document.createElement('div');
    const summary = document.createElement('p');
    summary.textContent = [order.customer_name, order.status, order.payment_method].filter(Boolean).join(' · ');
    const items = document.createElement('ul');
    items.className = 'my-3 space-y-1 border-y py-3';
    for (const item of Array.isArray(order.items) ? order.items : []) {
      const line = document.createElement('li');
      line.textContent = item.quantity + ' × ' + (item.product_name || item.name || item.product_id);
      items.append(line);
    }
    const total = document.createElement('strong');
    total.textContent = 'Total ' + Formatter.money(Number(order.total));
    detail.append(summary, items, total);
    const opened = salesDialog('Pedido ' + order.order_number, detail);
    markOrderReviewed(order.order_number).catch(() => app.showNotification('No se pudo marcar el pedido como revisado.', 'error'));
    url.searchParams.delete('pedido');
    history.replaceState(null, '', url);
    await opened;
  } catch (error) {
    app.showNotification(error.message, 'error');
  }
}

function bootCentralReadOnly() {
  window.setInterval(() => { refreshAdminSession().catch(() => {}); }, 4 * 60 * 1000);
  const shield = document.createElement('div');
  shield.id = 'central-access';
  shield.style.cssText = 'position:fixed;inset:0;z-index:99999;background:#f1f5f9;display:grid;place-items:center;font-family:system-ui';
  shield.innerHTML = '<form id="central-form" style="background:white;border-radius:16px;padding:32px;max-width:410px;width:90%;box-shadow:0 10px 35px #0002"><h2 style="font-size:23px;font-weight:800;color:#0e3a6b">CleanSur · Acceso al ERP</h2><p style="margin:12px 0;color:#475569">Ingresá con tu cuenta de CleanSur para acceder a ventas, compras e inventario.</p><input name="email" type="email" autocomplete="username" required placeholder="Correo" style="width:100%;padding:12px;margin:6px 0;border:1px solid #cbd5e1;border-radius:8px"><div style="position:relative;margin:6px 0"><input id="central-password" name="password" type="password" autocomplete="current-password" required placeholder="Contraseña" style="width:100%;padding:12px 48px 12px 12px;border:1px solid #cbd5e1;border-radius:8px"><button id="central-toggle-password" type="button" aria-label="Mostrar contraseña" aria-controls="central-password" style="position:absolute;right:1px;top:50%;transform:translateY(-50%);width:44px;height:44px;background:transparent;border:0;cursor:pointer;color:#475569;display:grid;place-items:center"></button></div><button style="background:#0e3a6b;color:white;padding:12px;border-radius:8px;width:100%;margin-top:12px">Ingresar</button><p id="central-error" role="alert" style="color:#b91c1c;margin-top:12px"></p></form>';
  document.body.append(shield);
  bindPasswordVisibility(document.getElementById('central-password'), document.getElementById('central-toggle-password'));
  document.getElementById('stayclean-boot-status')?.remove();
  const openCentralSession = async (restoredUser = null) => {
    const form = document.getElementById('central-form');
    const button = form.querySelector('button');
    const error = document.getElementById('central-error');
    button.disabled = true;
    error.textContent = '';
    try {
      const { user } = restoredUser ? {user:restoredUser} : await signInAdmin(form.elements.email.value, form.elements.password.value);
      const names = [...Object.keys(centralTables),'arca_config','arca_invoices','seasons','users','cost_history'];
      const values = await Promise.all(names.map(async name => {
        try {
          const rows = await readCentral(centralTables[name] || name, {order:'id.asc',limit:10000});
          if (rows.length >= 10000) throw new Error('Límite de registros alcanzado en '+name);
          return rows;
        } catch (err) {
          if (['products','purchases','sales','inventory_movements'].includes(name)) throw err;
          console.warn('Tabla opcional no disponible:',name,err);
          return [];
        }
      }));
      const snapshot = Object.fromEntries(names.map((name,i)=>[name,values[i]]));
      // En el ERP original, ARCA es un objeto de configuración, no una lista.
      snapshot.arca_config = Array.isArray(snapshot.arca_config) ? (snapshot.arca_config[0] || {}) : {};
      // Estas dos tablas no tienen fecha created_at, pero sí se consultan por ID.
      // Nunca sobrescribir los datos remotos desde una pantalla local.
      const centralDashboard = await readCentralDashboard();
      const loadedProducts = snapshot.products?.length || 0;
      const loadedStock = (snapshot.products || []).reduce((sum, p) => sum + Number(p.current_stock || 0), 0);
      const loadedPurchases = snapshot.purchases?.length || 0;
      if (loadedProducts === 0) throw new Error('No se cargaron productos desde Supabase. No se usará el stock local como reemplazo.');
      console.info('StayClean central cargado:', {productos:loadedProducts,stock:loadedStock,compras:loadedPurchases});
      // Mantener en memoria, sin escribir ni sobrescribir el respaldo local.
      db.getTable = name => structuredClone(snapshot[name] ?? []);
      db.saveTable = () => { throw new Error('Operación local bloqueada: usá la transacción central autorizada'); };
      db.centralSetTable = (name, rows) => { snapshot[name] = structuredClone(rows); };
      db.logAudit = () => {};
      const displayKey = 'cleansur-erp-display-profile:' + user.id;
      const displayProfile = db.getUsers().find(profile =>
        profile.id === 'usr-admin' && profile.name === 'Federico Eumann' && profile.active !== false);
      let useDisplayProfile = false;
      try { useDisplayProfile = localStorage.getItem(displayKey) === 'federico'; } catch {}
      app.activateCentralDisplayProfile = profileId => {
        if (!displayProfile || profileId !== displayProfile.id) return false;
        useDisplayProfile = true;
        try { localStorage.setItem(displayKey, 'federico'); } catch {}
        return true;
      };
      app.centralDisplayProfileId = displayProfile?.id;
      db.getCurrentUser = () => ({
        id: useDisplayProfile && displayProfile ? displayProfile.id : 'central-staff',
        name: useDisplayProfile && displayProfile ? displayProfile.name : 'Personal StayClean',
        role: 'ADMINISTRADOR',
        permissions: new Proxy({}, {get:()=>true})
      });
      db.hasPermission = () => true;
      db.runDataNormalizations = () => {};
      app.centralReadOnly = true;
      app.centralDashboard = centralDashboard;
      shield.remove();
      app.init();
      startOrderAlerts();
      void setupOrderPush(app.showNotification.bind(app));
      void openLinkedOrder();
      // Mostrar el cierre de sesión dentro del menú de perfil.
      const exit = document.createElement('button');
      exit.type = 'button';
      exit.textContent = 'Cerrar sesión';
      exit.setAttribute('aria-label', 'Cerrar sesión de CleanSur');
      exit.className = 'block w-full rounded-lg px-3 py-2 text-left font-semibold text-[#0E3A6B] hover:bg-slate-100';
      exit.onclick = async () => { await stopOrderPush().catch(() => {}); await signOutAdmin(); location.reload(); };
      document.getElementById('erpProfileMenu').append(exit);
      // Bloqueo de controles de escritura: navegación permitida, formularios y acciones no.
      document.addEventListener('click', e => {
        if (e.target.closest('dialog form[method=dialog], [data-cs-modal-close]') || e.target.closest('#central-access') || e.target === exit || e.target.closest('.nav-link, #btnMobileMenu, #btnCloseMobileMenu, #btnInstallPWA, #new-orders-alert, #order-push-settings, #erpSearch, #erpHeader [data-header-toggle]')) return;
        const control = e.target.closest('button, input[type=submit], a[onclick], [role=button]');
        if (control) {
          const handler = control.getAttribute('onclick') || '';
          const safeNavigation = handler.includes('window.app.navigate(');
          const stockControl = app.currentRoute === 'stock' && ['openAdjustModal(', 'onAdjustProductChange(', 'switchTab('].some(method => handler.includes('window.stockModule.' + method));
          const ocrReadControl = app.currentRoute === 'compras' && (
            control.closest('#ocr-dropzone, #ocr-file-input, #btn-toggle-image, #btn-add-ocr-row, #btn-confirm-ocr-purchase, #btn-merge-efa-pages') ||
            control.classList.contains('btn-remove-ocr-row')
          );
          const purchaseControl = app.currentRoute === 'compras' && (
            control.matches('[data-purchase-line], #btnConfirmPurchase, #openPurchaseNewProduct, #purchaseNewProductForm button, #openPurchaseNewSupplier, #purchaseNewSupplierForm button') || handler.startsWith('window.comprasModule.removeItem(') ||
            /^window\.comprasModule\.(viewCentralPurchase|editCentralPurchase|cancelPurchase|setSupplierFilter|clearFilters)\(/.test(handler) ||
            control.matches('#centralPurchaseDetailModal .close-purchase-detail, #centralPurchaseDetailModal [data-edit-aromas]') ||
            control.closest('#centralPurchaseDetailModal [data-aroma-editor] form')
          );
          const supplierProfileControl = ['proveedores','comparador'].includes(app.currentRoute) &&
            control.matches('[data-supplier-edit], [data-supplier-invoices], #supplierProfileForm button');
          const profileControl = app.currentRoute === 'usuarios' && control.matches('[data-central-display-profile]');
          const storeControl = app.currentRoute === 'tienda' && control.matches('[data-copy-store-link], [data-store-category]');
          const priceControl = app.currentRoute === 'productos' && control.closest('#productForm');
          const productStateControl = app.currentRoute === 'productos' && control.matches('#mainContent [data-product-state-action]');
          const purchaseOrderControl = app.currentRoute === 'ordenes_compra' &&
            (control.matches('[data-purchase-order-control]') || control.closest('#purchaseOrderDialog'));
          const archiveControl = ['compras', 'ordenes_compra', 'ventas', 'pedidos'].includes(app.currentRoute) &&
            control.matches('#mainContent [data-archive-toggle], #mainContent [data-archive-id] [data-archive-action]');
          const fiscalControl = app.currentRoute === 'arca' &&
            control.matches('#mainContent [data-fiscal-refresh], #mainContent [data-fiscal-reconcile], #mainContent form[data-fiscal-sale] button[type="submit"], #mainContent form[data-fiscal-transfer] button[type="submit"]');
          const salesControl = ['ventas', 'pedidos'].includes(app.currentRoute) &&
            (control.matches('[data-new-sale], [data-retry-sales], [data-pos-add], #btnConfirmSale, [data-history-action]') ||
              handler.startsWith('window.pedidosModule.convertOrder(') || handler.startsWith('window.pedidosModule.cancelOrder(') || handler.startsWith('window.ventasModule.removeFromCart('));
          if ((app.currentRoute === "caja" && control.matches("[data-cash-action]")) || fiscalControl || archiveControl || salesControl || purchaseOrderControl || safeNavigation || (app.currentRoute === 'clientes' && control.matches('[data-customer-credit], [data-customer-withdrawal], [data-save-cost-list], [data-retry-sales], [data-history-action="view"]')) || supplierProfileControl || profileControl || storeControl || priceControl || productStateControl || stockControl || ocrReadControl || purchaseControl || (app.currentRoute === 'stock' && control.closest('#adjustStockModal'))) return;
          e.preventDefault(); e.stopImmediatePropagation();
          alert('Esta operación todavía no está habilitada en el ERP de CleanSur.');
        }
      }, true);
      document.addEventListener('submit', e => { if ((app.currentRoute === 'arca' && e.target.matches('#mainContent form[data-fiscal-sale], #mainContent form[data-fiscal-transfer]')) || e.target.matches('dialog form[method=dialog]') || (app.currentRoute === 'clientes' && e.target.matches('[data-central-customer-list-form]')) || (app.currentRoute === 'productos' && e.target.matches('#productForm')) || (app.currentRoute === 'compras' && e.target.matches('#purchaseNewProductForm, #purchaseNewSupplierForm')) || (['proveedores','comparador'].includes(app.currentRoute) && e.target.matches('#supplierProfileForm')) || (e.target.matches('#centralPurchaseDetailModal [data-aroma-editor] form') && app.currentRoute==='compras') || (e.target.closest('#adjustStockModal') && app.currentRoute==='stock') || (e.target.closest('#purchaseOrderDialog') && app.currentRoute==='ordenes_compra')) return; e.preventDefault(); e.stopImmediatePropagation(); }, true);
    } catch (err) {
      error.textContent = err.message || 'No se pudo iniciar la sesión';
      await signOutAdmin().catch(()=>{});
    } finally { button.disabled = false; }
  };
  document.getElementById('central-form').addEventListener('submit', async event => { event.preventDefault(); await openCentralSession(); });
  restoreAdminSession().then(restored => { if (restored?.user) openCentralSession(restored.user); });
}
function boot() {
  const mode = new URLSearchParams(location.search).get('central');
  if (mode === '1' || (mode !== '0' && ['fedeeumann.github.io', 'cleansur1.github.io'].includes(location.hostname))) {
    bootCentralReadOnly();
  } else {
    document.getElementById('stayclean-boot-status')?.remove();
    app.init();
  }
}
if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', boot);
else boot();





