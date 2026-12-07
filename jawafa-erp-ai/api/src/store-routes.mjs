import { StoreService } from './store-service.mjs';
import { addManualCatalogItem } from './store-manual-catalog.mjs';
import { StoreError, assertStore, digest, id, label } from './store-values.mjs';

const SALE = ['clerk', 'supervisor'];
const FINANCE = ['accountant', 'supervisor'];
const READ_FINANCE = ['accountant', 'supervisor', 'auditor'];
const READ_STORE = [...READ_FINANCE, 'clerk'];
const SUPERVISOR = ['supervisor'];
const VIEW_CAMERA = ['supervisor', 'auditor'];

const routes = [
  ['GET', '/catalog', READ_STORE, (s, { params }) => s.catalog(params)],
  ['GET', '/catalog/prices', READ_FINANCE, async s => ({ items: await s.priceHistory() })],
  ['POST', '/catalog/items', SUPERVISOR, (s, { body }) => addManualCatalogItem(s, body)],
  ['POST', '/catalog/prices', SUPERVISOR, (s, { body }) => s.updatePrice(body)],
  ['GET', '/registers', READ_STORE, async (s, { camera }) => ({ items: (await s.registers()).map(row => ({
    register_id: row.register_id, scale_profile: row.scale_profile,
    has_camera: camera.allows(s.tenant, s.branch, row.stream_key),
  })) })],
  ['GET', '/shifts', READ_STORE, async s => ({ items: await s.shifts() })],
  ['POST', '/shifts', SALE, (s, { body }) => s.openShift(body)],
  ['POST', /^\/shifts\/([^/]+)\/close$/, SUPERVISOR, (s, { resource, body }) => s.closeShift(resource, body)],
  ['GET', '/business-days', READ_FINANCE, async (s, { params }) => ({ items: await s.businessDaySeals(params) })],
  ['POST', '/business-days/seal', SUPERVISOR, (s, { body }) => s.sealBusinessDay(body)],
  ['GET', '/documents', READ_STORE, async (s, { params }) => ({ items: await s.listDocuments(params.get('kind')) })],
  ['GET', /^\/documents\/([^/]+)$/, READ_STORE, (s, { resource }) => s.getDocument(resource)],
  ['POST', '/sales', SALE, (s, { body }) => s.quote(body)],
  ['POST', /^\/documents\/([^/]+)\/confirm$/, SALE, (s, { resource, body }) => s.confirmSale(resource, body)],
  ['POST', /^\/documents\/([^/]+)\/cancel$/, [...FINANCE, 'clerk'], (s, { resource, body }) => s.cancelDocument(resource, body)],
  ['POST', /^\/documents\/([^/]+)\/refund$/, SUPERVISOR, (s, { resource, body }) => s.refund(resource, body)],
  ['POST', /^\/documents\/([^/]+)\/approve$/, SUPERVISOR, (s, { resource }) => s.approve(resource)],
  ['POST', /^\/documents\/([^/]+)\/reverse$/, SUPERVISOR, (s, { resource, body }) => s.reverseAccounting(resource, body)],
  ['GET', '/suppliers', FINANCE, async s => ({ items: await s.suppliers() })],
  ['POST', '/purchases', FINANCE, (s, { body }) => s.purchase(body)],
  ['POST', '/expenses', FINANCE, (s, { body }) => s.expense(body)],
  ['POST', '/journals', FINANCE, (s, { body }) => s.manualJournal(body)],
  ['POST', '/opening', FINANCE, (s, { body }) => s.opening(body)],
  ['GET', '/reports', READ_FINANCE, (s, { params }) => s.report(params)],
  ['GET', '/cameras', VIEW_CAMERA, async (s, { camera }) => ({
    items: (await s.registers()).filter(row => camera.allows(s.tenant, s.branch, row.stream_key)),
    streams: s.role === 'supervisor' ? camera.streamsFor(s.tenant, s.branch) : [],
  })],
  ['POST', '/cameras', SUPERVISOR, (s, { body, camera }) =>
    s.registerCamera(body, key => camera.allows(s.tenant, s.branch, key))],
  ['POST', '/cameras/view', VIEW_CAMERA, async (s, { body, camera }) => {
    const registerId = label(body.registerId, 'REGISTER', 64);
    const row = (await s.registers()).find(register => register.register_id === registerId);
    assertStore(row?.stream_key, 'CAMERA_NOT_FOUND', 404);
    return { viewPath: camera.issue(s.tenant, s.branch, row.stream_key) };
  }],
  ['GET', /^\/documents\/([^/]+)\/camera$/, VIEW_CAMERA, async (s, { resource, camera }) => {
    const row = await s.getDocument(resource);
    assertStore(row.posted_at && row.posting?.camera, 'CAMERA_EVENT_NOT_FOUND', 404);
    const event = row.posting.camera;
    assertStore(camera.allows(s.tenant, s.branch, event.stream_key), 'CAMERA_EVENT_NOT_FOUND', 404);
    return {
      registerId: event.registerId,
      recordedAt: row.posted_at,
      playbackUrl: event.playback ? camera.playbackUrl(s.tenant, s.branch, event.stream_key, row.posted_at) : null,
    };
  }],
];

export async function readJson(req) {
  const declared = Number(req.headers['content-length'] ?? 0);
  assertStore(declared <= 131072, 'REQUEST_TOO_LARGE', 413);
  assertStore(req.headers['content-type']?.split(';')[0].trim().toLowerCase() === 'application/json',
    'JSON_BODY_REQUIRED', 415);
  const chunks = [];
  let length = 0;
  for await (const chunk of req) {
    length += chunk.length;
    assertStore(length <= 131072, 'REQUEST_TOO_LARGE', 413);
    chunks.push(chunk);
  }
  let body;
  try {
    body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
  } catch {
    throw new StoreError(400, 'INVALID_JSON');
  }
  assertStore(body && typeof body === 'object' && !Array.isArray(body), 'INVALID_JSON', 400);
  return body;
}

export async function handleStore({ req, url, pool, verifyToken, camera, send }) {
  const path = url.pathname.slice('/v1/store'.length);
  const isBranches = req.method === 'GET' && path === '/branches';
  const isReceipt = req.method === 'GET' && /^\/requests\/[^/]+$/.test(path);
  const entry = routes.find(([method, pattern]) => method === req.method &&
    (typeof pattern === 'string' ? pattern === path : pattern.test(path)));
  if (!entry && !isBranches && !isReceipt) return send(404, { error: 'NOT_FOUND' });
  let db;
  let reusable = true;
  try {
    let subject;
    try {
      ({ subject } = await verifyToken(req.headers.authorization));
    } catch {
      return send(401, { error: 'UNAUTHENTICATED' });
    }
    const tenant = id(req.headers['x-erp-tenant-id'], 'TENANT_ID');
    const branch = isBranches ? null : id(req.headers['x-erp-branch-id'], 'BRANCH_ID');
    const write = req.method === 'POST';
    const resource = entry?.[1] instanceof RegExp ? id(path.match(entry[1])[1], 'RESOURCE_ID') : null;
    const requestKey = write ? id(req.headers['idempotency-key'], 'IDEMPOTENCY_KEY') : null;
    const body = write ? await readJson(req) : null;
    db = await pool.connect();
    await db.query(write ? 'BEGIN ISOLATION LEVEL READ COMMITTED' : 'BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY');
    await db.query("SELECT set_config('erp.tenant_id',$1,true),set_config('erp.branch_id',$2,true)", [tenant, branch ?? '']);
    const membership = (await db.query(
      'SELECT erp_role FROM erp.api_memberships WHERE tenant_id=$1 AND oidc_subject=$2 AND is_active', [tenant, subject],
    )).rows[0];
    assertStore(membership, 'TENANT_MEMBERSHIP_DENIED', 403);
    const role = membership.erp_role;
    if (isBranches) {
      const { rows } = await db.query(
        `SELECT b.branch_id,b.name FROM erp.store_branches b
         JOIN erp.store_branch_members m USING (tenant_id,branch_id)
         WHERE m.tenant_id=$1 AND m.oidc_subject=$2 ORDER BY b.name,b.branch_id`, [tenant, subject],
      );
      return send(200, { items: rows, role });
    }
    const isMember = (await db.query(
      'SELECT 1 FROM erp.store_branch_members WHERE tenant_id=$1 AND branch_id=$2 AND oidc_subject=$3',
      [tenant, branch, subject],
    )).rowCount;
    assertStore(isMember === 1, 'BRANCH_MEMBERSHIP_DENIED', 403);
    const service = new StoreService(db, tenant, branch, subject, role);
    if (isReceipt) {
      const key = id(path.split('/')[2], 'IDEMPOTENCY_KEY');
      const row = await service.first(
        `SELECT response FROM erp.store_requests
         WHERE tenant_id=$1 AND branch_id=$2 AND actor=$3 AND request_key=$4`, [subject, key],
      );
      assertStore(row, 'REQUEST_NOT_FOUND', 404);
      return send(200, row.response);
    }
    assertStore(entry[2].includes(role), 'PERMISSION_DENIED', 403);
    if (!write) return send(200, await entry[3](service, { resource, params: url.searchParams, camera }));

    // Always take the branch lock before reading mutable availability.
    await db.query('SELECT pg_advisory_xact_lock(hashtextextended($1,0))', [tenant + '/' + branch]);
    if (path === '/catalog/items') {
      await db.query('SELECT pg_advisory_xact_lock(hashtextextended($1,0))', ['catalog/' + tenant]);
    } else if (['/sales','/catalog/prices','/purchases','/opening'].includes(path)) {
      // Serialize price selection with activation of the legacy catalog snapshot.
      await db.query('SELECT pg_advisory_xact_lock_shared(hashtextextended($1,0))', ['catalog/' + tenant]);
    }
    const fingerprint = digest({ path, body });
    const existing = await service.first(
      'SELECT request_digest,response FROM erp.store_requests WHERE tenant_id=$1 AND branch_id=$2 AND actor=$3 AND request_key=$4',
      [subject, requestKey],
    );
    if (existing) {
      assertStore(existing.request_digest === fingerprint, 'IDEMPOTENCY_KEY_REUSED', 409);
      return send(200, path === '/cameras/view'
        ? await entry[3](service, { resource, body, camera })
        : existing.response);
    }
    const result = await entry[3](service, { resource, body, camera });
    await service.query(
      'INSERT INTO erp.store_requests (tenant_id,branch_id,actor,request_key,request_digest,response) VALUES ($1,$2,$3,$4,$5,$6)',
      [subject, requestKey, fingerprint, path === '/cameras/view' ? { issued: true } : result],
    );
    await db.query('COMMIT');
    return send(200, result);
  } catch (error) {
    if (error instanceof StoreError) return send(error.status, { error: error.message });
    if (error.code === 'P0001' && [
      'BUSINESS_DAY_SEALED', 'BUSINESS_DAY_NOT_ENDED', 'BUSINESS_DAY_HAS_OPEN_SHIFTS',
      'SHIFT_CLOSED', 'SHIFT_PREVIOUS_BUSINESS_DAY', 'SHIFT_HAS_PENDING_CHECKOUTS',
      'REGISTER_HAS_OPEN_SHIFT', 'STORE_POSTING_WRONG_BUSINESS_DAY', 'DOCUMENT_IS_FINAL',
    ].includes(error.message)) return send(409, { error: error.message });
    if (error.code === '23505') {
      const conflict = error.constraint === 'store_payment_ext_reference' ? 'PAYMENT_REFERENCE_ALREADY_USED'
        : error.constraint === 'store_business_day_seals_pkey' ? 'BUSINESS_DAY_SEALED'
        : error.constraint?.startsWith('purchase_invoices_') ? 'SUPPLIER_INVOICE_ALREADY_RECORDED'
        : 'DUPLICATE_RECORD';
      return send(409, { error: conflict });
    }
    return send(503, { error: 'STORE_UNAVAILABLE' });
  } finally {
    if (db) {
      try { await db.query('ROLLBACK'); } catch { reusable = false; }
      db.release(!reusable);
    }
  }
}
