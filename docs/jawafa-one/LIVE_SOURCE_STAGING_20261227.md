# Jawafa ONE: live source evidence and staging gate (2026-12-27)

The public Pages application remains a static frontend. No live financial data is exposed there.

Verified on the authorized Jawafa server:
- SQL Server and SQL Server Agent services were running.
- The existing authenticated local reader returned HTTP 200, source Jawafa_DB, mode LIVE_READ_ONLY, four result rows for its fixed sales query. Unauthenticated health request returned HTTP 401.
- The older export-status and command-bridge ports did not respond. The local reader is not a production TLS acceptance test.
- The private account/material/catalog/relationships exports and backup exist; their contents and credentials are not copied here.

Staging changes:
- Production demo mode defaults off on each launch; explicit preview remains possible. Test emulator is isolated.
- The adapter consumes the existing protected same-origin /api/jawafa/v1/sql-health and /api/jawafa/v1/performance routes. It refuses static Pages, HTTP, cross-company, non-owner, stale or unverified data, and never transmits a token until the configured origin and owner/company match.
- An authorized private deployment must provide window.JAWAFA_ONE_PRIVATE_SOURCE = {enabled:true, origin: the exact HTTPS origin, companyId: the server-approved Jawafa company ID}. Do not enable this on GitHub Pages. Backend must independently enforce the authenticated owner's UID and the approved company; the client check is not an authorization boundary.
- Aggregate sales, purchases, inventory, payables and postdated cheque figures are separate from demo invoices/stock/cheques. Unavailable data remains blank; no manufactured details or inferred ledger effects.
- Owner authentication, approved read-only view scope, TLS trust, independent security review, financial reconciliation and end-to-end phone use remain mandatory before production. No new production deployment in this PR.

Agent integration: public App Check registration is in place, but production Google login and actual model runs have not passed. Legacy agent roster and APIs are not marked live until delivery receipts or verified execution are observed.
