-- Independent Jawafa ERP PostgreSQL only. Do not apply to TrustSoft/Jawafa_DB.
-- This migration never rewrites a previously recorded receipt or business_date.
BEGIN;

-- FORCE RLS already applies to the source tables. Fail closed rather than
-- silently backfill only the currently selected branch or no rows at all.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles
      WHERE rolname=current_user AND (rolsuper OR rolbypassrls)) THEN
    RAISE EXCEPTION 'STORE_LEDGER_MIGRATION_REQUIRES_CROSS_TENANT_BACKFILL';
  END IF;
END $$;

LOCK TABLE erp.store_documents, erp.store_postings, erp.store_items,
  erp.store_units IN SHARE ROW EXCLUSIVE MODE;

-- A posted accounting journal contributes exactly once to store reports.
-- Existing duplicates fail migration rather than being reclassified silently.
CREATE UNIQUE INDEX store_posted_journal_once ON erp.store_postings (tenant_id,journal_id)
  WHERE journal_id IS NOT NULL;

CREATE FUNCTION erp.store_business_day(event_at timestamptz)
RETURNS date LANGUAGE sql STABLE STRICT SET search_path=pg_catalog
AS $$
  SELECT ((event_at AT TIME ZONE 'Asia/Amman') - interval '1 hour')::date
$$;

CREATE TABLE erp.store_sold_units (
  tenant_id uuid NOT NULL,
  item_code text NOT NULL,
  unit_code text NOT NULL,
  PRIMARY KEY (tenant_id, item_code, unit_code),
  FOREIGN KEY (tenant_id, item_code, unit_code)
    REFERENCES erp.store_units(tenant_id,item_code,unit_code) ON UPDATE RESTRICT ON DELETE RESTRICT
);
ALTER TABLE erp.store_sold_units ENABLE ROW LEVEL SECURITY;
ALTER TABLE erp.store_sold_units FORCE ROW LEVEL SECURITY;
CREATE POLICY sold_units_tenant ON erp.store_sold_units
  USING (tenant_id=nullif(current_setting('erp.tenant_id',true),'')::uuid);
GRANT SELECT, INSERT ON erp.store_sold_units TO erp_store_runtime;

-- A missing historic item/unit intentionally aborts the release; no repair
-- or rewrite is attempted. Existing sale amounts, descriptions and dates
-- remain the originally issued snapshots.
INSERT INTO erp.store_sold_units(tenant_id,item_code,unit_code)
SELECT DISTINCT d.tenant_id,line->>'itemCode',line->>'unitCode'
FROM erp.store_documents d JOIN erp.store_postings p
  USING (tenant_id,branch_id,document_id)
CROSS JOIN LATERAL jsonb_array_elements(d.data->'lines') line
WHERE d.kind='sale';

CREATE TABLE erp.store_business_day_seals (
  tenant_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  business_date date NOT NULL,
  sealed_by text NOT NULL CHECK (length(sealed_by) BETWEEN 1 AND 255),
  sealed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  shift_count integer NOT NULL DEFAULT 0,
  PRIMARY KEY (tenant_id, branch_id, business_date),
  FOREIGN KEY (tenant_id,branch_id) REFERENCES erp.store_branches
);
ALTER TABLE erp.store_business_day_seals ENABLE ROW LEVEL SECURITY;
ALTER TABLE erp.store_business_day_seals FORCE ROW LEVEL SECURITY;
CREATE POLICY business_day_branch ON erp.store_business_day_seals USING (
  tenant_id=nullif(current_setting('erp.tenant_id',true),'')::uuid AND
  branch_id=nullif(current_setting('erp.branch_id',true),'')::uuid
);
GRANT SELECT, INSERT ON erp.store_business_day_seals TO erp_store_runtime;

-- The store API already uses this exact lock key. Triggers independently
-- acquire it as well so alternate mutation paths cannot race a close.
-- READ COMMITTED is required: after waiting, trigger queries must see the
-- commit that owns a preceding lock, not an older transaction snapshot.
CREATE FUNCTION erp.store_ledger_lock(t uuid,b uuid)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  IF current_setting('transaction_isolation') <> 'read committed' THEN
    RAISE EXCEPTION 'STORE_LEDGER_REQUIRES_READ_COMMITTED';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(t::text || '/' || b::text,0));
END $$;

CREATE FUNCTION erp.store_require_open_day(t uuid,b uuid,d date)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM erp.store_business_day_seals
     WHERE tenant_id=t AND branch_id=b AND business_date=d) THEN
    RAISE EXCEPTION 'BUSINESS_DAY_SEALED';
  END IF;
END $$;

CREATE FUNCTION erp.store_require_open_shift(t uuid,b uuid,s uuid,at_time timestamptz)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE start_at timestamptz;
BEGIN
  IF EXISTS (SELECT 1 FROM erp.store_shift_closures WHERE tenant_id=t AND branch_id=b AND shift_id=s) THEN
    RAISE EXCEPTION 'SHIFT_CLOSED';
  END IF;
  SELECT opened_at INTO start_at FROM erp.store_shifts
    WHERE tenant_id=t AND branch_id=b AND shift_id=s;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIFT_NOT_FOUND'; END IF;
  IF erp.store_business_day(start_at) <> erp.store_business_day(at_time) THEN
    RAISE EXCEPTION 'SHIFT_PREVIOUS_BUSINESS_DAY';
  END IF;
  PERFORM erp.store_require_open_day(t,b,erp.store_business_day(start_at));
END $$;

CREATE FUNCTION erp.store_guard_shift_open()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  PERFORM erp.store_ledger_lock(NEW.tenant_id,NEW.branch_id);
  NEW.opened_at := clock_timestamp();
  PERFORM erp.store_require_open_day(NEW.tenant_id,NEW.branch_id,erp.store_business_day(NEW.opened_at));
  IF EXISTS (SELECT 1 FROM erp.store_shifts s LEFT JOIN erp.store_shift_closures c
      USING (tenant_id,branch_id,shift_id)
      WHERE s.tenant_id=NEW.tenant_id AND s.branch_id=NEW.branch_id AND
        s.register_id=NEW.register_id AND c.shift_id IS NULL) THEN
    RAISE EXCEPTION 'REGISTER_HAS_OPEN_SHIFT';
  END IF;
  RETURN NEW;
END $$;

CREATE FUNCTION erp.store_guard_shift_close()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE shift_day date;
BEGIN
  PERFORM erp.store_ledger_lock(NEW.tenant_id,NEW.branch_id);
  NEW.closed_at := clock_timestamp();
  SELECT erp.store_business_day(opened_at) INTO shift_day FROM erp.store_shifts
    WHERE tenant_id=NEW.tenant_id AND branch_id=NEW.branch_id AND shift_id=NEW.shift_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIFT_NOT_FOUND'; END IF;
  PERFORM erp.store_require_open_day(NEW.tenant_id,NEW.branch_id,shift_day);
  IF EXISTS (SELECT 1 FROM erp.store_documents d
      LEFT JOIN erp.store_postings p USING (tenant_id,branch_id,document_id)
      LEFT JOIN erp.store_cancellations c USING (tenant_id,branch_id,document_id)
      WHERE d.tenant_id=NEW.tenant_id AND d.branch_id=NEW.branch_id AND
        d.shift_id=NEW.shift_id AND p.document_id IS NULL AND c.document_id IS NULL) THEN
    RAISE EXCEPTION 'SHIFT_HAS_PENDING_CHECKOUTS';
  END IF;
  RETURN NEW;
END $$;

CREATE FUNCTION erp.store_guard_day_seal()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  PERFORM erp.store_ledger_lock(NEW.tenant_id,NEW.branch_id);
  NEW.sealed_at := clock_timestamp();
  IF NEW.business_date >= erp.store_business_day(NEW.sealed_at) THEN
    RAISE EXCEPTION 'BUSINESS_DAY_NOT_ENDED';
  END IF;
  IF EXISTS (SELECT 1 FROM erp.store_shifts s LEFT JOIN erp.store_shift_closures c
       USING (tenant_id,branch_id,shift_id)
       WHERE s.tenant_id=NEW.tenant_id AND s.branch_id=NEW.branch_id AND
         erp.store_business_day(s.opened_at)<=NEW.business_date AND c.shift_id IS NULL) THEN
    RAISE EXCEPTION 'BUSINESS_DAY_HAS_OPEN_SHIFTS';
  END IF;
  SELECT count(*)::integer INTO NEW.shift_count FROM erp.store_shifts s
    WHERE s.tenant_id=NEW.tenant_id AND s.branch_id=NEW.branch_id AND
      erp.store_business_day(s.opened_at)=NEW.business_date;
  RETURN NEW;
END $$;

CREATE FUNCTION erp.store_guard_document_insert()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  PERFORM erp.store_ledger_lock(NEW.tenant_id,NEW.branch_id);
  NEW.created_at := clock_timestamp();
  IF NEW.shift_id IS NOT NULL THEN
    PERFORM erp.store_require_open_shift(NEW.tenant_id,NEW.branch_id,NEW.shift_id,NEW.created_at);
  END IF;
  RETURN NEW;
END $$;

CREATE FUNCTION erp.store_guard_document_post()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE doc erp.store_documents%ROWTYPE;
BEGIN
  PERFORM erp.store_ledger_lock(NEW.tenant_id,NEW.branch_id);
  NEW.posted_at := clock_timestamp();
  PERFORM erp.store_require_open_day(NEW.tenant_id,NEW.branch_id,NEW.business_date);
  IF NEW.business_date <> erp.store_business_day(NEW.posted_at) THEN
    RAISE EXCEPTION 'STORE_POSTING_WRONG_BUSINESS_DAY';
  END IF;
  SELECT * INTO doc FROM erp.store_documents WHERE tenant_id=NEW.tenant_id AND
    branch_id=NEW.branch_id AND document_id=NEW.document_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'DOCUMENT_NOT_FOUND'; END IF;
  IF EXISTS (SELECT 1 FROM erp.store_cancellations WHERE tenant_id=doc.tenant_id AND
      branch_id=doc.branch_id AND document_id=doc.document_id) THEN
    RAISE EXCEPTION 'DOCUMENT_IS_FINAL';
  END IF;
  IF doc.shift_id IS NOT NULL THEN
    PERFORM erp.store_require_open_shift(doc.tenant_id,doc.branch_id,doc.shift_id,NEW.posted_at);
    IF NEW.data->'lines' IS DISTINCT FROM doc.data->'lines' OR
       NEW.data->'totalFils' IS DISTINCT FROM doc.data->'totalFils' OR
       NEW.data->'taxFils' IS DISTINCT FROM doc.data->'taxFils' THEN
      RAISE EXCEPTION 'STORE_RECEIPT_SNAPSHOT_MISMATCH';
    END IF;
    IF doc.kind='sale' THEN
      IF jsonb_typeof(doc.data->'lines') IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'STORE_RECEIPT_SNAPSHOT_MISMATCH';
      END IF;
      IF jsonb_array_length(doc.data->'lines')=0 THEN
        RAISE EXCEPTION 'STORE_RECEIPT_SNAPSHOT_MISMATCH';
      END IF;
      INSERT INTO erp.store_sold_units(tenant_id,item_code,unit_code)
        SELECT DISTINCT doc.tenant_id,line->>'itemCode',line->>'unitCode'
        FROM jsonb_array_elements(doc.data->'lines') line ON CONFLICT DO NOTHING;
    END IF;
  END IF;
  IF NEW.journal_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM erp.journal_headers h
      WHERE h.tenant_id=NEW.tenant_id AND h.journal_id=NEW.journal_id AND
        h.store_branch_id=NEW.branch_id AND h.journal_date=NEW.business_date) THEN
    RAISE EXCEPTION 'STORE_JOURNAL_SCOPE_MISMATCH';
  END IF;
  RETURN NEW;
END $$;

CREATE FUNCTION erp.store_guard_document_cancel()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE s uuid;
BEGIN
  PERFORM erp.store_ledger_lock(NEW.tenant_id,NEW.branch_id);
  SELECT shift_id INTO s FROM erp.store_documents WHERE tenant_id=NEW.tenant_id AND
    branch_id=NEW.branch_id AND document_id=NEW.document_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'DOCUMENT_NOT_FOUND'; END IF;
  IF EXISTS (SELECT 1 FROM erp.store_postings WHERE tenant_id=NEW.tenant_id AND
      branch_id=NEW.branch_id AND document_id=NEW.document_id) THEN
    RAISE EXCEPTION 'DOCUMENT_IS_FINAL';
  END IF;
  IF s IS NOT NULL THEN
    -- Permit cancellation of failed, unpaid drafts after midnight so the
    -- prior shift can be closed; do not permit new posting to that shift.
    IF EXISTS (SELECT 1 FROM erp.store_shift_closures WHERE tenant_id=NEW.tenant_id AND
        branch_id=NEW.branch_id AND shift_id=s) THEN RAISE EXCEPTION 'SHIFT_CLOSED'; END IF;
    PERFORM erp.store_require_open_day(NEW.tenant_id,NEW.branch_id,(
        SELECT erp.store_business_day(opened_at) FROM erp.store_shifts
        WHERE tenant_id=NEW.tenant_id AND branch_id=NEW.branch_id AND shift_id=s));
  END IF;
  RETURN NEW;
END $$;

CREATE FUNCTION erp.store_guard_payment_insert()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  PERFORM erp.store_ledger_lock(NEW.tenant_id,NEW.branch_id);
  PERFORM erp.store_require_open_day(NEW.tenant_id,NEW.branch_id,NEW.business_date);
  PERFORM erp.store_require_open_shift(NEW.tenant_id,NEW.branch_id,NEW.shift_id,clock_timestamp());
  IF NOT EXISTS (SELECT 1 FROM erp.store_documents d JOIN erp.store_postings p
      USING (tenant_id,branch_id,document_id) WHERE d.tenant_id=NEW.tenant_id AND
      d.branch_id=NEW.branch_id AND d.document_id=NEW.document_id AND
      d.shift_id=NEW.shift_id AND p.business_date=NEW.business_date) THEN
    RAISE EXCEPTION 'STORE_PAYMENT_SCOPE_MISMATCH';
  END IF;
  RETURN NEW;
END $$;

CREATE FUNCTION erp.store_guard_posted_journal_insert()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE b uuid;
BEGIN
  SELECT store_branch_id INTO b FROM erp.journal_headers
    WHERE tenant_id=NEW.tenant_id AND journal_id=NEW.journal_id;
  IF b IS NULL THEN RETURN NEW; END IF;
  -- The runtime's tenant-wide journal view must not allow line inserts in
  -- another branch. A privileged repair role still cannot alter posted lines.
  IF pg_has_role(current_user,'erp_store_runtime','USAGE') AND
     NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname=current_user AND (rolsuper OR rolbypassrls)) AND
     b IS DISTINCT FROM nullif(current_setting('erp.branch_id',true),'')::uuid THEN
    RAISE EXCEPTION 'STORE_JOURNAL_SCOPE_MISMATCH';
  END IF;
  PERFORM erp.store_ledger_lock(NEW.tenant_id,b);
  IF EXISTS (SELECT 1 FROM erp.store_postings WHERE tenant_id=NEW.tenant_id AND
       branch_id=b AND journal_id=NEW.journal_id) THEN
    RAISE EXCEPTION 'STORE_JOURNAL_ALREADY_POSTED';
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER store_guard_before_shift_open BEFORE INSERT ON erp.store_shifts
  FOR EACH ROW EXECUTE FUNCTION erp.store_guard_shift_open();
CREATE TRIGGER store_guard_before_shift_close BEFORE INSERT ON erp.store_shift_closures
  FOR EACH ROW EXECUTE FUNCTION erp.store_guard_shift_close();
CREATE TRIGGER store_guard_before_day_seal BEFORE INSERT ON erp.store_business_day_seals
  FOR EACH ROW EXECUTE FUNCTION erp.store_guard_day_seal();
CREATE TRIGGER store_guard_before_document BEFORE INSERT ON erp.store_documents
  FOR EACH ROW EXECUTE FUNCTION erp.store_guard_document_insert();
CREATE TRIGGER store_guard_before_posting BEFORE INSERT ON erp.store_postings
  FOR EACH ROW EXECUTE FUNCTION erp.store_guard_document_post();
CREATE TRIGGER store_guard_before_cancel BEFORE INSERT ON erp.store_cancellations
  FOR EACH ROW EXECUTE FUNCTION erp.store_guard_document_cancel();
CREATE TRIGGER store_guard_before_payment BEFORE INSERT ON erp.store_payments
  FOR EACH ROW EXECUTE FUNCTION erp.store_guard_payment_insert();
CREATE TRIGGER store_guard_before_journal_line BEFORE INSERT ON erp.journal_lines
  FOR EACH ROW EXECUTE FUNCTION erp.store_guard_posted_journal_insert();

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['store_shifts','store_shift_closures','store_business_day_seals',
      'store_documents','store_cancellations','store_postings','store_payments',
      'store_sold_units','store_price_changes','store_requests'] LOOP
    EXECUTE format('CREATE TRIGGER no_store_ledger_mutation BEFORE UPDATE OR DELETE ON erp.%I
       FOR EACH ROW EXECUTE FUNCTION erp.reject_financial_mutation()',t);
  END LOOP;
  FOREACH t IN ARRAY ARRAY['store_shifts','store_shift_closures','store_business_day_seals',
      'store_documents','store_cancellations','store_postings','store_payments',
      'store_sold_units','store_items','store_units','store_price_changes','store_requests',
      'journal_headers','journal_lines'] LOOP
    EXECUTE format('CREATE TRIGGER no_store_ledger_truncate BEFORE TRUNCATE ON erp.%I
       FOR EACH STATEMENT EXECUTE FUNCTION erp.reject_financial_mutation()',t);
  END LOOP;
END $$;
COMMIT;
