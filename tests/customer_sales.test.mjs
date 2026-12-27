import test from 'node:test';
import assert from 'node:assert/strict';
import { matchesCustomer, matchesPayment, paymentLabel, customerTotals, localSaleRow, escapeHtml } from '../erp/js/customer_sales.js';
import { buildOrderRemito } from '../erp/js/order_remito.js';
const customer = {id:'1', name:'Stephanie Huglich', cuit_dni:'12345', phone:'2991234'};
const base = {is_sale:true, customer_id:'1', customer:'Huglich Stephanie', status:'COMPLETADA', sale_date:'2026-12-27'};
const paid={...base,payment_status:'PAGADO',total:100};
const pending={...base,payment_status:'PENDIENTE',total:200,payment_revision:1};
const withdrawal={...base,payment_status:'NO_APLICA',total:300};
const cancelled={...pending,status:'ANULADA',total:500};
const order={...pending,is_sale:false,total:900};

test('filter by canonical ID and normalized search without confusing namesakes',()=>{
  assert(matchesCustomer(paid,'stéphanie huglich','1',[customer]));
  assert(matchesCustomer(paid,'12345','1',[customer]));
  assert(!matchesCustomer({...paid,customer_id:'2'},'stephanie','1',[customer]));
  assert(!matchesCustomer(paid,'another','',[customer]));
});
test('receivables exclude cancelled, non-sales and owner withdrawals',()=>{
  const t=customerTotals([paid,pending,withdrawal,cancelled,order]);
  assert.equal(t.sales,300); assert.equal(t.paid,100); assert.equal(t.pending,200);
  assert.equal(t.pendingCount,1); assert.equal(t.withdrawals,300);
  assert(matchesPayment(pending,'pending')); assert(matchesPayment(paid,'paid'));
  for(const row of [paid,withdrawal,cancelled,order]) assert(!matchesPayment(row,'pending'));
  assert.equal(paymentLabel(withdrawal),'Retiro de titular · Sin cobro');
  assert.equal(paymentLabel(cancelled),'Anulado · No exigible');
});
test('local receipt retains identifier and payment state',()=>{
  const row=localSaleRow({sale_number:'POS-123',customer_name:'Cliente',date:'2026-12-27',payment_status:'PAGADO'});
  assert.equal(row.number,'POS-123'); assert.equal(row.customer,'Cliente'); assert.equal(paymentLabel(row),'Pagado');
  assert.equal(escapeHtml('<script>'),'&lt;script&gt;');
});
test('letterhead supports receipt label and existing remito defaults',()=>{
  class FakePDF {
    constructor(){this.calls=[];this.pages=1;const proxy = new Proxy(this,{get:(t,p)=>p in t?t[p]:(...args)=>{t.calls.push([p,...args]);return proxy;}});return proxy;}
    splitTextToSize(v){return [v];}
    getNumberOfPages(){return this.pages;}
    addPage(){this.pages++;return this;}
  }
  const artwork=[new ArrayBuffer(0),new ArrayBuffer(0),new ArrayBuffer(0)];
  const order={number:'POS-123',date:'2026-12-27',status:'Pendiente de pago',items:[{product_name:'Producto',quantity:2,unit_price:100,subtotal:200}],total:200};
  const options={title:'Comprobante de venta',statusTitle:'Estado de pago',totalLabel:'Saldo pendiente',footer:'Comprobante comercial no fiscal.'};
  const doc=buildOrderRemito(FakePDF,order,{name:'Cliente'},artwork,options);
  for(const label of ['Comprobante de venta','Estado de pago','Saldo pendiente','27/12/2026','Comprobante comercial no fiscal.']) assert(doc.calls.some(c=>c[0]==='text'&&c[1]===label));
  const remito=buildOrderRemito(FakePDF,order,{name:'Cliente'},artwork);
  assert(remito.calls.some(c=>c[0]==='text'&&c[1]==='Remito del pedido'));
});
