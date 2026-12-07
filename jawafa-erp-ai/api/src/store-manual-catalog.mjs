import { assertStore, count, label } from './store-values.mjs';

const SKU = /^JW-[A-Z0-9][A-Z0-9_-]{0,26}$/;

export function manualCatalogInput(body) {
  const itemCode = label(body.itemCode, 'ITEM_CODE', 30);
  assertStore(SKU.test(itemCode), 'MANUAL_ITEM_CODE_PREFIX_REQUIRED');
  const familyCode = label(body.familyCode, 'FAMILY_CODE', 32);
  const description = label(body.description, 'ITEM_DESCRIPTION', 80);
  const unit = body.unit;
  assertStore(unit === 'KG' || unit === 'PCS', 'INVALID_ITEM_UNIT');
  const priceFils = String(count(body.priceFils, 'ITEM_PRICE', 1n));
  const tax = count(body.taxBps, 'TAX');
  assertStore(tax <= 10000n && typeof body.taxIncluded === 'boolean', 'INVALID_TAX');
  const barcode = body.barcode ?? null;
  assertStore(barcode === null || typeof barcode === 'string' &&
    /^\d{6,18}$/.test(barcode), 'INVALID_BARCODE');
  return { itemCode, familyCode, description, unit, priceFils,
    taxBps: Number(tax), taxIncluded: body.taxIncluded, barcode };
}

export async function addManualCatalogItem(s, body) {
  assertStore(s.role === 'supervisor', 'PERMISSION_DENIED', 403);
  const item = manualCatalogInput(body);
  const family = await s.first(
    'SELECT 1 FROM erp.store_items WHERE tenant_id=$1 AND $2::uuid IS NOT NULL AND family_code=$3 LIMIT 1',
    [item.familyCode],
  );
  assertStore(family, 'FAMILY_NOT_FOUND', 404);
  // These statements are part of the branch-authorized API transaction.
  // A duplicate SKU or barcode rolls back every SQL insert.
  await s.query(`INSERT INTO erp.store_items(tenant_id,item_code,family_code,description,active,source_data)
    SELECT $1,$3,$4,$5,true,$6::jsonb WHERE $2::uuid IS NOT NULL`, [
    item.itemCode, item.familyCode, item.description,
    JSON.stringify({ source: 'jawafa_manual', created_by: s.actor, branch: s.branch }),
  ]);
  await s.query(`INSERT INTO erp.store_units(tenant_id,item_code,unit_code,base_milliunits_per_unit,
    source_price_fils,tax_bps,tax_included)
    SELECT $1,$3,$4,1000,$5,$6,$7 WHERE $2::uuid IS NOT NULL`,
  [item.itemCode, item.unit, item.priceFils, item.taxBps, item.taxIncluded]);
  if (item.barcode !== null) {
    await s.query(`INSERT INTO erp.store_item_keys(tenant_id,kind,profile,code,item_code,unit_code)
      SELECT $1,'barcode','',$3,$4,$5 WHERE $2::uuid IS NOT NULL`, [
      item.barcode, item.itemCode, item.unit,
    ]);
  }
  const event = await s.first(`INSERT INTO erp.store_price_changes
    (tenant_id,branch_id,item_code,unit_code,previous_price_fils,price_fils,changed_by)
    VALUES ($1,$2,$3,$4,NULL,$5,$6) RETURNING revision`, [
    item.itemCode, item.unit, item.priceFils, s.actor,
  ]);
  return { ...item, catalogScope: 'tenant', revision: event.revision };
}
