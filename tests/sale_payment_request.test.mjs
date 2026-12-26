import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
const code=await readFile(new URL('../erp/js/sale_payment_request.js',import.meta.url),'utf8');
const {saveSalePayment}=await import('data:text/javascript;base64,'+Buffer.from(code).toString('base64'));
const payload={p_number:'TEST',p_expected_revision:0,p_expected_status:'PENDIENTE',p_status:'PAGADO',p_method:'Efectivo',p_paid_on:'2026-12-26',p_customer_id:null};
const response=(status,data)=>({status,ok:status>=200&&status<300,json:async()=>data});
const lost=()=>{throw new TypeError('Failed to fetch')};
const pending={payment_revision:0,payment_status:'PENDIENTE'};
const paid={payment_revision:1,payment_status:'PAGADO',payment_method:'Efectivo',paid_on:'2026-12-26'};
function fixture(steps){let token='first';let calls=[];let refreshed=0;let restored=0;return {calls,counts:()=>[refreshed,restored],options:{url:'https://example.invalid',key:'test',getToken:()=>token,refresh:async()=>{refreshed++;},restore:async()=>{restored++;token='second'},fetcher:async(url,init)=>{calls.push([url,init]);const next=steps.shift();assert.notEqual(next,undefined);return typeof next==='function'?next():next;}}}}
test('uses fresh session and confirms successful save',async()=>{const f=fixture([response(200,{success:true})]);assert.deepEqual(await saveSalePayment(payload,f.options),{success:true});assert.equal(f.calls.length,1);assert.deepEqual(f.counts(),[1,0]);});
test('refreshes expired authorization before retrying',async()=>{const f=fixture([response(401,{}),response(200,{success:true})]);await saveSalePayment(payload,f.options);assert.equal(f.calls[1][1].headers.Authorization,'Bearer second');assert.deepEqual(f.counts(),[1,1]);});
test('lost response with already saved payment does not repeat write',async()=>{const f=fixture([lost,response(200,[paid])]);assert.deepEqual(await saveSalePayment(payload,f.options),{success:true,reconciled:true});assert.equal(f.calls.length,2);assert.match(f.calls[1][0],/sales\?/);});
test('lost response with unchanged revision retries once',async()=>{const f=fixture([lost,response(200,[pending]),response(200,{success:true})]);assert.deepEqual(await saveSalePayment(payload,f.options),{success:true});assert.deepEqual(f.calls.map(c=>c[1].method||'GET'),['POST','GET','POST']);});
test('unknown outcome does not blindly retry',async()=>{const f=fixture([lost,lost]);await assert.rejects(saveSalePayment(payload,f.options),/no se pudo verificar/);assert.equal(f.calls.length,2);});
test('known database rejection is shown without retry',async()=>{const f=fixture([response(400,{message:'Caja cerrada'})]);await assert.rejects(saveSalePayment(payload,f.options),/Caja cerrada/);assert.equal(f.calls.length,1);});
test('concurrent edit is not overwritten',async()=>{const f=fixture([lost,response(200,[{payment_revision:2,payment_status:'PENDIENTE'}])]);await assert.rejects(saveSalePayment(payload,f.options),/La venta cambió/);assert.equal(f.calls.length,2);});
