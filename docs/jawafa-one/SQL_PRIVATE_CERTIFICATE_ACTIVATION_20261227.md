# SQL private certificate activation — 2026-12-27

**Status: certificate bound; private strict SQL read proven; production financial acceptance pending.**

The owner explicitly moved the previously approved 02:00 maintenance to now, allowing a short service restart only. At 20:56–20:59 Asia/Amman the following was completed on the authorized host:

- Created an online COPY_ONLY full backup of Jawafa_DB, with CHECKSUM. Backup size 15.32 GiB; RESTORE VERIFYONLY WITH CHECKSUM succeeded. This is a backup verification, not a restored-database test.
- First restart attempt was aborted before any configuration change when a live request was found. Three consecutive quiet checks were then obtained (no open user transactions, active user requests or running SQL Agent jobs).
- Bound the already prepared internal RSA certificate. SQL and SQL Agent returned to Running; measured service-restart sequence 13.3 seconds. All 16 databases reported ONLINE. SQL error log contained a certificate-loaded success and no certificate problem messages. ForceEncryption remained unchanged; no machine-wide root trust was installed. No firewall or database data/schema changes.
- Scoped TLS preflight returned exit 0: strict_tls=true, least_privilege=true, sales_query_verified=true, 1,093 visible tables and 38 foreign keys. Read-only user_read, not sa, is the gateway query identity. No financial records returned. The admin credential was used only for pre-maintenance inspection and backup/verification; not included in source or logs.
- Updated the private gateway health adapter to use the scoped TLS preflight instead of the legacy local reader's unverified certificate status. Actual proof via the new adapter returned VERIFIED_TRUSTED_CERT, certificate_trusted=true, and production_accepted=false. 12 router/gateway tests passed on the actual host. Private gateway health returned OK; anonymous SQL-health request returned 401; listener remained loopback only. No public deployment and no financial performance route enabled.
- Initial post-restart observation confirmed a remote client reconnected and no login failures were logged; full individual POS/client acceptance was not demonstrated. Existing legacy 3467 reader may still report its own unverified-chain mode; the updated private gateway no longer uses that path for health proof.

Remaining gates: actual Google/Firebase owner sign-in and App Check, a dedicated gateway service identity and secure credential provisioning, authenticated end-to-end live report/agent correctness and reconciliation, full POS/client verification, fresh CI and independent release review. Do not mark the application production accepted or merge until applicable gates pass.
