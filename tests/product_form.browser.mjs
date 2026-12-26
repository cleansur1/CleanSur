import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {chromium} from 'playwright';

const source = (await readFile(new URL('../erp/js/views/productos.js', import.meta.url), 'utf8'))
  .replace(/^import .*;\s*$/gm, '')
  .replace('export const ProductosView', 'const ProductosView');

const browser = await chromium.launch({
  headless:true,
  ...(process.env.CHROMIUM_EXECUTABLE_PATH ? {executablePath:process.env.CHROMIUM_EXECUTABLE_PATH} : {})
});
try {
  const page = await browser.newPage();
  const errors=[];
  page.on('pageerror', error=>errors.push(error.message));
  await page.route('http://localhost:9876/**',route=>route.fulfill({contentType:'text/html',body:'<main id="main"></main>'}));
  await page.goto('http://localhost:9876/');
  await page.addScriptTag({content:`
    const product = {id:'test-p',sku:'TEST',name:'Producto prueba',category_id:'cat',sale_unit:'rollo',purchase_unit:'rollo',
      conversion_factor:1,purchase_cost:100,logistics_cost:0,caviahue_cost:100,target_margin:40,sale_price:150,
      wholesale_price:0,current_stock:22,min_stock:3,max_stock:50,publish_online:false};
    let products=[product];
    window.calls=[];window.notices=[];window.navigation=[];window.failSave=false;
    window.app={centralReadOnly:true,currentRoute:'productos',navigate:r=>window.navigation.push(r),showNotification:(m,t)=>window.notices.push({m,t})};
    const db={
      getProduct:id=>products.find(p=>p.id===id),getProducts:()=>products,getSuppliers:()=>[],
      centralSetTable:(table,rows)=>{if(table==='products')products=rows;}
    };
    const Formatter={money:v=>String(v),percent:v=>String(v)};
    const PricingCalculator={calcMarginPct:()=>0,calcMarkupPct:()=>0};
    const saveCentralProductForm=async(id,changes,supplier,stock)=>{
      window.calls.push({endpoint:'form',id,changes,supplier,stock});
      if(window.failSave)throw Error('Error de prueba de Supabase');
      return {product:{...db.getProduct(id),...changes}};
    };
    const editCentralProduct=async(id,changes,stock)=>{
      window.calls.push({endpoint:'edit',id,changes,stock});
      return {...db.getProduct(id),...changes};
    };
    const readCentral=async()=>[];
    `+source+`
    window.renderTestForm=()=>ProductosView.renderProductForm(document.querySelector('#main'),[{id:'cat',name:'Categoría'}],[],db.getProduct('test-p'),[]);
    window.renderTestForm();
  `});
  const save=()=>page.getByRole('button',{name:'Guardar Cambios'}).click();
  await page.locator('input[name="publish_online"]').check();
  await save();
  await page.waitForFunction(()=>window.calls.length===1&&window.navigation.length===1);
  assert.deepEqual(await page.evaluate(()=>window.calls[0]),{endpoint:'form',id:'test-p',changes:{publish_online:true},supplier:null,stock:22});

  await page.evaluate(()=>window.renderTestForm());
  await page.locator('input[name="sale_price"]').fill('175');
  await save();
  await page.waitForFunction(()=>window.calls.length===2&&window.navigation.length===2);
  assert.deepEqual(await page.evaluate(()=>window.calls[1]),{endpoint:'edit',id:'test-p',changes:{sale_price:175},stock:22});

  await page.evaluate(()=>window.renderTestForm());
  await page.locator('input[name="name"]').fill('');
  await save();
  assert.equal(await page.locator('[data-product-save-error]').isVisible(),true);
  assert.equal(await page.evaluate(()=>window.calls.length),2);
  assert.equal(await page.getByRole('button',{name:'Guardar Cambios'}).isEnabled(),true);

  await page.evaluate(()=>{window.renderTestForm();window.failSave=true});
  await page.locator('input[name="publish_online"]').uncheck();
  await save();
  await page.waitForFunction(()=>window.calls.length===3);
  assert.match(await page.locator('[data-product-save-error]').textContent(),/Error de prueba de Supabase/);
  assert.equal(await page.locator('[data-product-save-error]').isVisible(),true);
  assert.equal(await page.getByRole('button',{name:'Guardar Cambios'}).isEnabled(),true);
  assert.equal(await page.evaluate(()=>window.navigation.length),2);
  
  await page.evaluate(()=>{window.renderTestForm();window.failSave=false});
  await save();
  await page.waitForFunction(()=>window.notices.some(n=>n.m==='No hay cambios para guardar.'));
  assert.equal(await page.evaluate(()=>window.calls.length),3);
  assert.deepEqual(errors,[]);
  console.log('PASS: publicación, edición de precio, validación visible, error de Supabase y guardado sin cambios.');
} finally {
  await browser.close();
}
