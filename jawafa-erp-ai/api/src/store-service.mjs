import { randomUUID } from 'node:crypto';
import {
  accounts, assertStore, businessDate, count, dateLabel, divideRounded, expenseAccounts,
  id, label, ledgerLines, normalizePayments, paymentMethods, rows, totalsByMethod,
} from './store-values.mjs';

const unitsPerWhole = 1000n;
const basisPoints = 10000n;
const decimal = value => BigInt(value ?? 0);
const asText = object => Object.fromEntries(Object.entries(object).map(([key, value]) => [key, String(value)]));
const byItem = lines => {
  const items = new Map();
  for (const line of lines) {
    const current = items.get(line.itemCode) ?? 0n;
    items.set(line.itemCode, current + BigInt(line.baseQuantity));
  }
  return items;
};

export class StoreService {
  constructor(db, tenant, branch, actor, role) {
    Object.assign(this, { db, tenant, branch, actor, role });
  }

  query(sql, values = []) {
    return this.db.query(sql, [this.tenant, this.branch, ...values]);
  }

  async first(sql, values) {
    return (await this.query(sql, values)).rows[0];
  }

  async registers() {
    return (await this.query(
      `SELECT register_id, scale_profile, stream_key, playback
         FROM erp.store_registers LEFT JOIN erp.store_cameras USING (tenant_id,branch_id,register_id)
        WHERE tenant_id=$1 AND branch_id=$2 ORDER BY register_id`,
    )).rows;
  }

  async catalog(input) {
    const search = input.get('q')?.trim() ?? '';
    assertStore(search.length <= 120, 'INVALID_CATALOG_SEARCH');
    const registerId = input.get('register');
    let profile = '';
    if (registerId) {
      const register = await this.first(
        'SELECT scale_profile FROM erp.store_registers WHERE tenant_id=$1 AND branch_id=$2 AND register_id=$3',
        [label(registerId, 'REGISTER', 64)],
      );
      assertStore(register, 'REGISTER_NOT_FOUND', 404);
      profile = register.scale_profile ?? '';
    }
    const afterItem = input.get('afterItem') ?? '';
    const afterUnit = input.get('afterUnit') ?? '';
    const { rows: list } = await this.query(
      `SELECT i.item_code,i.family_code,i.description,(i.active AND u.active) AS active,
              u.unit_code,u.base_milliunits_per_unit,u.tax_bps,u.tax_included,
              coalesce(p.price_fils,u.source_price_fils) AS price_fils,p.revision AS price_revision,
              coalesce(k.keys,'[]'::jsonb) AS keys
         FROM erp.store_items i JOIN erp.store_units u USING (tenant_id,item_code)
         LEFT JOIN LATERAL (
           SELECT price_fils,revision FROM erp.store_price_changes
            WHERE tenant_id=$1 AND branch_id=$2 AND item_code=i.item_code AND unit_code=u.unit_code
            ORDER BY revision DESC LIMIT 1
         ) p ON true
         LEFT JOIN LATERAL (
           SELECT jsonb_agg(jsonb_build_object('kind',kind,'code',code,'profile',profile)
             ORDER BY kind,profile,code) AS keys
             FROM erp.store_item_keys
            WHERE tenant_id=$1 AND item_code=i.item_code AND unit_code=u.unit_code
              AND (kind='barcode' OR profile=$4)
         ) k ON true
        WHERE i.tenant_id=$1 AND ($7 OR i.active AND u.active)
          AND (i.item_code,u.unit_code) > ($5,$6)
          AND ($3='' OR strpos(lower(i.description),lower($3))>0 OR i.item_code=$3 OR
               EXISTS (SELECT 1 FROM erp.store_item_keys x
                WHERE x.tenant_id=i.tenant_id AND x.item_code=i.item_code AND x.unit_code=u.unit_code
                  AND x.code=$3 AND (x.kind='barcode' OR x.profile=$4)))
        ORDER BY i.item_code,u.unit_code LIMIT 101`,
      [search, profile, afterItem, afterUnit, input.get('inactive') === '1' && this.role === 'supervisor'],
    );
    const items = list.slice(0, 100);
    const last = items.at(-1);
    const revision = await this.first(
      `SELECT (SELECT digest FROM erp.store_catalog_imports WHERE tenant_id=$1
                ORDER BY imported_at DESC,digest DESC LIMIT 1) AS import_digest,
              (SELECT max(revision) FROM erp.store_price_changes WHERE tenant_id=$1 AND branch_id=$2) AS price_revision`,
    );
    return { items, revision, next: list.length > 100
      ? { item: last.item_code, unit: last.unit_code } : null };
  }

  async effectiveUnit(itemCode, unitCode) {
    const found = await this.first(
      `SELECT i.description,i.family_code,(i.active AND u.active) AS active,u.base_milliunits_per_unit,u.tax_bps,u.tax_included,
              coalesce(p.price_fils,u.source_price_fils) AS price_fils
        FROM erp.store_items i JOIN erp.store_units u USING (tenant_id,item_code)
        LEFT JOIN LATERAL (
          SELECT price_fils FROM erp.store_price_changes WHERE tenant_id=$1 AND branch_id=$2
            AND item_code=i.item_code AND unit_code=u.unit_code ORDER BY revision DESC LIMIT 1
        ) p ON true
        WHERE i.tenant_id=$1 AND i.item_code=$3 AND u.unit_code=$4`, [itemCode, unitCode],
    );
    assertStore(found, 'UNIT_NOT_FOUND', 404);
    return found;
  }

  async updatePrice(body) {
    const item = label(body.itemCode, 'ITEM_CODE');
    const unit = label(body.unitCode, 'UNIT_CODE');
    const price = count(body.priceFils, 'PRICE');
    const current = await this.effectiveUnit(item, unit);
    assertStore(Object.hasOwn(body, 'expectedPriceFils') &&
      (body.expectedPriceFils === null ? current.price_fils === null :
        current.price_fils !== null && count(body.expectedPriceFils, 'EXPECTED_PRICE') === BigInt(current.price_fils)),
    'PRICE_CHANGED', 409);
    const event = await this.first(
      `INSERT INTO erp.store_price_changes
       (tenant_id,branch_id,item_code,unit_code,previous_price_fils,price_fils,changed_by)
       VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING revision,changed_at`,
      [item, unit, current.price_fils, String(price), this.actor],
    );
    return { itemCode: item, unitCode: unit, priceFils: String(price), ...event };
  }

  async priceHistory() {
    return (await this.query(
      `SELECT revision,item_code,unit_code,previous_price_fils,price_fils,changed_by,changed_at
         FROM erp.store_price_changes WHERE tenant_id=$1 AND branch_id=$2
         ORDER BY revision DESC LIMIT 100`,
    )).rows;
  }

  async openShift(body) {
    const register = label(body.registerId, 'REGISTER', 64);
    const opening = count(body.openingFils, 'OPENING_CASH');
    const exists = await this.first(
      'SELECT 1 FROM erp.store_registers WHERE tenant_id=$1 AND branch_id=$2 AND register_id=$3', [register],
    );
    assertStore(exists, 'REGISTER_NOT_FOUND', 404);
    const active = await this.first(
      `SELECT s.shift_id FROM erp.store_shifts s LEFT JOIN erp.store_shift_closures c
         USING (tenant_id,branch_id,shift_id)
        WHERE s.tenant_id=$1 AND s.branch_id=$2 AND s.register_id=$3 AND c.shift_id IS NULL`, [register],
    );
    assertStore(!active, 'REGISTER_HAS_OPEN_SHIFT', 409);
    const shiftId = randomUUID();
    await this.query('INSERT INTO erp.store_shifts (tenant_id,branch_id,shift_id,register_id,opened_by,opening_fils) VALUES ($1,$2,$3,$4,$5,$6)',
      [shiftId, register, this.actor, String(opening)]);
    return { shiftId, registerId: register, openingFils: String(opening) };
  }

  async shifts() {
    return (await this.query(
      `SELECT s.shift_id,s.register_id,s.opened_by,s.opened_at,s.opening_fils,c.closed_at,c.reconciliation
         FROM erp.store_shifts s LEFT JOIN erp.store_shift_closures c USING (tenant_id,branch_id,shift_id)
        WHERE s.tenant_id=$1 AND s.branch_id=$2 AND (s.opened_by=$3 OR $4)
        ORDER BY (c.closed_at IS NOT NULL),s.opened_at DESC LIMIT 100`,
      [this.actor, this.role !== 'clerk'],
    )).rows;
  }

  async activeShift(shiftId) {
    const shift = await this.first(
      `SELECT s.*,c.closed_at FROM erp.store_shifts s LEFT JOIN erp.store_shift_closures c
        USING (tenant_id,branch_id,shift_id)
        WHERE s.tenant_id=$1 AND s.branch_id=$2 AND s.shift_id=$3`, [id(shiftId, 'SHIFT')],
    );
    assertStore(shift && (shift.opened_by === this.actor || this.role === 'supervisor'),
      'SHIFT_NOT_FOUND', 404);
    assertStore(!shift.closed_at, 'SHIFT_CLOSED', 409);
    return shift;
  }

  async closeShift(shiftId, body) {
    const shift = await this.activeShift(shiftId);
    const pending = await this.first(
      `SELECT 1 FROM erp.store_documents d
         LEFT JOIN erp.store_postings p USING (tenant_id,branch_id,document_id)
         LEFT JOIN erp.store_cancellations c USING (tenant_id,branch_id,document_id)
        WHERE d.tenant_id=$1 AND d.branch_id=$2 AND d.shift_id=$3
          AND p.document_id IS NULL AND c.document_id IS NULL LIMIT 1`, [shiftId],
    );
    assertStore(!pending, 'SHIFT_HAS_PENDING_CHECKOUTS', 409);
    const { rows: amounts } = await this.query(
      `SELECT method,sum(amount_fils)::text AS amount FROM erp.store_payments
         WHERE tenant_id=$1 AND branch_id=$2 AND shift_id=$3 GROUP BY method`, [shiftId],
    );
    const recorded = Object.fromEntries(amounts.map(({ method, amount }) => [method, BigInt(amount)]));
    const reconciliation = {};
    for (const method of paymentMethods) {
      const expected = (recorded[method] ?? 0n) + (method === 'cash' ? BigInt(shift.opening_fils) : 0n);
      const raw = body[method];
      const debited = typeof raw === 'string' && raw.startsWith('-');
      assertStore(!debited || method !== 'cash', 'INVALID_CASH');
      const observed = debited ? -count(raw.slice(1), method.toUpperCase()) : count(raw, method.toUpperCase());
      reconciliation[method] = asText({ expectedFils: expected, observedFils: observed, differenceFils: observed - expected });
    }
    await this.query(
      'INSERT INTO erp.store_shift_closures (tenant_id,branch_id,shift_id,closed_by,reconciliation) VALUES ($1,$2,$3,$4,$5)',
      [shiftId, this.actor, reconciliation],
    );
    return { shiftId, reconciliation };
  }

  async sealBusinessDay(body) {
    assertStore(Object.keys(body).length === 1, 'INVALID_SEAL_REQUEST');
    const day = dateLabel(body.businessDate);
    // Insertion uses the database clock and the branch mutation lock, verifies
    // all shifts through that day have closed, and makes the seal irreversible.
    return this.first(
      `INSERT INTO erp.store_business_day_seals (tenant_id,branch_id,business_date,sealed_by)
       VALUES ($1,$2,$3,$4) RETURNING business_date::text AS "businessDate",
         sealed_at AS "sealedAt", sealed_by AS "sealedBy", shift_count AS "shiftCount"`,
      [day, this.actor],
    );
  }

  async businessDaySeals(params) {
    const day = params.has('date') ? dateLabel(params.get('date')) : null;
    return (await this.query(
      `SELECT business_date::text AS "businessDate",sealed_at AS "sealedAt",
         sealed_by AS "sealedBy",shift_count AS "shiftCount"
       FROM erp.store_business_day_seals
       WHERE tenant_id=$1 AND branch_id=$2 AND ($3::date IS NULL OR business_date=$3)
       ORDER BY business_date DESC LIMIT 100`,
      [day],
    )).rows;
  }

  async reservedStock(itemCode) {
    const row = await this.first(
      `SELECT coalesce(sum((line->>'baseQuantity')::numeric),0)::text AS quantity
         FROM erp.store_documents d
         LEFT JOIN erp.store_cancellations c USING (tenant_id,branch_id,document_id)
         LEFT JOIN erp.store_postings p USING (tenant_id,branch_id,document_id)
         CROSS JOIN LATERAL jsonb_array_elements(d.data->'lines') line
        WHERE d.tenant_id=$1 AND d.branch_id=$2 AND d.kind='sale'
          AND c.document_id IS NULL AND p.document_id IS NULL AND line->>'itemCode'=$3`, [itemCode],
    );
    return BigInt(row.quantity);
  }

  async getStock(itemCode) {
    return (await this.first(
      'SELECT quantity_milliunits,carrying_fils,cost_complete FROM erp.store_stock WHERE tenant_id=$1 AND branch_id=$2 AND item_code=$3',
      [itemCode],
    )) ?? { quantity_milliunits: '0', carrying_fils: '0', cost_complete: true };
  }

  async setStock(itemCode, quantity, carrying, costComplete) {
    await this.query(
      `INSERT INTO erp.store_stock
       (tenant_id,branch_id,item_code,quantity_milliunits,carrying_fils,cost_complete) VALUES ($1,$2,$3,$4,$5,$6)
       ON CONFLICT (tenant_id,branch_id,item_code) DO UPDATE
          SET quantity_milliunits=EXCLUDED.quantity_milliunits,carrying_fils=EXCLUDED.carrying_fils,
              cost_complete=EXCLUDED.cost_complete`,
      [itemCode, String(quantity), String(carrying), costComplete],
    );
  }

  async document(kind, data, shiftId = null) {
    const documentId = randomUUID();
    await this.query(
      `INSERT INTO erp.store_documents (tenant_id,branch_id,document_id,kind,shift_id,created_by,data)
       VALUES ($1,$2,$3,$4,$5,$6,$7)`, [documentId, kind, shiftId, this.actor, data],
    );
    return { documentId, kind, ...data };
  }

  async getDocument(documentId) {
    const doc = await this.first(
      `SELECT d.*,p.journal_id,p.business_date::text,p.posted_at,p.data AS posting,c.reason AS cancelled
         FROM erp.store_documents d
         LEFT JOIN erp.store_postings p USING (tenant_id,branch_id,document_id)
         LEFT JOIN erp.store_cancellations c USING (tenant_id,branch_id,document_id)
        WHERE d.tenant_id=$1 AND d.branch_id=$2 AND d.document_id=$3`, [id(documentId, 'DOCUMENT')],
    );
    assertStore(doc && (this.role !== 'clerk' || doc.created_by === this.actor && ['sale','refund'].includes(doc.kind)), 'DOCUMENT_NOT_FOUND', 404);
    return doc;
  }

  async listDocuments(kind) {
    assertStore(!kind || ['sale','refund','purchase','expense','journal','opening','reversal'].includes(kind), 'INVALID_DOCUMENT_KIND');
    assertStore(this.role !== 'clerk' || !kind || ['sale','refund'].includes(kind), 'PERMISSION_DENIED', 403);
    return (await this.query(
      `SELECT d.document_id,d.kind,d.shift_id,d.created_at,d.created_by,d.data,
              p.business_date::text,p.posted_at,p.data AS posting,c.reason AS cancelled
         FROM erp.store_documents d
         LEFT JOIN erp.store_postings p USING (tenant_id,branch_id,document_id)
         LEFT JOIN erp.store_cancellations c USING (tenant_id,branch_id,document_id)
        WHERE d.tenant_id=$1 AND d.branch_id=$2 AND ($3::text IS NULL OR d.kind=$3)
          AND (NOT $5 OR d.created_by=$4 AND d.kind IN ('sale','refund'))
        ORDER BY d.created_at DESC,d.document_id LIMIT 50`,
      [kind, this.actor, this.role === 'clerk'],
    )).rows;
  }

  async cancelDocument(documentId, body) {
    const doc = await this.getDocument(documentId);
    assertStore(doc.created_by === this.actor || this.role === 'supervisor', 'PERMISSION_DENIED', 403);
    assertStore(!doc.posted_at && !doc.cancelled, 'DOCUMENT_IS_FINAL', 409);
    const reason = label(body.reason, 'REASON', 240);
    assertStore(doc.kind !== 'sale' || body.noPaymentCollected === true, 'CONFIRM_NO_PAYMENT_COLLECTED');
    await this.query('INSERT INTO erp.store_cancellations VALUES ($1,$2,$3,$4,$5)',
      [documentId, this.actor, reason]);
    return { documentId, cancelled: true };
  }

  async quote(body) {
    const shift = await this.activeShift(body.shiftId);
    const lines = [];
    let total = 0n;
    let tax = 0n;
    for (const line of rows(body.lines, 'SALE_LINES')) {
      const itemCode = label(line.itemCode, 'ITEM_CODE');
      const unitCode = label(line.unitCode, 'UNIT_CODE');
      const unit = await this.effectiveUnit(itemCode, unitCode);
      assertStore(unit.active, 'ITEM_INACTIVE', 409);
      assertStore(unit.price_fils !== null && unit.tax_bps !== null && unit.tax_included !== null, 'ITEM_PRICE_OR_TAX_UNVERIFIED', 409);
      if (line.expectedPriceFils !== undefined) {
        assertStore(count(line.expectedPriceFils, 'EXPECTED_PRICE') === BigInt(unit.price_fils), 'PRICE_CHANGED', 409);
      }
      const quantity = count(line.quantity, 'QUANTITY', 1n);
      const unitQuantity = quantity * BigInt(unit.base_milliunits_per_unit);
      assertStore(unitQuantity % unitsPerWhole === 0n, 'QUANTITY_CONVERSION_PRECISION');
      const base = unitQuantity / unitsPerWhole;
      const rate = BigInt(unit.tax_bps);
      const value = divideRounded(quantity * BigInt(unit.price_fils), unitsPerWhole);
      const taxFils = divideRounded(value * rate, basisPoints + (unit.tax_included ? rate : 0n));
      const gross = value + (unit.tax_included ? 0n : taxFils);
      total = count(String(total + gross), 'SALE_TOTAL');
      tax += taxFils;
      lines.push({
        itemCode, unitCode, description: unit.description, familyCode: unit.family_code,
        taxBps: unit.tax_bps, taxIncluded: unit.tax_included,
        ...asText({ quantity, baseQuantity: count(String(base), 'BASE_QUANTITY', 1n),
          unitPriceFils: unit.price_fils, totalFils: gross, taxFils }),
      });
    }
    for (const [item, quantity] of byItem(lines)) {
      const stock = await this.getStock(item);
      const reserved = await this.reservedStock(item);
      assertStore(BigInt(stock.quantity_milliunits) >= quantity + reserved, 'INSUFFICIENT_STOCK', 409);
    }
    return this.document('sale', {
      shiftId: shift.shift_id, cashierSubject: this.actor, lines,
      totalFils: String(total), taxFils: String(tax),
    }, shift.shift_id);
  }

  async post(doc, entries, data, { reversalOf = null, payments = [], sign = 1n } = {}) {
    const lines = ledgerLines(entries);
    const journalId = lines.length ? randomUUID() : null;
    const date = businessDate();
    if (journalId) {
      await this.db.query(
        `INSERT INTO erp.journal_headers (tenant_id,journal_id,journal_ref,journal_date,created_by,store_branch_id)
         VALUES ($1,$2,$3,$4,$5,$6)`, [this.tenant, journalId, 'STORE-' + doc.document_id, date, this.actor, this.branch],
      );
      await this.db.query(
        `INSERT INTO erp.journal_lines
         (tenant_id,journal_id,journal_line_id,line_no,account_code,debit_fils,credit_fils)
         SELECT $1,$2,x.id,x.line,x.account,x.debit,x.credit FROM
         jsonb_to_recordset($3::jsonb) x(id uuid,line int,account text,debit bigint,credit bigint)`,
        [this.tenant, journalId, JSON.stringify(lines.map((line, index) => ({
          id: randomUUID(), line: index + 1, account: line.account, debit: line.debitFils, credit: line.creditFils,
        })))],
      );
    }
    const posted = await this.first(
      `INSERT INTO erp.store_postings (tenant_id,branch_id,document_id,journal_id,actor,business_date,reversal_of,data)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8) RETURNING posted_at`,
      [doc.document_id, journalId, this.actor, date, reversalOf, data],
    );
    if (payments.length) {
      await this.query(
        `INSERT INTO erp.store_payments (tenant_id,branch_id,document_id,shift_id,business_date,line_no,method,amount_fils,reference,channel)
         SELECT $1,$2,$3,$4,$5,p.line,p.method,p.amount,p.reference,p.channel FROM
         jsonb_to_recordset($6::jsonb) p(line int,method text,amount bigint,reference text,channel text)`,
        [doc.document_id, doc.shift_id, date, JSON.stringify(payments.map((payment, index) => ({
          ...payment, line: index + 1, amount: String(sign * BigInt(payment.amountFils)),
        })))],
      );
    }
    return { documentId: doc.document_id, journalId, businessDate: date, ...posted, ...data };
  }

  async confirmSale(documentId, body) {
    const doc = await this.getDocument(documentId);
    assertStore(doc.kind === 'sale', 'SALE_NOT_FOUND', 404);
    assertStore(!doc.posted_at && !doc.cancelled, 'DOCUMENT_IS_FINAL', 409);
    const shift = await this.activeShift(doc.shift_id);
    const { payments, changeFils } = normalizePayments(body.payments, doc.data.totalFils);
    const costs = Object.create(null);
    const incompleteItems = [];
    let costTotal = 0n;
    for (const [item, quantity] of byItem(doc.data.lines)) {
      const stock = await this.getStock(item);
      const available = BigInt(stock.quantity_milliunits);
      assertStore(available >= quantity, 'INSUFFICIENT_STOCK', 409);
      const carrying = BigInt(stock.carrying_fils);
      const cost = divideRounded(carrying * quantity, available);
      await this.setStock(item, available - quantity, carrying - cost,
        available === quantity || stock.cost_complete);
      if (!stock.cost_complete) incompleteItems.push(item);
      costTotal += cost;
      costs[item] = String(cost);
    }
    const total = BigInt(doc.data.totalFils);
    const tax = BigInt(doc.data.taxFils);
    const camera = await this.first('SELECT stream_key,playback FROM erp.store_cameras WHERE tenant_id=$1 AND branch_id=$2 AND register_id=$3',
      [shift.register_id]);
    return this.post(doc, [
      ...payments.map(p => [accounts[p.method], BigInt(p.amountFils)]),
      [accounts.sales, -(total - tax)], [accounts.outputTax, -tax],
      [accounts.cost, costTotal], [accounts.inventory, -costTotal],
    ], {
      ...doc.data, changeFils, costs, costFils: String(costTotal),
      costIncomplete: incompleteItems.length > 0, incompleteItems,
      paymentsFils: asText(totalsByMethod(payments)),
      camera: camera ? { registerId: shift.register_id, ...camera } : null,
    }, { payments });
  }

  async refund(documentId, body) {
    const original = await this.getDocument(documentId);
    assertStore(original.kind === 'sale' && original.posted_at, 'POSTED_SALE_NOT_FOUND', 404);
    const already = await this.first(
      'SELECT 1 FROM erp.store_postings WHERE tenant_id=$1 AND branch_id=$2 AND reversal_of=$3', [documentId],
    );
    assertStore(!already, 'SALE_ALREADY_REVERSED', 409);
    const shift = await this.activeShift(body.shiftId);
    const reason = label(body.reason, 'REASON', 240);
    const { payments } = normalizePayments(body.payments, original.data.totalFils, true);
    const paid = (await this.query(
      'SELECT method,amount_fils AS "amountFils" FROM erp.store_payments WHERE tenant_id=$1 AND branch_id=$2 AND document_id=$3',
      [documentId],
    )).rows;
    const reversed = totalsByMethod(payments);
    const originalTotals = totalsByMethod(paid);
    assertStore(paymentMethods.every(method => reversed[method] === originalTotals[method]), 'REFUND_METHOD_TOTAL_MISMATCH');
    for (const [item, quantity] of byItem(original.data.lines)) {
      const stock = await this.getStock(item);
      const cost = BigInt(original.posting.costs[item]);
      await this.setStock(item, BigInt(stock.quantity_milliunits) + quantity,
        BigInt(stock.carrying_fils) + cost, stock.cost_complete && !original.posting.incompleteItems.includes(item));
    }
    const draft = await this.document('refund', {
      ...original.data, shiftId: shift.shift_id, cashierSubject: this.actor, reason, reversalOf: documentId,
    }, shift.shift_id);
    const total = BigInt(draft.totalFils);
    const tax = BigInt(draft.taxFils);
    const cost = BigInt(original.posting.costFils);
    return this.post({ document_id: draft.documentId, shift_id: shift.shift_id }, [
      ...payments.map(p => [accounts[p.method], -BigInt(p.amountFils)]),
      [accounts.sales, total - tax], [accounts.outputTax, tax], [accounts.cost, -cost], [accounts.inventory, cost],
    ], {
      ...draft, costFils: String(cost), costIncomplete: original.posting.costIncomplete,
    }, { reversalOf: documentId, payments, sign: -1n });
  }

  async suppliers() {
    return (await this.db.query(
      'SELECT supplier_id,supplier_code,legal_name FROM erp.suppliers WHERE tenant_id=$1 ORDER BY supplier_code LIMIT 200',
      [this.tenant],
    )).rows;
  }

  async purchase(body) {
    const supplierId = id(body.supplierId, 'SUPPLIER');
    const supplier = (await this.db.query(
      'SELECT legal_name FROM erp.suppliers WHERE tenant_id=$1 AND supplier_id=$2', [this.tenant, supplierId],
    )).rows[0];
    assertStore(supplier, 'SUPPLIER_NOT_FOUND', 404);
    const reference = label(body.invoiceNumber, 'INVOICE_NUMBER', 120);
    const normalized = (await this.db.query(
      'SELECT erp.normalize_supplier_invoice_ref($1) AS reference', [reference],
    )).rows[0].reference;
    assertStore(normalized, 'INVALID_INVOICE_NUMBER');
    const invoiceDate = dateLabel(body.invoiceDate);
    assertStore(invoiceDate <= businessDate(), 'FUTURE_INVOICE_DATE');
    assertStore(['cash','transfer','payable'].includes(body.settlement), 'INVALID_PURCHASE_SETTLEMENT');
    const lines = [];
    let net = 0n;
    let tax = 0n;
    for (const line of rows(body.lines, 'PURCHASE_LINES')) {
      const itemCode = label(line.itemCode, 'ITEM_CODE');
      const unitCode = label(line.unitCode, 'UNIT_CODE');
      const unit = await this.effectiveUnit(itemCode, unitCode);
      const quantity = count(line.quantity, 'QUANTITY', 1n);
      const converted = quantity * BigInt(unit.base_milliunits_per_unit);
      assertStore(converted % unitsPerWhole === 0n, 'QUANTITY_CONVERSION_PRECISION');
      const baseQuantity = count(String(converted / unitsPerWhole), 'BASE_QUANTITY', 1n);
      const netFils = count(line.netFils, 'PURCHASE_NET', 0n);
      const taxFils = count(line.taxFils, 'PURCHASE_TAX', 0n);
      net += netFils;
      tax += taxFils;
      lines.push({ itemCode, unitCode, ...asText({ quantity, baseQuantity, netFils, taxFils }) });
    }
    const total = count(String(net + tax), 'PURCHASE_TOTAL', 1n);
    return this.document('purchase', {
      supplierId, supplierName: supplier.legal_name, reference, invoiceDate, settlement: body.settlement, lines,
      ...asText({ netFils: net, taxFils: tax, totalFils: total }),
    });
  }

  async expense(body) {
    const account = label(body.account, 'EXPENSE_ACCOUNT');
    assertStore(expenseAccounts.includes(account), 'INVALID_EXPENSE_ACCOUNT');
    assertStore(['cash','transfer','payable'].includes(body.settlement), 'INVALID_EXPENSE_SETTLEMENT');
    const amount = count(body.amountFils, 'EXPENSE_AMOUNT', 1n);
    return this.document('expense', {
      account, settlement: body.settlement, totalFils: String(amount),
      description: label(body.description, 'DESCRIPTION', 240),
    });
  }

  async manualJournal(body) {
    const reference = label(body.description, 'DESCRIPTION', 240);
    const validAccounts = new Set(Object.values(accounts).filter(code => code !== accounts.inventory));
    const entries = [];
    for (const line of rows(body.lines, 'JOURNAL_LINES', 2)) {
      assertStore(validAccounts.has(line.account), 'INVALID_LEDGER_ACCOUNT');
      const debit = count(line.debitFils, 'DEBIT');
      const credit = count(line.creditFils, 'CREDIT');
      assertStore((debit > 0n) !== (credit > 0n), 'EXACTLY_ONE_JOURNAL_SIDE_REQUIRED');
      entries.push([line.account, debit - credit]);
    }
    const lines = ledgerLines(entries);
    assertStore(lines.length >= 2, 'EMPTY_JOURNAL');
    return this.document('journal', { description: reference, lines });
  }

  async opening(body) {
    const source = label(body.source, 'OPENING_SOURCE', 240);
    const lines = [];
    const seen = new Set();
    for (const row of rows(body.lines, 'OPENING_LINES')) {
      const itemCode = label(row.itemCode, 'ITEM_CODE');
      assertStore(!seen.has(itemCode), 'DUPLICATE_OPENING_ITEM');
      seen.add(itemCode);
      const item = await this.db.query(
        'SELECT 1 FROM erp.store_items WHERE tenant_id=$1 AND item_code=$2', [this.tenant, itemCode],
      );
      assertStore(item.rowCount === 1, 'ITEM_NOT_FOUND', 404);
      lines.push({ itemCode, quantity: String(count(row.quantity, 'QUANTITY', 1n)),
        costFils: row.costFils === null ? null : String(count(row.costFils, 'OPENING_COST')) });
    }
    return this.document('opening', { source, lines });
  }

  async approve(documentId) {
    const doc = await this.getDocument(documentId);
    assertStore(['purchase','expense','journal','opening'].includes(doc.kind), 'APPROVAL_NOT_SUPPORTED');
    assertStore(!doc.posted_at && !doc.cancelled, 'DOCUMENT_IS_FINAL', 409);
    assertStore(doc.created_by !== this.actor, 'INDEPENDENT_APPROVER_REQUIRED', 403);
    const data = doc.data;
    if (doc.kind === 'expense') {
      const total = BigInt(data.totalFils);
      return this.post(doc, [[data.account, total], [accounts[data.settlement], -total]], data);
    }
    if (doc.kind === 'journal') {
      return this.post(doc, data.lines.map(line => [line.account, BigInt(line.debitFils) - BigInt(line.creditFils)]), data);
    }
    if (doc.kind === 'opening') {
      let value = 0n;
      for (const line of data.lines) {
        const previous = await this.first('SELECT 1 FROM erp.store_stock WHERE tenant_id=$1 AND branch_id=$2 AND item_code=$3', [line.itemCode]);
        assertStore(!previous, 'OPENING_STOCK_ALREADY_RECORDED', 409);
        const cost = line.costFils === null ? null : BigInt(line.costFils);
        await this.setStock(line.itemCode, BigInt(line.quantity), cost ?? 0n, cost !== null);
        value += cost ?? 0n;
      }
      return this.post(doc, [[accounts.inventory, value], [accounts.opening, -value]], data);
    }
    await this.db.query(
      `INSERT INTO erp.purchase_invoices
       (tenant_id,purchase_invoice_id,supplier_id,original_invoice_number,invoice_date,total_fils,created_by,store_branch_id)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8)`,
      [this.tenant, documentId, data.supplierId, data.reference, data.invoiceDate, data.totalFils, doc.created_by, this.branch],
    );
    const stockByItem = new Map();
    for (const [index, line] of data.lines.entries()) {
      await this.db.query(
        `INSERT INTO erp.purchase_invoice_lines
         (tenant_id,line_id,purchase_invoice_id,line_no,item_reference,quantity_milliunits,net_fils,tax_fils)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8)`,
        [this.tenant, randomUUID(), documentId, index + 1, line.itemCode, line.baseQuantity, line.netFils, line.taxFils],
      );
      const added = stockByItem.get(line.itemCode) ?? { quantity: 0n, value: 0n };
      added.quantity += BigInt(line.baseQuantity);
      added.value += BigInt(line.netFils);
      stockByItem.set(line.itemCode, added);
    }
    for (const [item, added] of stockByItem) {
      const previous = await this.getStock(item);
      await this.setStock(item, BigInt(previous.quantity_milliunits) + added.quantity,
        BigInt(previous.carrying_fils) + added.value, previous.cost_complete);
    }
    return this.post(doc, [
      [accounts.inventory, BigInt(data.netFils)], [accounts.inputTax, BigInt(data.taxFils)],
      [accounts[data.settlement], -BigInt(data.totalFils)],
    ], data);
  }

  async reverseAccounting(documentId, body) {
    const original = await this.getDocument(documentId);
    assertStore(['purchase','expense','journal'].includes(original.kind) &&
      original.posted_at && original.journal_id, 'REVERSAL_NOT_SUPPORTED');
    assertStore(original.created_by !== this.actor, 'INDEPENDENT_APPROVER_REQUIRED', 403);
    const reason = label(body.reason, 'REASON', 240);
    const existing = await this.first(
      'SELECT 1 FROM erp.store_postings WHERE tenant_id=$1 AND branch_id=$2 AND reversal_of=$3', [documentId],
    );
    assertStore(!existing, 'DOCUMENT_ALREADY_REVERSED', 409);
    if (original.kind === 'purchase') {
      const items = new Map();
      for (const line of original.data.lines) {
        const current = items.get(line.itemCode) ?? { quantity: 0n, value: 0n };
        current.quantity += BigInt(line.baseQuantity);
        current.value += BigInt(line.netFils);
        items.set(line.itemCode, current);
      }
      for (const [item, reversal] of items) {
        const stock = await this.getStock(item);
        const remaining = BigInt(stock.quantity_milliunits) - reversal.quantity;
        const value = BigInt(stock.carrying_fils) - reversal.value;
        assertStore(remaining >= await this.reservedStock(item) &&
          value >= 0n && (remaining !== 0n || value === 0n), 'PURCHASE_REVERSAL_STOCK_MISMATCH', 409);
        await this.setStock(item, remaining, value, remaining === 0n || stock.cost_complete);
      }
    }
    const lines = (await this.db.query(
      'SELECT account_code,debit_fils,credit_fils FROM erp.journal_lines WHERE tenant_id=$1 AND journal_id=$2',
      [this.tenant, original.journal_id],
    )).rows;
    const reversal = await this.document('reversal', {
      originalKind: original.kind, reversalOf: documentId, reason,
      totalFils: original.data.totalFils ?? null,
    });
    return this.post({ document_id: reversal.documentId },
      lines.map(line => [line.account_code, BigInt(line.credit_fils) - BigInt(line.debit_fils)]),
      reversal, { reversalOf: documentId });
  }

  async report(input) {
    const from = dateLabel(input.get('from') ?? businessDate());
    const to = dateLabel(input.get('to') ?? from);
    assertStore(from <= to && Date.parse(to) - Date.parse(from) <= 366 * 86400000, 'INVALID_REPORT_PERIOD');
    const values = [from, to];
    const activity = await this.first(
      `SELECT
        coalesce(sum((p.data->>'totalFils')::numeric) FILTER (WHERE d.kind='sale'),0)::text AS sales,
        coalesce(sum((p.data->>'totalFils')::numeric) FILTER (WHERE d.kind='refund'),0)::text AS refunds,
        (coalesce(sum((p.data->>'totalFils')::numeric) FILTER (WHERE d.kind='purchase'),0)
        - coalesce(sum((p.data->>'totalFils')::numeric)
          FILTER (WHERE d.kind='reversal' AND p.data->>'originalKind'='purchase'),0))::text AS purchases,
        count(*) FILTER (WHERE d.kind='sale')::int AS sale_count,
        count(*) FILTER (WHERE p.data->>'costIncomplete'='true')::int AS incomplete_count
       FROM erp.store_postings p JOIN erp.store_documents d USING (tenant_id,branch_id,document_id)
       WHERE p.tenant_id=$1 AND p.branch_id=$2 AND p.business_date BETWEEN $3 AND $4`, values,
    );
    const { rows: balances } = await this.query(
      `SELECT account_code,(sum(debit_fils::numeric)-sum(credit_fils::numeric))::text AS amount
       FROM erp.store_postings p JOIN erp.journal_lines j USING (tenant_id,journal_id)
       WHERE p.tenant_id=$1 AND p.branch_id=$2 AND p.business_date BETWEEN $3 AND $4 GROUP BY account_code`, values,
    );
    const map = Object.fromEntries(balances.map(row => [row.account_code, row.amount]));
    const revenue = -decimal(map[accounts.sales]);
    const cost = decimal(map[accounts.cost]);
    const expenses = expenseAccounts.reduce((total, account) => total + decimal(map[account]), 0n);
    const { rows: payments } = await this.query(
      `SELECT method,sum(amount_fils::numeric)::text AS amount FROM erp.store_payments
       WHERE tenant_id=$1 AND branch_id=$2 AND business_date BETWEEN $3 AND $4 GROUP BY method`, values,
    );
    return {
      from, to, currency: 'JOD', timezone: 'Asia/Amman', salesCount: activity.sale_count,
      costsComplete: activity.incomplete_count === 0, accountBalancesFils: map,
      ...asText({ grossSalesFils: activity.sales, refundsFils: activity.refunds,
        netReceiptsFils: decimal(activity.sales) - decimal(activity.refunds),
        netSalesFils: revenue, purchasesFils: activity.purchases, expensesFils: expenses, knownCostFils: cost }),
      grossProfitFils: activity.incomplete_count ? null : String(revenue - cost),
      netResultFils: activity.incomplete_count ? null : String(revenue - cost - expenses),
      paymentsFils: asText({ cash: 0n, card: 0n, transfer: 0n,
        ...Object.fromEntries(payments.map(row => [row.method, row.amount])) }),
    };
  }

  async registerCamera(body, canAssign) {
    const registerId = label(body.registerId, 'REGISTER', 64);
    const key = label(body.streamKey, 'CAMERA_STREAM', 64);
    assertStore(canAssign(key) && typeof body.playback === 'boolean', 'CAMERA_STREAM_NOT_CONFIGURED');
    const register = await this.first(
      'SELECT 1 FROM erp.store_registers WHERE tenant_id=$1 AND branch_id=$2 AND register_id=$3', [registerId],
    );
    assertStore(register, 'REGISTER_NOT_FOUND', 404);
    await this.query(
      `INSERT INTO erp.store_cameras (tenant_id,branch_id,register_id,stream_key,playback,changed_by)
       VALUES ($1,$2,$3,$4,$5,$6)
       ON CONFLICT (tenant_id,branch_id,register_id) DO UPDATE
       SET stream_key=EXCLUDED.stream_key,playback=EXCLUDED.playback,changed_by=EXCLUDED.changed_by`,
      [registerId, key, body.playback, this.actor],
    );
    return { registerId, streamKey: key, playback: body.playback };
  }
}
