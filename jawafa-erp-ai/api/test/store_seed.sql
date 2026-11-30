-- Synthetic operators only, used after ci_seed.sql on the disposable database.
CREATE ROLE erp_ci_store_login LOGIN PASSWORD 'ci-only-store-synthetic';
GRANT erp_store_runtime TO erp_ci_store_login;
CREATE ROLE erp_ci_catalog_login LOGIN PASSWORD 'ci-only-catalog-synthetic';
GRANT erp_catalog_importer TO erp_ci_catalog_login;

INSERT INTO erp.tenants (tenant_id,display_name) VALUES ('33333333-3333-4333-8333-333333333331','Synthetic POS');
INSERT INTO erp.api_memberships (tenant_id,oidc_subject,erp_role) VALUES
 ('33333333-3333-4333-8333-333333333331','store-clerk','clerk'),
 ('33333333-3333-4333-8333-333333333331','store-finance','accountant'),
 ('33333333-3333-4333-8333-333333333331','store-supervisor','supervisor'),
 ('33333333-3333-4333-8333-333333333331','other-finance','accountant');
INSERT INTO erp.store_branches VALUES
 ('33333333-3333-4333-8333-333333333331','33333333-3333-4333-8333-333333333332','فرع الاختبار'),
 ('33333333-3333-4333-8333-333333333331','33333333-3333-4333-8333-333333333333','فرع آخر');
INSERT INTO erp.store_branch_members VALUES
 ('33333333-3333-4333-8333-333333333331','33333333-3333-4333-8333-333333333332','store-clerk'),
 ('33333333-3333-4333-8333-333333333331','33333333-3333-4333-8333-333333333332','store-finance'),
 ('33333333-3333-4333-8333-333333333331','33333333-3333-4333-8333-333333333332','store-supervisor'),
 ('33333333-3333-4333-8333-333333333331','33333333-3333-4333-8333-333333333333','other-finance');
INSERT INTO erp.store_registers VALUES
 ('33333333-3333-4333-8333-333333333331','33333333-3333-4333-8333-333333333332','POS-01','SCALE-01'),
 ('33333333-3333-4333-8333-333333333331','33333333-3333-4333-8333-333333333332','POS-STALE','SCALE-01');
INSERT INTO erp.store_cameras (tenant_id,branch_id,register_id,stream_key,playback,changed_by) VALUES
 ('33333333-3333-4333-8333-333333333331','33333333-3333-4333-8333-333333333332','POS-STALE','other-register',true,'test-fixture');
INSERT INTO erp.store_items VALUES
 ('33333333-3333-4333-8333-333333333331','001','VEG','بندورة',true,'{}');
INSERT INTO erp.store_units (tenant_id,item_code,unit_code,base_milliunits_per_unit,source_price_fils,tax_bps,tax_included) VALUES
 ('33333333-3333-4333-8333-333333333331','001','01',1000,600,0,true);
INSERT INTO erp.store_item_keys VALUES
 ('33333333-3333-4333-8333-333333333331','hotkey','SCALE-01','007','001','01');
INSERT INTO erp.suppliers (supplier_id,tenant_id,supplier_code,legal_name) VALUES
 ('33333333-3333-4333-8333-333333333334','33333333-3333-4333-8333-333333333331','STORE-TST','مورّد اختبار');
INSERT INTO erp.tenants (tenant_id,display_name)
VALUES ('44444444-4444-4444-8444-444444444441','Synthetic catalog');
INSERT INTO erp.store_items VALUES
 ('33333333-3333-4333-8333-333333333331','002','VEG','بصل',true,'{}');
INSERT INTO erp.store_units (tenant_id,item_code,unit_code,base_milliunits_per_unit,source_price_fils,tax_bps,tax_included) VALUES
 ('33333333-3333-4333-8333-333333333331','002','01',1000,500,0,true);
