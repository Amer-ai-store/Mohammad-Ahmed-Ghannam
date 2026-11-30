import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import pg from 'pg';
import { applyCatalog, validateSnapshot } from '../tools/import-catalog.mjs';

const tenant = '44444444-4444-4444-8444-444444444441';
let pool;
const items = [
  { itemCode: '0001', familyCode: '001', description: 'بندورة', active: true, sourceData: { serial: '04' } },
  { itemCode: '0002', familyCode: '001', description: 'بصل موقوف', active: false, sourceData: {} },
];
const units = items.map(item => ({ itemCode: item.itemCode, unitCode: '008', baseMilliunitsPerUnit: '1000',
  priceFils: '740', taxBps: 0, taxIncluded: true }));
const keys = [
  { kind: 'hotkey', profile: 'counter', code: '01', itemCode: '0001', unitCode: '008' },
  { kind: 'plu', profile: 'counter', code: '01', itemCode: '0001', unitCode: '008' },
];
const snapshot = {
  format: 1, source: 'Jawafa_DB', complete: true, familyCode: '001',
  sourceAt: '2025-01-01T06:00:00Z', counts: { items: 2, units: 2, keys: 2 }, items, units, keys,
};

before(() => {
  assert.ok(process.env.ERP_TEST_CATALOG_DATABASE_URL, 'ERP_TEST_CATALOG_DATABASE_URL_REQUIRED');
  pool = new pg.Pool({ connectionString: process.env.ERP_TEST_CATALOG_DATABASE_URL });
});
after(async () => { await pool?.end(); });

test('preflight rejects truncated, orphaned and ambiguous catalogs', () => {
  assert.throws(() => validateSnapshot({ ...snapshot, items: [items[0]] }), /SNAPSHOT_COUNT_MISMATCH/);
  assert.throws(() => validateSnapshot({
    ...snapshot, units: [{ ...units[0], itemCode: 'other' }, units[1]],
  }), /ORPHAN_CATALOG_UNIT/);
  assert.throws(() => validateSnapshot({
    ...snapshot, keys: [keys[0], { ...keys[0], itemCode: '0002' }],
  }), /CONFLICTING_LOOKUP_HOTKEY/);
});

test('activates a complete batch and safely rejects an older revision', async () => {
  const result = await applyCatalog(pool, tenant, snapshot, 'a'.repeat(64));
  assert.deepEqual(result, { applied: true, digest: 'a'.repeat(64), items: 2, units: 2, keys: 2, missingHotkeys: 0 });
  assert.equal((await applyCatalog(pool, tenant, snapshot, 'a'.repeat(64))).applied, false);
  const revision = {
    ...snapshot, sourceAt: '2025-01-01T07:00:00Z', counts: { items: 1, units: 1, keys: 0 },
    items: [items[0]], units: [{ ...units[0], priceFils: '790' }], keys: [],
  };
  assert.equal((await applyCatalog(pool, tenant, revision, 'b'.repeat(64))).missingHotkeys, 1);
  await assert.rejects(() => applyCatalog(pool, tenant, snapshot, 'a'.repeat(64)), /STALE_SNAPSHOT/);
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query("SELECT set_config('erp.tenant_id',$1,true)", [tenant]);
    const rows = await client.query(
      `SELECT i.item_code,i.active,u.active AS unit_active,u.unit_code,u.source_price_fils
        FROM erp.store_items i JOIN erp.store_units u USING (tenant_id,item_code) ORDER BY item_code`,
    );
    assert.deepEqual(rows.rows, [
      { item_code: '0001', active: true, unit_active: true, unit_code: '008', source_price_fils: '790' },
      { item_code: '0002', active: false, unit_active: false, unit_code: '008', source_price_fils: '740' },
    ]);
    assert.equal((await client.query('SELECT * FROM erp.store_item_keys')).rowCount, 0);
  } finally {
    await client.query('ROLLBACK');
    client.release();
  }
});
