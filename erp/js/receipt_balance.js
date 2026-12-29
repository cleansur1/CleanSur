import {isPaid,isPending} from './sale_payment.js?v=withdrawals-1';
export const receiptTotal=r=>Number(r.receipt_adjusted_total??r.total)||0;
export const receiptOriginal=r=>Number(r.receipt_original_total??r.total)||0;
export const receiptPaid=r=>isPaid(r)?Number(r.total)||0:0;
export const receiptBalance=r=>r.status==='COMPLETADA'&&(isPaid(r)||isPending(r))?Math.round((receiptTotal(r)-receiptPaid(r))*100)/100:0;
export const receiptAdjusted=r=>r.receipt_adjusted_total!=null;
