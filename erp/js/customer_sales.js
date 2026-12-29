import {receiptBalance,receiptTotal,receiptPaid} from './receipt_balance.js?v=1';
import { isPaid, isPending, isInternalWithdrawal, financialTotals } from './sale_payment.js?v=withdrawals-1';
import { isCancelled } from './views/archive.js?v=2';

export const escapeHtml = value => String(value ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
export const normalizeSearch = value => String(value ?? '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().trim();
export function matchesCustomer(row, query, customerId, customers = []) {
  if (customerId && String(row.customer_id) !== String(customerId)) return false;
  const customer = customers.find(c => c.id === row.customer_id);
  const haystack = normalizeSearch([row.customer, customer?.name, customer?.cuit_dni, customer?.phone, customer?.email].filter(Boolean).join(' '));
  return normalizeSearch(query).split(/\s+/).every(word => haystack.includes(word));
}
export function paymentLabel(row) {
  if (isCancelled(row.status)) return 'Anulado · No exigible';
  if (isInternalWithdrawal(row)) return 'Retiro de titular · Sin cobro';
  if (isPaid(row)) return receiptBalance(row)>0?'Saldo adicional pendiente':receiptBalance(row)<0?'Saldo a devolver':'Pagado';
  if (isPending(row)) return 'Pendiente de pago';
  return 'Pago sin confirmar';
}
export function matchesPayment(row, filter) {
  if (filter === 'all') return true;
  if (!row.is_sale || row.status !== 'COMPLETADA') return false;
  return filter === 'paid' ? isPaid(row)&&receiptBalance(row)===0 : filter === 'pending' ? isPending(row)||receiptBalance(row)>0 : filter === 'withdrawal' ? isInternalWithdrawal(row) : false;
}
export function customerTotals(rows) {
  const selected=rows.filter(row=>row.is_sale&&row.status==='COMPLETADA');
  const totals=financialTotals(selected.map(row=>({...row,date:row.sale_date})));
  const debts=selected.filter(row=>receiptBalance(row)>0);
  return {...totals,sales:selected.filter(row=>!isInternalWithdrawal(row)).reduce((n,r)=>n+receiptTotal(r),0),pending:debts.reduce((n,r)=>n+receiptBalance(r),0),pendingCount:debts.length,refund:selected.reduce((n,r)=>n+Math.max(0,-receiptBalance(r)),0)};
}
export function localSaleRow(sale) {
  return {...sale, number: sale.sale_number, customer: sale.customer_name, sale_date: sale.date, is_sale: true};
}
