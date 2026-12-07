-- Isolated upgrade fixture. Apply after 0008, before 0009; never on live data.
INSERT INTO erp.tenants(tenant_id,display_name) VALUES ('87111111-1111-4111-8111-111111111111','synthetic ledger upgrade');
INSERT INTO erp.store_branches VALUES ('87111111-1111-4111-8111-111111111111','87222222-2222-4222-8222-222222222222','synthetic branch');
INSERT INTO erp.store_registers VALUES
('87111111-1111-4111-8111-111111111111','87222222-2222-4222-8222-222222222222','POS-HIST',NULL),
('87111111-1111-4111-8111-111111111111','87222222-2222-4222-8222-222222222222','POS-OPEN',NULL),
('87111111-1111-4111-8111-111111111111','87222222-2222-4222-8222-222222222222','POS-NEW',NULL);
INSERT INTO erp.store_items VALUES ('87111111-1111-4111-8111-111111111111','FRUIT','synthetic','old label',true,'{}');
INSERT INTO erp.store_units VALUES ('87111111-1111-4111-8111-111111111111','FRUIT','01',1000,1500,0,true,true);
INSERT INTO erp.store_shifts
(tenant_id,branch_id,shift_id,register_id,opened_by,opened_at,opening_fils) VALUES
('87111111-1111-4111-8111-111111111111','87222222-2222-4222-8222-222222222222','87333333-3333-4333-8333-333333333333','POS-HIST','old-cashier','2020-01-01 22:30+02',0),
('87111111-1111-4111-8111-111111111111','87222222-2222-4222-8222-222222222222','87333333-3333-4333-8333-333333333334','POS-OPEN','old-cashier','2020-01-02 07:00+02',0);
INSERT INTO erp.store_documents (tenant_id,branch_id,document_id,kind,shift_id,created_by,created_at,data) VALUES
('87111111-1111-4111-8111-111111111111','87222222-2222-4222-8222-222222222222','87444444-4444-4444-8444-444444444444','sale',
'87333333-3333-4333-8333-333333333333','old-cashier','2020-01-02 00:30+02',
'{"lines":[{"itemCode":"FRUIT","unitCode":"01","description":"old label","quantity":"1000","unitPriceFils":"1500","taxBps":0}],"totalFils":"1500","taxFils":"0"}');
INSERT INTO erp.store_postings (tenant_id,branch_id,document_id,actor,business_date,posted_at,data)
SELECT tenant_id,branch_id,document_id,created_by,'2020-01-01',created_at,data FROM erp.store_documents
WHERE tenant_id='87111111-1111-4111-8111-111111111111';
INSERT INTO erp.store_shift_closures (tenant_id,branch_id,shift_id,closed_by,closed_at,reconciliation) VALUES
('87111111-1111-4111-8111-111111111111','87222222-2222-4222-8222-222222222222','87333333-3333-4333-8333-333333333333',
'old-supervisor','2020-01-02 01:00+02','{}');
