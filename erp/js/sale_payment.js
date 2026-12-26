// Shared financial classification: never infer payment from sale/delivery status.
export const INTERNAL_WITHDRAWAL_METHOD = 'Retiro de titular / Consumo propio';
export const isInternalWithdrawal = s => String(s.payment_status||'').toUpperCase()==='NO_APLICA' || s.payment_method===INTERNAL_WITHDRAWAL_METHOD;
export const isPaid = s => !isInternalWithdrawal(s) && ['PAGADO','PAGADA','COBRADO','COBRADA','APROBADO','APROBADA'].includes(String(s.payment_status||'').toUpperCase());
export const isPending = s => !isInternalWithdrawal(s) && String(s.payment_status||'').toUpperCase()==='PENDIENTE';
export function financialTotals(sales, from='', to='') {
  const complete=sales.filter(s=>s.status==='COMPLETADA');
  const within=d=>(!from||d>=from)&&(!to||d<=to);
  const withdrawals=complete.filter(s=>within(s.date||'')&&isInternalWithdrawal(s));
  const selected=complete.filter(s=>within(s.date||'')&&!isInternalWithdrawal(s));
  const sum=rows=>rows.reduce((n,s)=>n+(Number(s.total)||0),0);
  const pending=selected.filter(isPending), paid=selected.filter(isPaid);
  return {withdrawals:sum(withdrawals),withdrawalCount:withdrawals.length,sales:sum(selected),paid:sum(paid),pending:sum(pending),unknown:sum(selected.filter(s=>!isPaid(s)&&!isPending(s))),
    received:sum(complete.filter(s=>isPaid(s)&&within(s.paid_on||s.date||''))),
    pendingCount:pending.length,customers:new Set(pending.map(s=>s.customer_id).filter(Boolean)).size,
    unidentified:pending.filter(s=>!s.customer_id).length,legacyPending:pending.filter(s=>!s.payment_revision).length};
}
export const paymentDateToday=()=>new Intl.DateTimeFormat('en-CA',{timeZone:'America/Argentina/Buenos_Aires',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date());
