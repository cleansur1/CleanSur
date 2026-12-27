// Valuación de ventas: los componentes registrados representan lo que realmente se entregó.
// Nunca multiplicar otra vez los componentes: quantity_base ya incluye la cantidad de combos.
const positive = value => Number.isFinite(Number(value)) && Number(value)>0;
const cents = value => Math.round(value*100);
const hasComponents = item => Array.isArray(item?.components) && item.components.length>0;
export function saleItemCost(item, productsById) {
  if (!item) return null;
  if (hasComponents(item)) {
    const costs=item.components.map(part=>saleItemCost(part,productsById));
    if(costs.some(cost=>cost===null)) return null;
    return {cost:costs.reduce((sum,c)=>sum+cents(c.cost),0)/100,estimated:costs.some(c=>c.estimated)};
  }
  if (positive(item.total_cost)) return {cost:cents(Number(item.total_cost))/100,estimated:false};
  const product=productsById.get(item.product_id);
  const quantity=Number(item.quantity_base ?? (Number(item.quantity)*Number(item.factor_to_base??1)));
  const unitCost=positive(product?.caviahue_cost)?Number(product.caviahue_cost):Number(product?.purchase_cost);
  if(!positive(quantity)||!positive(unitCost)) return null;
  return {cost:cents(quantity*unitCost)/100,estimated:true};
}
export function saleProfit(sale,productsById) {
  const total=Number(sale.total);
  if(sale.total==null||!Number.isFinite(total)) return null;
  const items=sale.items;
  // Preserve stored historical totals on plain sales; a combo's old recipe cost is not authoritative.
  if(positive(sale.total_cost)&&(!Array.isArray(items)||!items.some(hasComponents))) {
    return {cost:cents(Number(sale.total_cost))/100,amount:(cents(total)-cents(Number(sale.total_cost)))/100,estimated:false};
  }
  if(!Array.isArray(items)||!items.length) return null;
  const costs=items.map(item=>saleItemCost(item,productsById));
  if(costs.some(cost=>cost===null)) return null;
  const sum=costs.reduce((acc,c)=>acc+cents(c.cost),0);
  return {cost:sum/100,amount:(cents(total)-sum)/100,estimated:costs.some(c=>c.estimated)};
}
