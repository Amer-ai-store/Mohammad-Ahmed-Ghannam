-- Run after 0009 with the synthetic backfill fixture. Never on live data.
BEGIN;
DO $$
DECLARE
  t CONSTANT uuid := '87111111-1111-4111-8111-111111111111';
  b CONSTANT uuid := '87222222-2222-4222-8222-222222222222';
  s CONSTANT uuid := '87333333-3333-4333-8333-333333333333';
  h CONSTANT uuid := '87333333-3333-4333-8333-333333333334';
  n CONSTANT uuid := '87333333-3333-4333-8333-333333333335';
  d CONSTANT uuid := '87444444-4444-4444-8444-444444444444';
  fresh CONSTANT uuid := '87444444-4444-4444-8444-444444444445';
  j CONSTANT uuid := '87555555-5555-4555-8555-555555555555';
  receipt jsonb;
  current_day date := erp.store_business_day(clock_timestamp());
  actual integer;
BEGIN
  IF erp.store_business_day('2026-12-06T21:59:59Z') <> date '2026-12-06' OR
     erp.store_business_day('2026-12-06T22:00:00Z') <> date '2026-12-07' THEN
    RAISE EXCEPTION 'Amman business cutoff regression';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM erp.store_sold_units WHERE tenant_id=t AND item_code='FRUIT' AND unit_code='01') THEN
    RAISE EXCEPTION 'sale backfill missing';
  END IF;
  BEGIN
    DELETE FROM erp.store_units WHERE tenant_id=t AND item_code='FRUIT' AND unit_code='01';
    RAISE EXCEPTION 'previously sold unit was removed';
  EXCEPTION WHEN foreign_key_violation THEN NULL;
  END;
  UPDATE erp.store_items SET description='new label',active=false WHERE tenant_id=t AND item_code='FRUIT';
  UPDATE erp.store_units SET source_price_fils=2500,tax_bps=150 WHERE tenant_id=t AND item_code='FRUIT';
  SELECT data INTO receipt FROM erp.store_documents WHERE tenant_id=t AND branch_id=b AND document_id=d;
  IF receipt#>>'{lines,0,description}' <> 'old label' OR receipt#>>'{lines,0,unitPriceFils}' <> '1500'
       OR receipt#>>'{lines,0,quantity}' <> '1000' OR receipt#>>'{lines,0,taxBps}' <> '0' THEN
    RAISE EXCEPTION 'prior receipt changed with catalog';
  END IF;
  BEGIN
    UPDATE erp.store_documents SET created_by='other subject',data='{}' WHERE tenant_id=t AND document_id=d;
    RAISE EXCEPTION 'issued document was changed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'IMMUTABLE_ERP_AUDIT:%' THEN RAISE; END IF;
  END;
  BEGIN
    DELETE FROM erp.store_shift_closures WHERE tenant_id=t AND shift_id=s;
    RAISE EXCEPTION 'closure was removed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'IMMUTABLE_ERP_AUDIT:%' THEN RAISE; END IF;
  END;
  BEGIN
    INSERT INTO erp.store_documents(tenant_id,branch_id,document_id,kind,shift_id,created_by,data)
      VALUES (t,b,fresh,'sale',s,'synthetic',receipt);
    RAISE EXCEPTION 'sale accepted after shift close';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'SHIFT_CLOSED' THEN RAISE; END IF;
  END;
  BEGIN
    INSERT INTO erp.store_documents(tenant_id,branch_id,document_id,kind,shift_id,created_by,data)
      VALUES (t,b,fresh,'sale',h,'synthetic',receipt);
    RAISE EXCEPTION 'sale accepted into stale open shift';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'SHIFT_PREVIOUS_BUSINESS_DAY' THEN RAISE; END IF;
  END;
  BEGIN
    INSERT INTO erp.store_payments VALUES (t,b,d,1,s,'cash',1500,NULL,NULL,'2020-01-01');
    RAISE EXCEPTION 'late payment accepted after shift close';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'SHIFT_CLOSED' THEN RAISE; END IF;
  END;
  BEGIN
    INSERT INTO erp.store_business_day_seals(tenant_id,branch_id,business_date,sealed_by) VALUES (t,b,current_day,'synthetic');
    RAISE EXCEPTION 'same day sealed before cutoff';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'BUSINESS_DAY_NOT_ENDED' THEN RAISE; END IF;
  END;
  BEGIN
    INSERT INTO erp.store_business_day_seals(tenant_id,branch_id,business_date,sealed_by) VALUES (t,b,'2020-01-02','synthetic');
    RAISE EXCEPTION 'business date with an open shift was sealed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'BUSINESS_DAY_HAS_OPEN_SHIFTS' THEN RAISE; END IF;
  END;
  INSERT INTO erp.store_business_day_seals(tenant_id,branch_id,business_date,sealed_by) VALUES (t,b,'2020-01-01','synthetic')
    RETURNING shift_count INTO actual;
  IF actual <> 1 THEN RAISE EXCEPTION 'day seal shift count mismatch'; END IF;
  BEGIN
    DELETE FROM erp.store_business_day_seals WHERE tenant_id=t AND branch_id=b;
    RAISE EXCEPTION 'day seal could be removed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'IMMUTABLE_ERP_AUDIT:%' THEN RAISE; END IF;
  END;
  INSERT INTO erp.store_shifts(tenant_id,branch_id,shift_id,register_id,opened_by,opening_fils)
    VALUES(t,b,n,'POS-NEW','new-cashier',0);
  INSERT INTO erp.store_documents(tenant_id,branch_id,document_id,kind,shift_id,created_by,data)
    VALUES(t,b,fresh,'refund',n,'new-cashier',receipt);
  BEGIN
    INSERT INTO erp.store_postings(tenant_id,branch_id,document_id,actor,business_date,reversal_of,data)
      VALUES(t,b,fresh,'new-cashier','2020-01-01',d,receipt);
    RAISE EXCEPTION 'retroactive refund was accepted';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'BUSINESS_DAY_SEALED' THEN RAISE; END IF;
  END;
  INSERT INTO erp.journal_headers(tenant_id,journal_id,journal_ref,journal_date,created_by,store_branch_id)
    VALUES(t,j,'TEST-SEALED-LEDGER',current_day,'new-cashier',b);
  -- Balanced pair before posting, normal current-day compensating event.
  INSERT INTO erp.journal_lines(tenant_id,journal_id,journal_line_id,line_no,account_code,debit_fils,credit_fils)
    VALUES(t,j,gen_random_uuid(),1,'4000',1500,0),(t,j,gen_random_uuid(),2,'1000',0,1500);
  INSERT INTO erp.store_postings(tenant_id,branch_id,document_id,journal_id,actor,business_date,reversal_of,data)
    VALUES(t,b,fresh,j,'new-cashier',current_day,d,receipt);
  BEGIN
    INSERT INTO erp.journal_lines(tenant_id,journal_id,journal_line_id,line_no,account_code,debit_fils,credit_fils)
      VALUES(t,j,gen_random_uuid(),3,'4000',1,0);
    RAISE EXCEPTION 'line added to a posted journal';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'STORE_JOURNAL_ALREADY_POSTED' THEN RAISE; END IF;
  END;
END $$;
ROLLBACK;
