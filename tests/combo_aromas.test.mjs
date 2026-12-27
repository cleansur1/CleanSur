import test from 'node:test';
import assert from 'node:assert/strict';
import {isCombo,validComboSelection,selectionKey,selectionLabel,comboAromaFields,readComboSelection} from '../erp/js/combo_aromas.js';
const needs=[{id:'floor',name:'Desinfectante de piso',aromas:['Lavanda','Cherry Lyptus']}];
test('combos require a valid selection, nonaromatic combos remain valid',()=>{
 assert(isCombo({sku:'PROMO-HOGAR'})); assert(isCombo({id:'bundle-promo-hogar'}));
 assert(!isCombo({sku:'2000107'}));
 assert(!validComboSelection(needs,{})); assert(!validComboSelection(needs,{floor:'Otro'}));
 assert(!validComboSelection(needs,{floor:'Lavanda',other:'X'}));
 assert(validComboSelection(needs,{floor:'Lavanda'})); assert(validComboSelection([],{}));
});
test('different aromas result in different cart rows and displayed labels',()=>{
 assert.notEqual(selectionKey({floor:'Lavanda'}),selectionKey({floor:'Cherry Lyptus'}));
 assert.equal(selectionKey({a:'A',b:'B'}),selectionKey({b:'B',a:'A'}));
 assert.equal(selectionLabel(needs,{floor:'Lavanda'}),'Desinfectante de piso: Lavanda');
 assert.match(comboAromaFields(needs),/required/);
});
test('unselected required inputs prevent adding to cart',()=>{
 const fake=valid=>({querySelectorAll:()=>[{dataset:{comboAroma:'floor'},value:'Lavanda',reportValidity:()=>valid}]});
 assert.equal(readComboSelection(fake(false)),null);
 assert.deepEqual(readComboSelection(fake(true)),{floor:'Lavanda'});
});

test('agotados se bloquean y no se permite pedir más que el saldo por aroma',()=>{
  const needs=[{id:'floor',name:'Desinfectante',aromas:['Cherry Lyptus','Lavanda'],stock:new Map([['Cherry Lyptus',0],['Lavanda',2]])}];
  assert(!validComboSelection(needs,{floor:'Cherry Lyptus'}));
  assert(validComboSelection(needs,{floor:'Lavanda'},2));
  assert(!validComboSelection(needs,{floor:'Lavanda'},3));
  assert.match(comboAromaFields(needs),/value="Cherry Lyptus" disabled/);
  assert.match(comboAromaFields(needs),/Lavanda · 2 disponibles/);
});

