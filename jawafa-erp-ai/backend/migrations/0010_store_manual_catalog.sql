BEGIN;
-- Tenant-scoped RLS remains active. The store API can only add records;
-- existing prices use the immutable price-history path, never SQL UPDATE.
GRANT INSERT ON erp.store_items, erp.store_units, erp.store_item_keys TO erp_store_runtime;

CREATE FUNCTION erp.store_keep_manual_catalog_identity()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,erp AS $$
BEGIN
  -- An upsert from a subsequent TrustSoft import must not erase the recorded source
  -- or overwrite a Jawafa-created identity behind the owner's back.
  IF OLD.source_data->>'source'='jawafa_manual'
     AND NEW.source_data IS DISTINCT FROM OLD.source_data THEN
    RAISE EXCEPTION 'MANUAL_CATALOG_ITEM_CONFLICT' USING ERRCODE='P0001';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER store_preserve_manual_catalog_source
BEFORE UPDATE ON erp.store_items FOR EACH ROW
EXECUTE FUNCTION erp.store_keep_manual_catalog_identity();
COMMIT;
