import { createHash } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import pg from 'pg';
import { assertStore, count, id, label, rows } from '../src/store-values.mjs';

const snapshotCap = 64 * 1024 * 1024;
const join = (...values) => JSON.stringify(values);

export function validateSnapshot(snapshot) {
  assertStore(snapshot?.format === 1 && snapshot.source === 'Jawafa_DB' &&
    snapshot.complete === true && snapshot.counts, 'INVALID_SNAPSHOT_HEADER');
  const family = label(snapshot.familyCode, 'FAMILY_CODE');
  assertStore(typeof snapshot.sourceAt === 'string' && /Z$/.test(snapshot.sourceAt) &&
    Number.isFinite(Date.parse(snapshot.sourceAt)) && Date.parse(snapshot.sourceAt) <= Date.now() + 300000,
  'INVALID_SOURCE_TIMESTAMP');
  const items = rows(snapshot.items, 'ITEMS', 1, 100000);
  const units = rows(snapshot.units, 'UNITS', 1, 300000);
  const keys = rows(snapshot.keys, 'KEYS', 0, 500000);
  assertStore(snapshot.counts.items === items.length && snapshot.counts.units === units.length &&
    snapshot.counts.keys === keys.length, 'SNAPSHOT_COUNT_MISMATCH');
  const itemCodes = new Set();
  for (const item of items) {
    const code = label(item.itemCode, 'ITEM_CODE');
    assertStore(code === item.itemCode && family === item.familyCode &&
      typeof item.active === 'boolean' && item.sourceData && typeof item.sourceData === 'object' &&
      !Array.isArray(item.sourceData), 'INVALID_ITEM_ROW');
    label(item.description, 'ITEM_DESCRIPTION', 240);
    assertStore(!itemCodes.has(code), 'DUPLICATE_ITEM_CODE');
    itemCodes.add(code);
  }
  const unitKeys = new Set();
  const itemsWithUnits = new Set();
  for (const unit of units) {
    const { itemCode, unitCode, priceFils, taxBps, taxIncluded } = unit;
    assertStore(itemCodes.has(itemCode) && label(unitCode, 'UNIT_CODE') === unitCode, 'ORPHAN_CATALOG_UNIT');
    count(unit.baseMilliunitsPerUnit, 'CONVERSION', 1n);
    if (priceFils !== null) count(priceFils, 'PRICE');
    assertStore((taxBps === null || Number.isInteger(taxBps) && taxBps >= 0 && taxBps <= 10000) &&
      (taxIncluded === null || typeof taxIncluded === 'boolean'), 'INVALID_CATALOG_TAX');
    const key = join(itemCode, unitCode);
    assertStore(!unitKeys.has(key), 'DUPLICATE_CATALOG_UNIT');
    unitKeys.add(key);
    itemsWithUnits.add(itemCode);
  }
  assertStore(itemsWithUnits.size === itemCodes.size, 'ITEMS_MISSING_UNITS');
  const outputKeys = new Set();
  for (const key of keys) {
    assertStore(['barcode','plu','hotkey'].includes(key.kind) &&
      label(key.code, 'LOOKUP_CODE') === key.code && unitKeys.has(join(key.itemCode,key.unitCode)),
    'INVALID_LOOKUP_ASSIGNMENT');
    assertStore(key.kind === 'barcode' ? key.profile === '' :
      label(key.profile, 'SCALE_PROFILE') === key.profile, 'INVALID_LOOKUP_PROFILE');
    const identity = join(key.kind,key.profile,key.code);
    assertStore(!outputKeys.has(identity), 'CONFLICTING_LOOKUP_' + key.kind.toUpperCase());
    outputKeys.add(identity);
  }
  const assigned = new Set(keys.filter(row => row.kind === 'hotkey').map(row => row.itemCode));
  return {
    ...snapshot, familyCode: family,
    missingHotkeys: items.filter(row => row.active && !assigned.has(row.itemCode)).map(row => row.itemCode),
  };
}

export async function applyCatalog(pool, tenant, snapshot, checksum) {
  const checked = validateSnapshot(snapshot);
  id(tenant, 'TENANT');
  assertStore(/^[a-f0-9]{64}$/.test(checksum), 'INVALID_SNAPSHOT_DIGEST');
  const db = await pool.connect();
  let reusable = true;
  try {
    await db.query('BEGIN');
    await db.query("SELECT set_config('erp.tenant_id',$1,true)", [tenant]);
    await db.query('SELECT pg_advisory_xact_lock(hashtextextended($1,0))', ['catalog/' + tenant]);
    const prior = (await db.query(
      'SELECT digest,source_at FROM erp.store_catalog_imports WHERE tenant_id=$1 AND family_code=$2 ORDER BY source_at DESC LIMIT 1',
      [tenant, checked.familyCode],
    )).rows[0];
    if (prior?.digest === checksum) return { applied: false, digest: checksum, ...checked.counts };
    assertStore(!prior || new Date(prior.source_at).getTime() < Date.parse(checked.sourceAt), 'STALE_SNAPSHOT');
    const conflicting = await db.query(
      `SELECT 1 FROM erp.store_items i JOIN jsonb_to_recordset($3::jsonb) x("itemCode" text)
             ON i.item_code=x."itemCode"
       WHERE i.tenant_id=$1 AND i.family_code<>$2 LIMIT 1`, [tenant, checked.familyCode, JSON.stringify(checked.items)],
    );
    assertStore(conflicting.rowCount === 0, 'ITEM_FAMILY_CONFLICT');
    await db.query(
      `DELETE FROM erp.store_item_keys k USING erp.store_items i
       WHERE k.tenant_id=$1 AND i.tenant_id=k.tenant_id AND i.item_code=k.item_code AND i.family_code=$2`,
      [tenant, checked.familyCode],
    );
    await db.query('UPDATE erp.store_items SET active=false WHERE tenant_id=$1 AND family_code=$2',
      [tenant, checked.familyCode]);
    await db.query(
      `UPDATE erp.store_units u SET active=false FROM erp.store_items i
       WHERE u.tenant_id=$1 AND i.tenant_id=u.tenant_id AND u.item_code=i.item_code AND i.family_code=$2`,
      [tenant, checked.familyCode],
    );
    await db.query(
      `INSERT INTO erp.store_items (tenant_id,item_code,family_code,description,active,source_data)
       SELECT $1,x."itemCode",$2,x.description,x.active,x."sourceData"
       FROM jsonb_to_recordset($3::jsonb) x("itemCode" text,description text,active bool,"sourceData" jsonb)
       ON CONFLICT (tenant_id,item_code) DO UPDATE
       SET description=EXCLUDED.description,active=EXCLUDED.active,source_data=EXCLUDED.source_data`,
      [tenant, checked.familyCode, JSON.stringify(checked.items)],
    );
    await db.query(
      `INSERT INTO erp.store_units
       (tenant_id,item_code,unit_code,base_milliunits_per_unit,source_price_fils,tax_bps,tax_included)
       SELECT $1,x."itemCode",x."unitCode",x."baseMilliunitsPerUnit",x."priceFils",x."taxBps",x."taxIncluded"
       FROM jsonb_to_recordset($2::jsonb) x("itemCode" text,"unitCode" text,
         "baseMilliunitsPerUnit" bigint,"priceFils" bigint,"taxBps" int,"taxIncluded" bool)
       ON CONFLICT (tenant_id,item_code,unit_code) DO UPDATE SET
       base_milliunits_per_unit=EXCLUDED.base_milliunits_per_unit,source_price_fils=EXCLUDED.source_price_fils,
       tax_bps=EXCLUDED.tax_bps,tax_included=EXCLUDED.tax_included,active=true`,
      [tenant, JSON.stringify(checked.units)],
    );
    await db.query(
      `INSERT INTO erp.store_item_keys (tenant_id,kind,profile,code,item_code,unit_code)
       SELECT $1,kind,profile,code,"itemCode","unitCode"
       FROM jsonb_to_recordset($2::jsonb) x(kind text,profile text,code text,"itemCode" text,"unitCode" text)`,
      [tenant, JSON.stringify(checked.keys)],
    );
    await db.query(
      'INSERT INTO erp.store_catalog_imports (tenant_id,digest,family_code,source_at,counts) VALUES ($1,$2,$3,$4,$5)',
      [tenant, checksum, checked.familyCode, checked.sourceAt, checked.counts],
    );
    await db.query('COMMIT');
    return { applied: true, digest: checksum, ...checked.counts, missingHotkeys: checked.missingHotkeys.length };
  } finally {
    try { await db.query('ROLLBACK'); } catch { reusable = false; }
    db.release(!reusable);
  }
}

async function run(args) {
  const [command, file, expected, tenant] = args;
  assertStore(['check','apply'].includes(command) && file && /^[a-f0-9]{64}$/.test(expected ?? ''), 'USAGE');
  const raw = await readFile(file);
  assertStore(raw.length <= snapshotCap, 'SNAPSHOT_TOO_LARGE');
  const checksum = createHash('sha256').update(raw).digest('hex');
  assertStore(checksum === expected, 'SNAPSHOT_DIGEST_MISMATCH');
  const snapshot = validateSnapshot(JSON.parse(raw));
  if (command === 'check') {
    console.log(JSON.stringify({ digest: checksum, ...snapshot.counts, missingHotkeys: snapshot.missingHotkeys }));
    return;
  }
  const uri = new URL(process.env.ERP_CATALOG_IMPORT_DATABASE_URL ?? '');
  assertStore(['postgresql:','postgres:'].includes(uri.protocol) && !uri.search && !uri.hash,
    'INVALID_IMPORT_DATABASE_CONFIGURATION');
  const pool = new pg.Pool({
    connectionString: uri.href, ssl: { rejectUnauthorized: true }, statement_timeout: 120000, max: 1,
  });
  try {
    console.log(JSON.stringify(await applyCatalog(pool, id(tenant, 'TENANT'), snapshot, checksum)));
  } finally {
    await pool.end();
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  run(process.argv.slice(2)).catch(error => {
    console.error(error.status ? error.message : 'CATALOG_IMPORT_FAILED');
    process.exitCode = 1;
  });
}
