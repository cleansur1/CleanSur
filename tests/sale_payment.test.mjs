import assert from 'node:assert/strict';
import {financialTotals,isPaid,isPending} from '../erp/js/sale_payment.js';
const s=[{status:'COMPLETADA',date:'2026-12-24',paid_on:'2026-12-26',payment_status:'PAGADO',total:100}, {status:'COMPLETADA',date:'2026-12-26',payment_status:'PENDIENTE',customer_id:'x',total:200,payment_revision:1}, {status:'COMPLETADA',date:'2026-12-26',payment_status:'PENDIENTE',customer_id:'x',total:50,payment_revision:0},{status:'ANULADA',date:'2026-12-26',payment_status:'PENDIENTE',total:1000}];
const t=financialTotals(s,'2026-12-26','2026-12-26');assert.equal(t.sales,250);assert.equal(t.pending,250);assert.equal(t.received,100);assert.equal(t.customers,1);assert.equal(t.legacyPending,1);assert.equal(t.paid,0);
assert(isPaid({payment_status:'PAGADA'}));assert(!isPaid({status:'COMPLETADA'}));assert(isPending({payment_status:'PENDIENTE'}));console.log('PASS: financial totals and collection dates');
