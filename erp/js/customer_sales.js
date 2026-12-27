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
  if (isPaid(row)) return 'Pagado';
  if (isPending(row)) return 'Pendiente de pago';
  return 'Pago sin confirmar';
}
export function matchesPayment(row, filter) {
  if (filter === 'all') return true;
  if (!row.is_sale || row.status !== 'COMPLETADA') return false;
  return filter === 'paid' ? isPaid(row) : filter === 'pending' ? isPending(row) : filter === 'withdrawal' ? isInternalWithdrawal(row) : false;
}
export function customerTotals(rows) {
  return financialTotals(rows.filter(row => row.is_sale).map(row => ({...row, date: row.sale_date})));
}
export function localSaleRow(sale) {
  return {...sale, number: sale.sale_number, customer: sale.customer_name, sale_date: sale.date, is_sale: true};
}
