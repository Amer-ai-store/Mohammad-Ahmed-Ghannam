import assert from 'node:assert/strict';
import { test } from 'node:test';
import { addManualCatalogItem, manualCatalogInput } from '../src/store-manual-catalog.mjs';

const input = { itemCode:'JW-TEST_1', familyCode:'VEG', description:'خيار تجريبي',
  unit:'KG', priceFils:'420', taxBps:'1600', taxIncluded:true, barcode:'13000122' };

test('manual items require distinct SKU namespace and explicit tax data', () => {
  assert.equal(manualCatalogInput(input).priceFils,'420');
  assert.equal(manualCatalogInput({ ...input, barcode:null }).barcode,null);
  for (const bad of [{ itemCode:'001' }, { unit:'??' }, { taxBps:'10001' },
    { taxIncluded:'true' }, { barcode:'<script>' }, { priceFils:'0' }]) {
    assert.throws(() => manualCatalogInput({ ...input,...bad }));
  }
});

test('manual insert is supervisor-only, with all writes parameterized', async () => {
  const writes = [];
  const service = { role:'clerk', actor:'subject-A', branch:'branch-A',
    first:async sql => sql.includes('SELECT 1') ? { exists:true } : { revision:'12' },
    query:async (sql, params) => writes.push([sql,params]),
  };
  await assert.rejects(() => addManualCatalogItem(service,input), { status:403 });
  assert.equal(writes.length,0);
  service.role='supervisor';
  const result = await addManualCatalogItem(service,input);
  assert.equal(result.revision,'12');
  assert.equal(writes.length,3);
  assert.ok(writes.every(([sql]) => !sql.includes(input.itemCode)));
  assert.deepEqual(JSON.parse(writes[0][1][3]), {
    source:'jawafa_manual', created_by:'subject-A', branch:'branch-A',
  });
});
