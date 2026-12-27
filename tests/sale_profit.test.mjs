import test from 'node:test';
import assert from 'node:assert/strict';
import {saleProfit,saleItemCost} from '../erp/js/sale_profit.js';
const products=new Map([['bundle',{caviahue_cost:10913.34}],['dis',{caviahue_cost:1890}],['det',{caviahue_cost:1860}],['gel',{caviahue_cost:1970.23}],['glass',{caviahue_cost:2241.71}],['des',{caviahue_cost:2951.40}]]);
const part=(id,quantity_base=1)=>({product_id:id,quantity_base});
const combo=(replacement)=>({product_id:'bundle',quantity:1,quantity_base:1,components:[part('dis'),part('det'),part('gel'),part('glass'),part(replacement)]});
test('modified combo costs reflect delivered components, not standard recipe or stale stored combo total',()=>{
 assert.deepEqual(saleProfit({total:17000,total_cost:10913.34,items:[{...combo('dis'),total_cost:10913.34}]},products),{cost:9851.94,amount:7148.06,estimated:true});
 assert.deepEqual(saleProfit({total:17000,items:[combo('det')]},products),{cost:9821.94,amount:7178.06,estimated:true});
});
test('normal combo and multiple units use expanded base quantities exactly once',()=>{
 assert.equal(saleItemCost(combo('des'),products).cost,10913.34);
 const double={...combo('des'),quantity:2,components:combo('des').components.map(c=>({...c,quantity_base:2}))};
 assert.equal(saleItemCost(double,products).cost,21826.68);
});
test('preserves historical cost for ordinary products and sales, and component snapshots',()=>{
 assert.deepEqual(saleProfit({total:3000,total_cost:2000,items:[part('dis')]},products),{cost:2000,amount:1000,estimated:false});
 assert.deepEqual(saleItemCost({components:[{...part('dis'),total_cost:1500}]},products),{cost:1500,estimated:false});
 assert.equal(saleItemCost({product_id:'det',quantity:2,factor_to_base:3},products).cost,11160);
});
test('missing component cost never falls back to the recipe or counts as zero',()=>{
 assert.equal(saleProfit({total:17000,total_cost:10913.34,items:[combo('unknown')]},products),null);
 assert.equal(saleProfit({total:17000,items:[{...part('det',0)}]},products),null);
});
