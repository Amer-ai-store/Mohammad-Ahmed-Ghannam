# Jawafa ONE — private gateway continuation (2026-12-27)

Verified:
- Private gateway still running; all nine workflow runs on cb7d46f succeeded.
- Firebase Authentication accepted the exact private gateway DNS name as an authorized domain; existing web app is registered with reCAPTCHA Enterprise. No App Check restrictions were relaxed. The Google Cloud key-management page was unavailable (HTTP 403); private-host key coverage remains unverified.
- Existing Windows-authenticated local reader confirms database Jawafa_DB, identity user_read, db_datareader=1, db_datawriter=0, sysadmin=0. Read-only metadata showed 1,093 visible tables and 38 declared foreign keys. Effective database INSERT/UPDATE/DELETE/ALTER checks returned 0. No write attempts or DDL were executed.
- A separate strict TLS test using the same authorized reader failed certificate/chain verification. SQL service is running, no certificate configured for SQL, no eligible unexpired server-auth certificate installed in the machine Personal store. Existing gateway remains STATUS_ONLY.
- Installed and executed sql-strict-preflight.ps1 under protected Program Files gateway directory. It returned error CERTIFICATE_OR_TRUST_FAILURE, strict_tls=false, production_accepted=false; no financial rows were transferred. The production preflight intentionally has no trust-bypass fallback.
- The current local reader requires a Windows administrator and its DPAPI credential belongs to that context. This is not the desired independent least-privilege production gateway identity.

Remaining gates:
1. Arrange a maintenance window with the owner. Obtain a certificate meeting SQL Server requirements, with server-auth EKU, correct DNS name, private key and trusted chain; plan service-account key access and revert procedure. Verify client compatibility before reboot/restart. Do not enable mandatory encryption globally without explicit client compatibility review. No SQL service restart or certificate/trust-store change performed.
2. Run the strict preflight with the approved hostname/DPAPI credential after the certificate is installed. Independently verify least-privilege service identity and approved read-only views. The script does not grant permissions, change data, return business amounts or accept production.
3. Reconcile sales business date, returns, inventory costing, journals, purchasing, payable and cheque state transitions against accepted source definitions. Validate each report without inferring missing values.
4. Verify phone owner login and App Check coverage on the private host; test authenticated API response, deny unauthorized requests and validate individual agent execution receipts against their actual authorized channels. Do not treat registered roster names as executing agents.
5. Independent review and end-to-end acceptance before production; this remains a draft change.
