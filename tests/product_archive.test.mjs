import assert from 'node:assert/strict';
import {test} from 'node:test';
import {readFile} from 'node:fs/promises';

const source=(await readFile(new URL('../erp/js/views/productos.js',import.meta.url),'utf8'))
  .replace(/^import .*;\s*$/gm,'').replace('export const ProductosView','const ProductosView');
const appSource=await readFile(new URL('../erp/js/app.js',import.meta.url),'utf8');

function setup({active=true,ok=true,failed=false}={}) {
  let rows=[{id:'test-product',name:'Producto prueba',current_stock:22,active,publish_online:active,sale_unit:'rollo'}];
  const calls=[],notices=[],navigation=[],alerts=[],confirmations=[];
  const button={disabled:false};
  const window={app:{centralReadOnly:true,showNotification:(m,t)=>notices.push({m,t}),navigate:r=>navigation.push(r)}};
  const db={getProducts:()=>rows,getProduct:id=>rows.find(p=>p.id===id),centralSetTable:(table,data)=>{assert.equal(table,'products');rows=data}};
  const rpc=async(id,state)=>{calls.push({id,state});if(failed)throw Error('Operación pendiente');return {...rows[0],active:state,publish_online:false}};
  const modules=new Function('window','db','setCentralProductActive','confirm','alert','document',source+'\nreturn {module:window.productosModule,view:ProductosView};')(
    window,db,rpc,m=>{confirmations.push(m);return ok},m=>alerts.push(m),null);
  return {go:active=>modules.module.changeProductState('test-product',active,button),rows:()=>rows,calls,notices,navigation,alerts,confirmations,button};
}

test('Archivar conserva stock e identidad, oculta publicación y confirma',async()=>{
  const x=setup();await x.go(false);
  assert.deepEqual(x.calls,[{id:'test-product',state:false}]);
  assert.equal(x.rows()[0].current_stock,22);assert.equal(x.rows()[0].active,false);
  assert.equal(x.rows()[0].publish_online,false);assert.equal(x.rows()[0].id,'test-product');
  assert.match(x.confirmations[0],/Stock registrado: 22/);assert.deepEqual(x.navigation,['productos']);
});
test('Reactivar no publica ni cambia stock',async()=>{
  const x=setup({active:false});await x.go(true);
  assert.equal(x.rows()[0].active,true);assert.equal(x.rows()[0].publish_online,false);assert.equal(x.rows()[0].current_stock,22);
});
test('Cancelar no llama al servidor',async()=>{const x=setup({ok:false});await x.go(false);assert.equal(x.calls.length,0);assert.equal(x.rows()[0].active,true)});
test('Rechazo del servidor no modifica datos y vuelve a habilitar el botón',async()=>{
  const x=setup({failed:true});await x.go(false);assert.equal(x.rows()[0].active,true);assert.deepEqual(x.alerts,['Operación pendiente']);assert.equal(x.button.disabled,false);assert.equal(x.navigation.length,0);
});
test('Filtro predeterminado muestra activos y permite recuperar archivados',()=>{
  const controls={searchProdInput:{value:''},filterCategory:{value:'TODAS'},filterStockStatus:{value:'TODOS'},filterProductStatus:{value:'ACTIVOS'}};
  for(const c of Object.values(controls))c.addEventListener=(k,fn)=>c.change=fn;
  const rows=[true,false].map(active=>({style:{},textContent:'test',getAttribute:k=>k==='data-active'?String(active):'false'}));
  const doc={getElementById:id=>controls[id],querySelectorAll:()=>rows};
  const view=new Function('window','document',source+'\nreturn ProductosView;')({},doc);
  view.attachListFilters();assert.deepEqual(rows.map(r=>r.style.display),['','none']);
  controls.filterProductStatus.value='INACTIVOS';controls.filterProductStatus.change();assert.deepEqual(rows.map(r=>r.style.display),['none','']);
  assert.match(appSource,/productStateControl = app.currentRoute === 'productos'/);assert.match(appSource,/\|\| productStateControl \|\|/);
});
