import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { createServer as createHttpServer } from 'node:http';
import { randomUUID } from 'node:crypto';
import pg from 'pg';
import { createServer } from '../src/server.mjs';
import { createStoreCamera } from '../src/store-camera.mjs';

const tenant = '33333333-3333-4333-8333-333333333331';
const branch = '33333333-3333-4333-8333-333333333332';
const otherBranch = '33333333-3333-4333-8333-333333333333';
const supplierId = '33333333-3333-4333-8333-333333333334';
const marker = randomUUID().slice(0, 8);
let pool, reader, server, base, relay;
const seenFetches = [];

before(async () => {
  assert.ok(process.env.ERP_TEST_STORE_DATABASE_URL, 'ERP_TEST_STORE_DATABASE_URL_REQUIRED');
  pool = new pg.Pool({ connectionString: process.env.ERP_TEST_STORE_DATABASE_URL });
  reader = new pg.Pool({ connectionString: process.env.ERP_TEST_DATABASE_URL });
  relay = createHttpServer((req, res) => {
    seenFetches.push(req.url);
    if (req.url.startsWith('/register-1/redirect.mp4')) {
      res.writeHead(302, { location: '/register-1/seg1.mp4' });
      return res.end();
    }
    res.end('#EXTM3U\n#EXTINF:1,\nseg1.mp4\n');
  });
  relay.listen(0, '127.0.0.1');
  await once(relay, 'listening');
  const camera = createStoreCamera({
    bindings: [{ tenantId: tenant, branchId: branch, key: 'register-1' },
      { tenantId: tenant, branchId: otherBranch, key: 'other-register' }],
    relayUrl: 'http://127.0.0.1:' + relay.address().port,
    playbackBaseUrl: 'https://nvr.example.test/play',
    secret: 'synthetic-camera-test-secret-' + marker,
  });
  server = createServer({
    pool: reader, storePool: pool, camera,
    verifyToken: async key => {
      if (!['store-clerk','store-finance','store-supervisor','viewer-A','other-finance'].includes(key)) throw Error('bad token');
      return { subject: key };
    },
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  base = 'http://127.0.0.1:' + server.address().port;
});

after(async () => {
  if (server) await new Promise(resolve => server.close(resolve));
  if (relay) await new Promise(resolve => relay.close(resolve));
  await Promise.all([pool?.end(), reader?.end()]);
});

async function request(path, { actor = 'store-clerk', body, branchId = branch, key = randomUUID(), tenantId = tenant } = {}) {
  const response = await fetch(base + '/v1/store' + path, {
    method: body === undefined ? 'GET' : 'POST',
    headers: {
      authorization: actor, 'x-erp-tenant-id': tenantId, 'x-erp-branch-id': branchId,
      'idempotency-key': key, 'content-type': 'application/json',
    }, body: JSON.stringify(body),
  });
  return { status: response.status, body: await response.json() };
}
async function valid(path, options) {
  const result = await request(path, options);
  assert.equal(result.status, 200, path + ' ' + JSON.stringify(result.body));
  return result.body;
}

test('store API validates actor, tenant, branch and role and scopes scale hotkeys', async () => {
  assert.equal((await request('/catalog', { actor: 'bad' })).status, 401);
  assert.equal((await request('/catalog', { actor: 'viewer-A' })).status, 403);
  assert.equal((await request('/catalog', { branchId: otherBranch })).status, 403);
  assert.equal((await request('/reports')).status, 403);
  assert.equal((await request('/branches')).body.items.length, 1);
  const data = await valid('/catalog?register=POS-01&q=007');
  assert.equal(data.items[0].item_code, '001');
  assert.equal(data.items[0].unit_code, '01');
  assert.equal(data.items[0].keys[0].code, '007');
  assert.equal((await valid('/catalog?q=007')).items.length, 0);
  const privileges = await pool.query(`SELECT current_user,
    has_table_privilege(current_user,'erp.store_documents','UPDATE') AS can_edit_document,
    has_table_privilege(current_user,'erp.cheques','INSERT') AS can_write_cheques`);
  assert.deepEqual(privileges.rows[0], {
    current_user: 'erp_ci_store_login', can_edit_document: false, can_write_cheques: false,
  });
});

test('supervisor creation and price revision become visible to all authorized clients', async () => {
  const itemCode = 'JW-' + marker.toUpperCase();
  const create = { itemCode, familyCode:'VEG', description:'صنف يدوي تجريبي',
    unit:'KG', priceFils:'420', taxBps:'1600', taxIncluded:true };
  assert.equal((await request('/catalog/items', {body:create})).status,403);
  const supervisor = {actor:'store-supervisor'};
  assert.equal((await valid('/catalog/items', {...supervisor,body:create})).catalogScope,'tenant');
  assert.equal((await request('/catalog/items', {...supervisor,body:create})).status,409);
  for (const actor of ['store-clerk','store-finance','store-supervisor']) {
    const data = await valid('/catalog?q='+itemCode, {actor});
    assert.equal(data.items[0].price_fils,'420');
    assert.equal(data.items[0].tax_bps,1600);
  }
  await valid('/catalog/prices', {...supervisor, body:{
    itemCode, unitCode:'KG', expectedPriceFils:'420', priceFils:'510',
  }});
  assert.equal((await valid('/catalog?q='+itemCode)).items[0].price_fils,'510');
});

test('camera assignments and live views reject streams owned by another branch', async () => {
  const supervisor = { actor: 'store-supervisor' };
  const cameras = await valid('/cameras', supervisor);
  assert.deepEqual(cameras.streams, ['register-1']);
  assert.ok(cameras.items.every(row => row.stream_key !== 'other-register'));
  assert.equal((await request('/cameras', { ...supervisor, body: {
    registerId: 'POS-01', streamKey: 'other-register', playback: true,
  } })).body.error, 'CAMERA_STREAM_NOT_CONFIGURED');
  assert.equal((await request('/cameras/view', { ...supervisor, body: {
    registerId: 'POS-STALE',
  } })).status, 404);
});

test('shift to split payment to accounting and refund with lost-response recovery', async () => {
  const cashier = {};
  const finance = { actor: 'store-finance' };
  const supervisor = { actor: 'store-supervisor' };
  const opening = await valid('/opening', { ...finance, body: {
    source: 'جرد افتتاحي تجريبي', lines: [{ itemCode: '001', quantity: '10000', costFils: '3000' }],
  } });
  assert.equal((await request('/documents/' + opening.documentId + '/approve', { ...finance, body: {} })).status, 403);
  await valid('/documents/' + opening.documentId + '/approve', { ...supervisor, body: {} });
  const purchase = await valid('/purchases', { ...finance, body: {
    supplierId, invoiceNumber: 'CI-' + marker, invoiceDate: '2025-01-01', settlement: 'payable',
    lines: [{ itemCode: '001', unitCode: '01', quantity: '2000', netFils: '600', taxFils: '0' }],
  } });
  await valid('/documents/' + purchase.documentId + '/approve', { ...supervisor, body: {} });
  const expense = await valid('/expenses', { ...finance, body: {
    account: '6120', settlement: 'cash', amountFils: '100', description: 'تجريبي',
  } });
  await valid('/documents/' + expense.documentId + '/approve', { ...supervisor, body: {} });
  assert.equal((await request('/journals', { ...finance, body: {
    description: 'imbalance', lines: [
      { account: '6120', debitFils: '10', creditFils: '0' },
      { account: '1100', debitFils: '0', creditFils: '9' },
    ],
  } })).body.error, 'UNBALANCED_JOURNAL');
  const journal = await valid('/journals', { ...finance, body: {
    description: 'قيد تجريبي', lines: [
      { account: '6130', debitFils: '50', creditFils: '0' },
      { account: '1100', debitFils: '0', creditFils: '50' },
    ],
  } });
  await valid('/documents/' + journal.documentId + '/approve', { ...supervisor, body: {} });
  assert.equal((await request('/documents/' + purchase.documentId, { actor: 'other-finance' })).status, 403);
  for (const endpoint of ['/v1/purchase-invoices', '/v1/journals/draft-balances']) {
    const response = await fetch(base + endpoint, { headers: {
      authorization: 'other-finance', 'x-erp-tenant-id': tenant,
    } });
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), { items: [] });
  }
  const shift = await valid('/shifts', { ...cashier, body: { registerId: 'POS-01', openingFils: '1000' } });
  await valid('/cameras', { ...supervisor, body: { registerId: 'POS-01', streamKey: 'register-1', playback: true } });
  const view = await valid('/cameras/view', { ...supervisor, body: { registerId: 'POS-01' } });
  const stream = await fetch(base + view.viewPath.replace('/index.html', '/index.m3u8') +
    '?_HLS_msn=3&ignored=1');
  assert.equal(stream.status, 200);
  assert.match(await stream.text(), /seg1\.mp4/);
  assert.deepEqual(seenFetches, ['/register-1/index.m3u8?_HLS_msn=3']);
  const redirect = await fetch(base + view.viewPath.replace('/index.html', '/redirect.mp4'));
  assert.equal(redirect.status, 503);
  assert.equal(seenFetches.at(-1), '/register-1/redirect.mp4');
  assert.equal(seenFetches.length, 2);
  const [prefix, suffix] = view.viewPath.split('/index.html');
  assert.equal((await fetch(base + prefix + 'b/index.html' + suffix)).status, 403);

  const key = randomUUID();
  const lines = [{ itemCode: '001', unitCode: '01', quantity: '1500', expectedPriceFils: '600' }];
  const sale = await valid('/sales', { key, body: { shiftId: shift.shiftId, lines } });
  assert.equal(sale.totalFils, '900');
  assert.deepEqual(await valid('/requests/' + key), sale);
  assert.equal((await request('/shifts/' + shift.shiftId + '/close', { ...supervisor, body: {} })).body.error, 'SHIFT_HAS_PENDING_CHECKOUTS');
  assert.equal((await request('/sales', { key, body: { shiftId: shift.shiftId, lines: [] } })).body.error, 'IDEMPOTENCY_KEY_REUSED');
  await valid('/catalog/prices', { ...supervisor, body: { itemCode: '001', unitCode: '01',
    expectedPriceFils: '600', priceFils: '700' } });
  assert.equal((await request('/sales', { body: { shiftId: shift.shiftId, lines } })).body.error, 'PRICE_CHANGED');
  const salePath = '/documents/' + sale.documentId;
  assert.equal((await request(salePath + '/confirm', { body: { payments: [] } })).body.error, 'PAYMENTS_DO_NOT_COVER_TOTAL');
  const confirm = { key: randomUUID(), body: { payments: [
    { method: 'cash', amountFils: '300', tenderedFils: '500' },
    { method: 'card', amountFils: '400', reference: marker + '-card', channel: 'terminal-1', externallyConfirmed: true },
    { method: 'transfer', amountFils: '200', reference: marker + '-transfer', channel: 'cliq', externallyConfirmed: true },
  ] } };
  const [receipt, repeated] = await Promise.all([
    valid(salePath + '/confirm', confirm), valid(salePath + '/confirm', confirm),
  ]);
  assert.deepEqual(receipt, repeated);
  assert.deepEqual(receipt, await valid('/requests/' + confirm.key));
  assert.equal(receipt.changeFils, '200');
  assert.equal(receipt.costFils, '450');
  const camera = await valid(salePath + '/camera', supervisor);
  assert.match(camera.playbackUrl, /^https:\/\/nvr\.example\.test\/play\?camera=register-1&at=/);
  const report = await valid('/reports', finance);
  assert.equal(report.netSalesFils, '900');
  assert.equal(report.purchasesFils, '600');
  assert.equal(report.expensesFils, '150');
  assert.equal(report.grossProfitFils, '450');
  assert.equal(report.netResultFils, '300');
  assert.deepEqual(report.paymentsFils, { cash: '300', card: '400', transfer: '200' });
  await valid(salePath + '/refund', { ...supervisor, body: {
    shiftId: shift.shiftId, reason: 'مردود تجريبي', payments: [
      { method: 'cash', amountFils: '300' },
      { method: 'card', amountFils: '400', reference: marker + '-card-r', channel: 'terminal-1', externallyConfirmed: true },
      { method: 'transfer', amountFils: '200', reference: marker + '-trans-r', channel: 'cliq', externallyConfirmed: true },
    ],
  } });
  const reversed = await valid('/reports', finance);
  assert.equal(reversed.refundsFils, '900');
  assert.equal(reversed.netSalesFils, '0');
  assert.equal(reversed.netResultFils, '-150');
  const closed = await valid('/shifts/' + shift.shiftId + '/close', {
    ...supervisor, body: { cash: '990', card: '0', transfer: '0' },
  });
  assert.deepEqual(closed.reconciliation.cash, { expectedFils: '1000', observedFils: '990', differenceFils: '-10' });
});

test('unknown opening cost stays visible and preserves the known purchase cost', async () => {
  const finance = { actor: 'store-finance' };
  const supervisor = { actor: 'store-supervisor' };
  const open = await valid('/opening', { ...finance, body: {
    source: 'جرد افتتاحي بلا تكلفة تاريخية',
    lines: [{ itemCode: '002', quantity: '1000', costFils: null }],
  } });
  const openPosting = await valid('/documents/' + open.documentId + '/approve', { ...supervisor, body: {} });
  assert.equal(openPosting.journalId, null);
  const purchase = await valid('/purchases', { ...finance, body: {
    supplierId, invoiceNumber: 'COST-' + marker, invoiceDate: '2025-01-02', settlement: 'cash',
    lines: [{ itemCode: '002', unitCode: '01', quantity: '1000', netFils: '200', taxFils: '0' }],
  } });
  await valid('/documents/' + purchase.documentId + '/approve', { ...supervisor, body: {} });
  const shift = await valid('/shifts', { body: { registerId: 'POS-01', openingFils: '0' } });
  const sale = await valid('/sales', { body: { shiftId: shift.shiftId,
    lines: [{ itemCode: '002', unitCode: '01', quantity: '1000' }],
  } });
  const receipt = await valid('/documents/' + sale.documentId + '/confirm', {
    body: { payments: [{ method: 'cash', amountFils: '500' }] },
  });
  assert.equal(receipt.costFils, '100');
  assert.equal(receipt.costIncomplete, true);
  const report = await valid('/reports', finance);
  assert.equal(report.knownCostFils, '100');
  assert.equal(report.grossProfitFils, null);
  assert.equal(report.netResultFils, null);
  assert.equal((await request('/documents/' + purchase.documentId + '/reverse', {
    ...supervisor, body: { reason: 'كمية أو قيمة غير كافية' },
  })).body.error, 'PURCHASE_REVERSAL_STOCK_MISMATCH');
  const expense = await valid('/expenses', { ...finance, body: {
    account: '6120', settlement: 'cash', amountFils: '50', description: 'سند تجريبي',
  } });
  await valid('/documents/' + expense.documentId + '/approve', { ...supervisor, body: {} });
  const reverse = await valid('/documents/' + expense.documentId + '/reverse', {
    ...supervisor, body: { reason: 'تصحيح سند تجريبي' },
  });
  assert.equal(reverse.originalKind, 'expense');
  assert.equal(reverse.reversalOf, expense.documentId);
  assert.equal((await valid('/reports', finance)).expensesFils, report.expensesFils);
});

test('camera service serves the verified local browser player', async () => {
  const response = await fetch(base + '/v1/store/media/hls.js');
  assert.equal(response.status, 200);
  assert.match(response.headers.get('content-security-policy'), /default-src 'none'/);
  assert.ok((await response.text()).length > 10000);
});

test('business-day seal requires supervisor, ended day, and exact branch scope', async () => {
  const past = '2019-12-17';
  const supervisor = { actor: 'store-supervisor' };
  const sealPath = '/business-days/seal';
  const today = (await pool.query('SELECT erp.store_business_day(clock_timestamp())::text AS day')).rows[0].day;
  const opts = { body: { businessDate: past } };
  assert.equal((await request(sealPath, opts)).status, 403);
  assert.equal((await request(sealPath, { ...opts, actor: 'store-finance' })).status, 403);
  assert.equal((await request(sealPath, { ...supervisor, body: { businessDate: today } })).body.error,
    'BUSINESS_DAY_NOT_ENDED');
  const key = randomUUID();
  const sealed = await valid(sealPath, { ...opts, ...supervisor, key });
  assert.equal(sealed.businessDate, past);
  assert.equal(sealed.sealedBy, 'store-supervisor');
  assert.equal(sealed.shiftCount, 0);
  assert.ok(new Date(sealed.sealedAt).getTime() > 0);
  assert.deepEqual(await valid(sealPath, { ...opts, ...supervisor, key }), sealed);
  assert.equal((await request(sealPath, { ...opts, ...supervisor })).body.error, 'BUSINESS_DAY_SEALED');
  assert.deepEqual((await valid('/business-days?date=' + past, { actor: 'store-finance' })).items, [sealed]);
  assert.deepEqual((await valid('/business-days?date=' + past, { actor: 'other-finance', branchId: otherBranch })).items, []);
});

test('direct sale insert waiting behind a closure is rejected after close commits', async () => {
  const { shiftId } = await valid('/shifts', { body: { registerId: 'POS-STALE', openingFils: '0' } });
  const closer = await pool.connect();
  const writer = await pool.connect();
  let writing;
  try {
    for (const cx of [closer, writer]) {
      await cx.query('BEGIN ISOLATION LEVEL READ COMMITTED');
      await cx.query("SELECT set_config('erp.tenant_id',$1,true),set_config('erp.branch_id',$2,true)", [tenant, branch]);
      await cx.query("SET LOCAL statement_timeout='6s'");
    }
    await closer.query(`INSERT INTO erp.store_shift_closures
      (tenant_id,branch_id,shift_id,closed_by,reconciliation) VALUES ($1,$2,$3,'store-supervisor','{}')`,
    [tenant,branch,shiftId]);
    const writerPid = (await writer.query('SELECT pg_backend_pid() AS pid')).rows[0].pid;
    writing = writer.query(`INSERT INTO erp.store_documents
      (tenant_id,branch_id,document_id,kind,shift_id,created_by,data) VALUES ($1,$2,$3,'sale',$4,'store-clerk','{}')`,
    [tenant,branch,randomUUID(),shiftId]).then(() => null,error => error);
    let waited = false;
    for(let i=0;i<20;i++) {
      const blocked = await closer.query('SELECT cardinality(pg_blocking_pids($1)) AS blockers',[writerPid]);
      if (blocked.rows[0].blockers > 0) { waited = true; break; }
      await new Promise(resolve => setTimeout(resolve,25));
    }
    assert.equal(waited,true,'writer did not wait on closure transaction');
    await closer.query('COMMIT');
    assert.equal((await writing)?.message,'SHIFT_CLOSED');
  } finally {
    await Promise.allSettled([closer.query('ROLLBACK'),writer.query('ROLLBACK')]);
    await writing;
    closer.release();
    writer.release();
  }
});
