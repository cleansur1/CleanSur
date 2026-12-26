import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {test} from 'node:test';
const source=(await readFile(new URL('../erp/js/views/productos.js',import.meta.url),'utf8'))
  .replace(/^import .*;\s*$/gm,'').replace('export const ProductosView','const ProductosView');

function setup({patch={}, invalid=false, fail=false, invalidResult=false}={}) {
  const values={sku:'TEST',barcode:'',brand:'',name:'Producto prueba',category_id:'cat',subcategory:'',supplier_id:'',
    description:'',purchase_unit:'rollo',sale_unit:'rollo',conversion_factor:'1',purchase_cost:'100',logistics_cost:'0',caviahue_cost:'100',
    target_margin:'40',sale_price:'150',wholesale_price:'0',current_stock:'22',min_stock:'3',max_stock:'50',warehouse_location:''};
  let current={id:'test-p',...values,current_stock:22,publish_online:false};
  const calls=[],navigation=[],notices=[];
  const button={disabled:false,textContent:'Guardar Cambios'},error={hidden:true,textContent:''};
  const form={initialValues:new Map(Object.entries(values)),initialPresentationValues:'[]',
    values:{...values,...patch},elements:invalid?[{willValidate:true,validity:{valid:false},name:'name',validationMessage:'Campo obligatorio',closest:()=>null}]:[],
    reportValidity:()=>!invalid,querySelector:s=>s==='[type="submit"]'?button:error,querySelectorAll:()=>[],setAttribute(){},removeAttribute(){}};
  const db={getProduct:()=>current,getProducts:()=>[current],getSuppliers:()=>[],centralSetTable:(t,r)=>{if(t==='products')current=r[0]}};
  const window={app:{centralReadOnly:true,navigate:r=>navigation.push(r),showNotification:(m,t)=>notices.push({m,t})}};
  const saveCentralProductForm=async(id,changes,supplier,stock)=>{calls.push({type:'form',id,changes,supplier,stock});if(fail)throw Error('Error de Supabase');return invalidResult?{}:{product:{...current,...changes}}};
  const editCentralProduct=async(id,changes,stock)=>{calls.push({type:'edit',id,changes,stock});return {...current,...changes}};
  const run=new Function('db','window','FormData','saveCentralProductForm','editCentralProduct','readCentral',source+'\nreturn window.productosModule;')(
    db,window,class{constructor(f){this.data=new Map(Object.entries(f.values))}get(k){return this.data.get(k)??null}has(k){return this.data.has(k)}},
    saveCentralProductForm,editCentralProduct,async()=>[]);
  return {run:()=>run.saveProductForm({target:form,preventDefault(){}},'test-p'),calls,navigation,notices,button,error};
}
test('Publicar producto envía solo el cambio de publicación, sin modificar stock',async()=>{
  const x=setup({patch:{publish_online:'on'}});await x.run();
  assert.deepEqual(x.calls,[{type:'form',id:'test-p',changes:{publish_online:true},supplier:null,stock:22}]);
  assert.deepEqual(x.navigation,['productos']);assert.equal(x.button.disabled,false);
});
test('Modificar precio usa el RPC de edición y mantiene stock',async()=>{
  const x=setup({patch:{sale_price:'175'}});await x.run();
  assert.deepEqual(x.calls,[{type:'edit',id:'test-p',changes:{sale_price:175},stock:22}]);
  assert.deepEqual(x.navigation,['productos']);
});
test('Validación inválida muestra motivo y no envía cambios',async()=>{
  const x=setup({invalid:true});await x.run();assert.equal(x.calls.length,0);assert.equal(x.error.hidden,false);assert.match(x.error.textContent,/Campo obligatorio/);
});
test('Error del servidor queda visible y reestablece botón',async()=>{
  const x=setup({patch:{publish_online:'on'},fail:true});await x.run();
  assert.equal(x.error.hidden,false);assert.match(x.error.textContent,/Error de Supabase/);assert.equal(x.button.disabled,false);assert.equal(x.navigation.length,0);
});
test('Respuesta sin producto no se informa como guardada',async()=>{
  const x=setup({patch:{publish_online:'on'},invalidResult:true});await x.run();assert.match(x.error.textContent,/no confirmó/);assert.equal(x.navigation.length,0);
});
test('Sin cambios muestra aviso y no escribe',async()=>{
  const x=setup();await x.run();assert.equal(x.calls.length,0);assert.ok(x.notices.some(n=>n.m==='No hay cambios para guardar.'));
});
