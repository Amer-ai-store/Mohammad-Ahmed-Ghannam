-- Apply to the independent ERP PostgreSQL database only.
BEGIN;

DO $$
BEGIN
  IF EXISTS (SELECT FROM pg_roles
      WHERE rolname IN ('erp_store_runtime','erp_catalog_importer')
        AND (rolsuper OR rolbypassrls OR rolcreatedb OR rolcreaterole OR rolreplication OR rolcanlogin)) THEN
    RAISE EXCEPTION 'Existing ERP group roles have unsafe privileges';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='erp_store_runtime') THEN
    CREATE ROLE erp_store_runtime NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='erp_catalog_importer') THEN
    CREATE ROLE erp_catalog_importer NOLOGIN;
  END IF;
END $$;
GRANT USAGE ON SCHEMA erp TO erp_store_runtime, erp_catalog_importer;
GRANT SELECT ON erp.api_memberships, erp.suppliers TO erp_store_runtime;

CREATE TABLE erp.store_branches (
  tenant_id uuid NOT NULL REFERENCES erp.tenants(tenant_id),
  branch_id uuid NOT NULL,
  name text NOT NULL,
  PRIMARY KEY (tenant_id, branch_id)
);

CREATE TABLE erp.store_branch_members (
  tenant_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  oidc_subject text NOT NULL,
  PRIMARY KEY (tenant_id, branch_id, oidc_subject),
  FOREIGN KEY (tenant_id, branch_id) REFERENCES erp.store_branches,
  FOREIGN KEY (tenant_id, oidc_subject) REFERENCES erp.api_memberships
);

CREATE TABLE erp.store_registers (
  tenant_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  register_id text NOT NULL,
  scale_profile text,
  PRIMARY KEY (tenant_id, branch_id, register_id),
  FOREIGN KEY (tenant_id, branch_id) REFERENCES erp.store_branches
);

CREATE TABLE erp.store_catalog_imports (
  tenant_id uuid NOT NULL REFERENCES erp.tenants(tenant_id),
  digest text NOT NULL,
  family_code text NOT NULL,
  source_at timestamptz NOT NULL,
  counts jsonb NOT NULL,
  imported_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (tenant_id, digest)
);
CREATE INDEX store_catalog_import_source ON erp.store_catalog_imports (tenant_id, family_code, source_at DESC);

CREATE TABLE erp.store_items (
  tenant_id uuid NOT NULL REFERENCES erp.tenants(tenant_id),
  item_code text NOT NULL,
  family_code text NOT NULL,
  description text NOT NULL,
  active boolean NOT NULL,
  source_data jsonb NOT NULL,
  PRIMARY KEY (tenant_id, item_code)
);

CREATE TABLE erp.store_units (
  tenant_id uuid NOT NULL,
  item_code text NOT NULL,
  unit_code text NOT NULL,
  base_milliunits_per_unit bigint NOT NULL CHECK (base_milliunits_per_unit > 0),
  source_price_fils bigint CHECK (source_price_fils >= 0),
  tax_bps integer CHECK (tax_bps BETWEEN 0 AND 10000),
  tax_included boolean,
  active boolean NOT NULL DEFAULT true,
  PRIMARY KEY (tenant_id, item_code, unit_code),
  FOREIGN KEY (tenant_id, item_code) REFERENCES erp.store_items
);

CREATE TABLE erp.store_item_keys (
  tenant_id uuid NOT NULL,
  kind text NOT NULL CHECK (kind IN ('barcode','plu','hotkey')),
  profile text NOT NULL,
  code text NOT NULL,
  item_code text NOT NULL,
  unit_code text NOT NULL,
  PRIMARY KEY (tenant_id, kind, profile, code),
  FOREIGN KEY (tenant_id, item_code, unit_code) REFERENCES erp.store_units,
  CHECK ((kind = 'barcode') = (profile = ''))
);

CREATE TABLE erp.store_price_changes (
  revision bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tenant_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  item_code text NOT NULL,
  unit_code text NOT NULL,
  previous_price_fils bigint CHECK (previous_price_fils >= 0),
  price_fils bigint NOT NULL CHECK (price_fils >= 0),
  changed_by text NOT NULL,
  changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  FOREIGN KEY (tenant_id, branch_id) REFERENCES erp.store_branches,
  FOREIGN KEY (tenant_id, item_code, unit_code) REFERENCES erp.store_units
);
CREATE INDEX store_price_latest ON erp.store_price_changes (tenant_id, branch_id, item_code, unit_code, revision DESC);

CREATE TABLE erp.store_shifts (
  tenant_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  shift_id uuid NOT NULL,
  register_id text NOT NULL,
  opened_by text NOT NULL,
  opened_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  opening_fils bigint NOT NULL CHECK (opening_fils >= 0),
  PRIMARY KEY (tenant_id, branch_id, shift_id),
  FOREIGN KEY (tenant_id, branch_id, register_id) REFERENCES erp.store_registers
);
CREATE INDEX store_shifts_register ON erp.store_shifts (tenant_id, branch_id, register_id, opened_at DESC);

CREATE TABLE erp.store_shift_closures (
  tenant_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  shift_id uuid NOT NULL,
  closed_by text NOT NULL,
  closed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  reconciliation jsonb NOT NULL,
  PRIMARY KEY (tenant_id, branch_id, shift_id),
  FOREIGN KEY (tenant_id, branch_id, shift_id) REFERENCES erp.store_shifts
);

CREATE TABLE erp.store_stock (
  tenant_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  item_code text NOT NULL,
  quantity_milliunits bigint NOT NULL CHECK (quantity_milliunits >= 0),
  carrying_fils bigint NOT NULL CHECK (carrying_fils >= 0),
  cost_complete boolean NOT NULL,
  PRIMARY KEY (tenant_id, branch_id, item_code),
  FOREIGN KEY (tenant_id, branch_id) REFERENCES erp.store_branches,
  FOREIGN KEY (tenant_id, item_code) REFERENCES erp.store_items,
  CHECK (quantity_milliunits <> 0 OR (carrying_fils = 0 AND cost_complete))
);

CREATE TABLE erp.store_cameras (
  tenant_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  register_id text NOT NULL,
  stream_key text NOT NULL CHECK (stream_key ~ '^[a-zA-Z0-9_-]{1,64}$'),
  playback boolean NOT NULL,
  changed_by text NOT NULL,
  PRIMARY KEY (tenant_id, branch_id, register_id),
  FOREIGN KEY (tenant_id, branch_id, register_id) REFERENCES erp.store_registers
);

CREATE TABLE erp.store_documents (
  tenant_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  document_id uuid NOT NULL,
  kind text NOT NULL CHECK (kind IN ('sale','refund','purchase','expense','journal','opening','reversal')),
  shift_id uuid,
  created_by text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  data jsonb NOT NULL,
  PRIMARY KEY (tenant_id, branch_id, document_id),
  FOREIGN KEY (tenant_id, branch_id) REFERENCES erp.store_branches,
  FOREIGN KEY (tenant_id, branch_id, shift_id) REFERENCES erp.store_shifts,
  CHECK ((kind IN ('sale','refund')) = (shift_id IS NOT NULL))
);
CREATE INDEX store_documents_shift ON erp.store_documents (tenant_id, branch_id, shift_id);

CREATE TABLE erp.store_cancellations (
  tenant_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  document_id uuid NOT NULL,
  actor text NOT NULL,
  reason text NOT NULL,
  PRIMARY KEY (tenant_id, branch_id, document_id),
  FOREIGN KEY (tenant_id, branch_id, document_id) REFERENCES erp.store_documents
);

CREATE TABLE erp.store_postings (
  tenant_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  document_id uuid NOT NULL,
  journal_id uuid,
  actor text NOT NULL,
  business_date date NOT NULL,
  posted_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  reversal_of uuid,
  data jsonb NOT NULL,
  PRIMARY KEY (tenant_id, branch_id, document_id),
  UNIQUE (tenant_id, branch_id, reversal_of),
  FOREIGN KEY (tenant_id, branch_id, document_id) REFERENCES erp.store_documents,
  FOREIGN KEY (tenant_id, branch_id, reversal_of) REFERENCES erp.store_postings,
  FOREIGN KEY (tenant_id, journal_id) REFERENCES erp.journal_headers (tenant_id, journal_id)
);
CREATE INDEX store_postings_period ON erp.store_postings (tenant_id, branch_id, business_date);

CREATE TABLE erp.store_payments (
  tenant_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  document_id uuid NOT NULL,
  line_no integer NOT NULL,
  shift_id uuid NOT NULL,
  method text NOT NULL CHECK (method IN ('cash','card','transfer')),
  amount_fils bigint NOT NULL CHECK (amount_fils <> 0),
  reference text,
  channel text,
  business_date date NOT NULL,
  PRIMARY KEY (tenant_id, branch_id, document_id, line_no),
  FOREIGN KEY (tenant_id, branch_id, document_id) REFERENCES erp.store_postings,
  FOREIGN KEY (tenant_id, branch_id, shift_id) REFERENCES erp.store_shifts,
  CHECK ((method = 'cash' AND reference IS NULL AND channel IS NULL)
      OR (method <> 'cash' AND reference IS NOT NULL AND channel IS NOT NULL))
);
CREATE UNIQUE INDEX store_payment_ext_reference ON erp.store_payments
  (tenant_id, method, channel, business_date, reference) WHERE reference IS NOT NULL;
CREATE INDEX store_payments_shift ON erp.store_payments (tenant_id, branch_id, shift_id);

CREATE TABLE erp.store_requests (
  tenant_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  actor text NOT NULL,
  request_key text NOT NULL,
  request_digest text NOT NULL,
  response jsonb NOT NULL,
  PRIMARY KEY (tenant_id, branch_id, actor, request_key),
  FOREIGN KEY (tenant_id, branch_id) REFERENCES erp.store_branches
);

-- Shared tenant catalog. Branch-specific records also require a branch context.
DO $$
DECLARE table_name text;
BEGIN
  FOREACH table_name IN ARRAY ARRAY[
    'store_branches','store_branch_members','store_catalog_imports','store_items','store_units','store_item_keys',
    'store_registers','store_price_changes','store_shifts','store_shift_closures','store_stock','store_cameras',
    'store_documents','store_cancellations','store_postings','store_payments','store_requests'
  ] LOOP
    EXECUTE format('ALTER TABLE erp.%I ENABLE ROW LEVEL SECURITY', table_name);
    EXECUTE format('ALTER TABLE erp.%I FORCE ROW LEVEL SECURITY', table_name);
    IF table_name IN ('store_branches','store_branch_members','store_catalog_imports','store_items','store_units','store_item_keys') THEN
      EXECUTE format('CREATE POLICY store_tenant ON erp.%I USING
        (tenant_id = nullif(current_setting(''erp.tenant_id'', true), '''')::uuid)', table_name);
    ELSE
      EXECUTE format('CREATE POLICY store_branch ON erp.%I USING
        (tenant_id = nullif(current_setting(''erp.tenant_id'', true), '''')::uuid AND
         branch_id = nullif(current_setting(''erp.branch_id'', true), '''')::uuid)', table_name);
    END IF;
  END LOOP;
END $$;

GRANT SELECT ON erp.store_branches, erp.store_branch_members, erp.store_registers,
  erp.store_items, erp.store_units, erp.store_item_keys, erp.store_catalog_imports TO erp_store_runtime;
GRANT SELECT, INSERT ON erp.store_price_changes, erp.store_shifts, erp.store_shift_closures,
  erp.store_documents, erp.store_cancellations, erp.store_postings, erp.store_payments, erp.store_requests TO erp_store_runtime;
GRANT SELECT, INSERT, UPDATE ON erp.store_stock, erp.store_cameras TO erp_store_runtime;
GRANT USAGE ON SEQUENCE erp.store_price_changes_revision_seq TO erp_store_runtime;

GRANT SELECT, INSERT ON erp.journal_headers, erp.journal_lines,
  erp.purchase_invoices, erp.purchase_invoice_lines TO erp_store_runtime;

-- Store postings are available through the branch-authorized store endpoints.
-- Keep the existing tenant-wide reader restricted to legacy financial records.
ALTER TABLE erp.journal_headers ADD COLUMN store_branch_id uuid,
  ADD FOREIGN KEY (tenant_id, store_branch_id) REFERENCES erp.store_branches;
ALTER TABLE erp.purchase_invoices ADD COLUMN store_branch_id uuid,
  ADD FOREIGN KEY (tenant_id, store_branch_id) REFERENCES erp.store_branches;
CREATE POLICY legacy_journal_read ON erp.journal_headers AS RESTRICTIVE FOR SELECT TO erp_api_reader
  USING (store_branch_id IS NULL);
CREATE POLICY legacy_purchase_read ON erp.purchase_invoices AS RESTRICTIVE FOR SELECT TO erp_api_reader
  USING (store_branch_id IS NULL);
CREATE POLICY legacy_journal_line_read ON erp.journal_lines AS RESTRICTIVE FOR SELECT TO erp_api_reader
  USING (EXISTS (SELECT 1 FROM erp.journal_headers h
    WHERE h.tenant_id = journal_lines.tenant_id AND h.journal_id = journal_lines.journal_id));
CREATE POLICY legacy_purchase_line_read ON erp.purchase_invoice_lines AS RESTRICTIVE FOR SELECT TO erp_api_reader
  USING (EXISTS (SELECT 1 FROM erp.purchase_invoices i
    WHERE i.tenant_id = purchase_invoice_lines.tenant_id AND i.purchase_invoice_id = purchase_invoice_lines.purchase_invoice_id));

CREATE POLICY store_journal_post ON erp.journal_headers FOR INSERT TO erp_store_runtime
  WITH CHECK (tenant_id = nullif(current_setting('erp.tenant_id', true),'')::uuid
    AND store_branch_id = nullif(current_setting('erp.branch_id', true),'')::uuid);
CREATE POLICY store_journal_line_post ON erp.journal_lines FOR INSERT TO erp_store_runtime
  WITH CHECK (tenant_id = nullif(current_setting('erp.tenant_id', true),'')::uuid);
CREATE POLICY store_purchase_post ON erp.purchase_invoices FOR INSERT TO erp_store_runtime
  WITH CHECK (tenant_id = nullif(current_setting('erp.tenant_id', true),'')::uuid
    AND store_branch_id = nullif(current_setting('erp.branch_id', true),'')::uuid);
CREATE POLICY store_purchase_line_post ON erp.purchase_invoice_lines FOR INSERT TO erp_store_runtime
  WITH CHECK (tenant_id = nullif(current_setting('erp.tenant_id', true),'')::uuid);
GRANT SELECT, INSERT ON erp.store_catalog_imports TO erp_catalog_importer;
GRANT SELECT, INSERT, UPDATE ON erp.store_items, erp.store_units TO erp_catalog_importer;
GRANT SELECT, INSERT, DELETE ON erp.store_item_keys TO erp_catalog_importer;
COMMIT;
