# GunnAire Ops Mac Studio Backend

This is a small backend for sharing app users, roles, uploaded field receipts, and field payment records across iPads.

### Hood report review in candidate 2026.12.16.1

Configure one private reviewer mailbox using the server environment variable
`GUNNAIRE_HOOD_REVIEW_EMAIL`. Use the plain email address without a display name.
Keep the setting out of the repository. Leaving it unset disables review delivery.
The submitting admin must have a connected business Gmail account and must
have uploaded the report through the same workspace account.

In the completed job report, check the reviewer and the original PDF, then
confirm submission. The app reads the reviewer from `GET /api/google/mail/hood-review`.
The POST on the same path verifies the mailbox grant, recipient, job, original
upload operation and file digest before sending the stored unsigned PDF.
If delivery is uncertain, check Sent and reopen the same saved report to
reconcile the original operation. Creating a replacement report starts a new
operation and could send a second copy.

This step only sends the internal report. Billing opens separately for review.
Verify the workflow with a test mailbox and synthetic job before rollout.

Candidate **2026.09.08.39** adds shared, read-only field-payment review: actual
invoice numbers, exact linked-payment observations, current staff/assignment and
original mapping checks, a pinned connection, and explicit collection holds.
It sends no payment and makes no accounting or CloudKit schema change. See
[shared field-payment review](../FIELD_PAYMENT_SHARED_REVIEW.md) for the contract,
native handoff, qualification, rollback boundaries and remaining payment work.
It is not deployed.

Candidate **2026.09.08.37** adds shared milestone-invoice identity, an additive
index of encrypted original proposals, concurrent dispatch exclusion, immutable
issued allocations and read-only original-invoice lookup. The native app derives
stable new invoice IDs and offers an in-place recovery handoff without deleting
offline drafts. See [shared milestone billing](../SHARED_MILESTONE_BILLING.md)
for qualification, older-client limitations and safe rollout/rollback boundaries.
This candidate is not deployed and does not establish physical CloudKit acceptance.

Candidate **2026.09.08.34** adds the native change-history consumption contract:
original-grant and capture-revision pins, exact history counts and canonical
record bytes/digests with bounded wire pages. The existing Management refresh
uses this contract and keeps webhook alerts pending until actual reconciliation.
Read [native history consumption](../NATIVE_QBO_CHANGE_HISTORY.md) before rollout.
This source checkpoint is not deployed and does not complete per-event
application receipts, financial lifecycle handling or shared-device sync.

Candidate **2026.09.07.33** adds company-scoped, read-only QuickBooks initial
collection/CDC capture with encrypted version history, deletion/merge metadata,
late-event recovery and fixed-upper-bound history pages. Final local acceptance
passes 488 Backend tests and 37 Tools tests. This is not a completed native
reconciliation cutover: the old all-ID acknowledgement path still needs actual
application receipts. See [the change-capture contract](../QBO_SERVER_CHANGE_CAPTURE.md)
for supported collections, recovery limits, evidence and remaining rollout work.
No deployment, accounting mutation or native/CloudKit schema change is implied.

Candidate **2026.09.07.30** implements user/company-bound server Google OAuth,
encrypted offline credentials, single-use code exchanges, coordinated refresh,
partial-scope handling and metadata-only connection APIs. This is the server
foundation, not native Google credential cutover or a shared Mail outbox.
Existing native sign-in is unchanged. Read [the connection contract](../GOOGLE_SERVER_CONNECTION.md)
for separate web-client/key configuration, rollback/backup, verification and
remaining rollout requirements. No deployment or live authorization is implied.

Candidate **2026.09.07.28** adds administrator-reviewed adoption of existing
Customer/Item/Invoice/Estimate links. The native QuickBooks setup page reads
exact provider records, retains the original review, and requires explicit
confirmation for atomic shared mappings. It never writes QBO entities or changes
sold prices. Reconnection permits scoped historical recovery/cancellation but
never confirmation of stale evidence. Backend acceptance passes 349 tests;
Tools passes 37. See [existing-link adoption](../QBO_EXISTING_LINK_ADOPTION.md)
for API contracts, native evidence, backup/rollback and remaining billing
cutover requirements. This candidate is not deployed.

Prior candidate **2026.09.07.27** adds an opaque connection epoch to job-assignment
reads and writes, rejecting offline edits after a new authorization grant.
Native Add/Edit Job and dispatch-board assignment now use an encrypted durable
queue with in-job conflict and recovery navigation. Current full Backend
acceptance passes 319 tests; Tools passes 37. Deployment, invoice/estimate
button cutover and signed-device acceptance remain separate requirements:
[native job authority](../NATIVE_JOB_BILLING_AUTHORITY.md).

Prior candidate **2026.09.07.26** exposes shared billing publication/recovery/approval
HTTP routes and revisioned dispatcher-owned job authority. Assigned technicians
can publish ordinary catalog-priced lines through the server; price exceptions
retain exact office review. The typed native client is implemented, but
**existing invoice/estimate buttons and schedule edits are not migrated yet**.
The complete local Backend suite passes 316 tests; Tools passes 37. Read
[the billing HTTP contract](../QBO_BILLING_HTTP_CONTRACT.md) for permissions,
native migration, tax/legacy prerequisites, evidence and backup requirements.
The [initial engine stage](../QBO_SERVER_BILLING_ENGINE.md) retains earlier
design evidence. No deployment or full-suite readiness is implied.

Candidate **2026.09.07.24** adds the administrator-only, encrypted shared customer
publication journal and scoped customer mappings. The native customer publisher
requires these routes; it never falls back to direct QBO creation. Review
[the customer publication contract](../QBO_SERVER_CUSTOMER_PUBLICATION.md) and
the backup/rollback requirements before deployment. No deployment is implied.

## Start It On The Mac Studio

```sh
cd "/Users/gunnaire/Library/Mobile Documents/com~apple~CloudDocs/GunnAire-Ops/Backend"
export GUNNAIRE_BACKEND_API_TOKEN="replace-with-a-long-random-token"
export GUNNAIRE_BACKEND_PORT=8787
# QBO confidential credentials belong here, never in the iOS app or xcconfig.
export GUNNAIRE_QBO_CLIENT_ID="your-intuit-client-id"
export GUNNAIRE_QBO_CLIENT_SECRET="your-intuit-client-secret"
export GUNNAIRE_QBO_REDIRECT_URI="https://gunnaire.com/wp-json/ga/v1/qbo/oauth/callback"
export GUNNAIRE_QBO_ENVIRONMENT="production" # or sandbox; must match the app build
# Copy this value from Intuit's Webhooks settings; never invent or expose it.
export GUNNAIRE_QBO_WEBHOOK_VERIFIER_TOKEN="your-intuit-webhook-verifier-token"
# Generate once with: python3 -c 'from cryptography.fernet import Fernet; print(Fernet.generate_key().decode())'
# Save this only in the host secret manager; do not rotate it while a QBO connection is active.
export GUNNAIRE_QBO_TOKEN_ENCRYPTION_KEY="your-fernet-encryption-key"
# Optional browser clients only; native iPad/Mac requests do not need CORS.
export GUNNAIRE_ALLOWED_CORS_ORIGINS="https://ops.gunnaire.com"
# Default is 12 MiB; set within the supported 1–25 MiB range if needed.
export GUNNAIRE_MAX_DOCUMENT_BYTES=$((12 * 1024 * 1024))
python3 gunnaire_backend.py
```

Use the Mac Studio LAN name or IP address in the iOS app config:

```xcconfig
GUNNAIRE_BACKEND_BASE_URL = http://macstudio.local:8787
GUNNAIRE_BACKEND_API_TOKEN = replace-with-a-long-random-token
```

The token in the backend environment and the app config must match.

## Production identity mode

`api-token` mode is retained only for a physically controlled LAN/development server. It grants the holder of the shared token administrator-equivalent backend access and must not be exposed outside that environment.

For a deployed multi-user server, terminate TLS before the backend and use verified business identity plus revocable GunnAire application sessions:

```sh
python3 -m pip install -r requirements.txt
export GUNNAIRE_BACKEND_AUTH_MODE="google-id-token"
export GUNNAIRE_GOOGLE_CLIENT_ID="your-iOS-google-client-id.apps.googleusercontent.com"
export GUNNAIRE_GOOGLE_ALLOWED_DOMAIN="gunnaire.com"
export GUNNAIRE_APPLE_CLIENT_ID="com.gunnaire.businesssuite"
# Optional: application sessions are capped at 30 days and remain revocable server-side.
export GUNNAIRE_APP_SESSION_DAYS=30
python3 gunnaire_backend.py
```

Then set `GUNNAIRE_BACKEND_AUTH_MODE = google-id-token` in the app build configuration, use an HTTPS `GUNNAIRE_BACKEND_BASE_URL`, and omit the shared API token. The historical mode name is retained for deployment compatibility, but fresh Apple and Google sign-ins both exchange their one-time provider identity for the same revocable GunnAire application-session contract. Protected requests use that opaque application session. A legacy Google ID token may still be accepted while an existing client renews, but it is not persisted by the app. Both providers must resolve to an already-approved active backend user; neither provider creates or promotes a user. Apple private-relay addresses therefore require an explicit administrator-created user record and are never mapped automatically to another email.

Apple identity exchange is available at `POST /api/auth/apple`. The token is verified against Apple's current RS256 public keys, issuer, app audience, expiry, issue time, nonce, subject, and verified email. Google identity exchange is available at `POST /api/auth/google`. The token is verified through Google's supported verifier for the exact configured iOS client audience, hosted business domain, verified email, and subject. Provider identity tokens are used only for exchange and are not stored. The backend persists only a SHA-256 hash of each random application-session token, rechecks the user's active state and current role on every protected request, and supports immediate revocation at `POST /api/auth/logout`. The app stores only the opaque application session in Keychain; Apple additionally checks the credential state on relaunch and responds immediately to Apple's native credential-revocation notification.

After source `2026.08.28.13` is deployed, configure the primary App ID's Sign in with Apple server-to-server notification URL as `https://gunnaire-api.onrender.com/api/auth/apple/notifications`. The public endpoint accepts only Apple's exact JSON envelope, verifies the signed JWS against Apple's RS256 keys plus issuer, app audience, issue/event times, event ID, type, and subject, and idempotently processes `email-enabled`, `email-disabled`, `consent-revoked`, and `account-deleted`. Consent and deletion events revoke only Apple application sessions and their push registrations; delayed events older than a fresh Apple reauthorization cannot revoke that newer session. The raw JWS and private-relay address are not retained in the event ledger. Do not enter the URL in Apple Developer before the reviewed backend version is live and the endpoint is reachable over TLS 1.2 or later.

## Durable payment coordination

Candidate `2026.09.06.22` adds a company/realm-scoped payment-attempt journal,
one-time native dispatch permission, server-side provider/accounting verification,
technician assignment limits and recovery after interrupted collection. It requires
current application sessions and persistent SQLite storage. The matching native
candidate will not collect through an older backend that lacks this contract.
See [the coordination checkpoint](../PAYMENT_ATTEMPT_COORDINATION.md) for its API
semantics, test evidence, backup/rollback rules and remaining correctness gates.
No deployment or complete payment-safety claim is implied.

## Payment workflow and grant-persistence follow-up

Candidate `2026.09.06.21` preserves a replacement QBO grant when a stale refresh
or revocation returns. Successful grant changes and their audit events are
atomic; a mismatched snapshot returns HTTP 409 without returning the old access
token. This does not serialize provider OAuth operations or revalidate an
administrator's cached session after a network wait. See
[the payment lifecycle checkpoint](../PAYMENT_WORKFLOW_LIFECYCLE.md) for evidence
and remaining payment/authorization requirements. No deployment is implied.

## Company and CloudKit workspace identity

Candidate `2026.09.06.20` adds a durable, server-owned company identity and
`GET /api/workspace` / `POST /api/workspace/bind`. Both require current Apple or
Google application sessions. Binding requires explicit ownership confirmation
and an administrator authenticated within ten minutes; conflicting bindings
cannot replace the original approval. Approval and its audit are atomic.
The new company/binding tables must remain in database backups and code rollbacks.

This is the server/native API contract stage, **not completed app-level tenant
isolation**. Startup, legacy-store onboarding, Shortcuts and offline authorization
must still be connected to the boundary before release. See
[`CLOUDKIT_WORKSPACE_IDENTITY.md`](../CLOUDKIT_WORKSPACE_IDENTITY.md) for the exact
contract, storage risks and required acceptance. No existing device or data set
is automatically approved by this migration.

## Render deployment

Deploy this directory as a Python **Web Service** with the start command:

```sh
python3 gunnaire_backend.py
```

Render's existing repository-root start command is supported by a thin launcher
that imports this canonical module. Do not copy backend implementation into the
root file. The deployment regression tests verify that the launcher resolves to
`Backend.gunnaire_backend.main`, that the root dependency file delegates here,
and that the deployed QBO client contract cannot return a refresh token.

Render provides `PORT` automatically. Attach a persistent disk at `/var/data` and set `GUNNAIRE_BACKEND_DATA_DIR=/var/data`; this keeps both the SQLite database and uploaded field documents outside Render's ephemeral filesystem. Configure the following as encrypted Render environment variables, never in the repository:

```sh
GUNNAIRE_BACKEND_AUTH_MODE=google-id-token
GUNNAIRE_GOOGLE_CLIENT_ID=your-iOS-google-client-id.apps.googleusercontent.com
GUNNAIRE_GOOGLE_ALLOWED_DOMAIN=gunnaire.com
GUNNAIRE_APPLE_CLIENT_ID=com.gunnaire.businesssuite
GUNNAIRE_APP_SESSION_DAYS=30
# Keep disabled until a provider approves the business and production link.
GUNNAIRE_CUSTOMER_FINANCING_ENABLED=false
GUNNAIRE_CUSTOMER_FINANCING_PROVIDER_NAME=your-approved-provider
GUNNAIRE_CUSTOMER_FINANCING_APPLICATION_URL=https://provider.example.com/your-production-application
GUNNAIRE_CUSTOMER_FINANCING_MIN_AMOUNT=500
GUNNAIRE_CUSTOMER_FINANCING_MAX_AMOUNT=50000
GUNNAIRE_QBO_CLIENT_ID=your-intuit-client-id
GUNNAIRE_QBO_CLIENT_SECRET=your-intuit-client-secret
GUNNAIRE_QBO_REDIRECT_URI=https://gunnaire.com/wp-json/ga/v1/qbo/oauth/callback
GUNNAIRE_QBO_ENVIRONMENT=production
GUNNAIRE_QBO_TOKEN_ENCRYPTION_KEY=your-fernet-encryption-key
GUNNAIRE_QBO_WEBHOOK_VERIFIER_TOKEN=your-intuit-webhook-verifier-token
# Use a separate Fernet key for APNs device tokens; never reuse the QBO key.
GUNNAIRE_PUSH_TOKEN_ENCRYPTION_KEY=your-separate-fernet-encryption-key
GUNNAIRE_APNS_TEAM_ID=7C4B3RR7RD
GUNNAIRE_APNS_KEY_ID=your-10-character-apple-key-id
# Base64 of the complete Apple .p8 file, stored only in Render's secret manager.
GUNNAIRE_APNS_PRIVATE_KEY_BASE64=your-base64-p8-private-key
GUNNAIRE_APNS_TOPIC=com.gunnaire.businesssuite
GUNNAIRE_BACKEND_DATA_DIR=/var/data
# In-service backups are on by default: a verified artifact is written to
# <data dir>/backups whenever the latest verified backup is 20 hours old, and
# the newest 3 are kept. Set GUNNAIRE_BACKUP_DIR to place them elsewhere.
GUNNAIRE_BACKUP_AUTOMATION=on
GUNNAIRE_BACKUP_INTERVAL_HOURS=20
GUNNAIRE_BACKUP_RETAIN_COUNT=3
```

Use `api.gunnaire.com` as the custom HTTPS domain after Render provides its DNS target. Do not enable public booking, customer portal, or customer financing until the corresponding customer-facing route, privacy notice, provider approval, and production acceptance tests are complete. Establish an off-host backup of the mounted data before production use.

## What It Stores

- Approved GunnAire app users and roles.
- Active/inactive access state.
- Revocable Apple and Google application sessions. Only a one-way SHA-256 session-token hash, provider, provider subject, approved email, creation/use/expiry times, and revocation state are retained; provider identity tokens are not stored.
- The stable Apple subject-to-approved-user link plus a minimal idempotent account-event ledger. The event ledger stores a subject hash, event type/time, processing time, matched business account, and revocation counts; it does not store Apple's signed payload or a private-relay address.
- Opt-in staff-notification registrations. The APNs device token is encrypted with a dedicated Fernet key and linked to the exact approved email, application session, app installation, bundle, environment, and platform. API responses and audit events never return the token or its fingerprint. Durable delivery rows retain only generic routing metadata and provider status; customer names, addresses, balances, card data, and payment amounts are excluded from notification payloads.
- Uploaded receipt/document files under `Backend/storage`, retaining their service call, invoice, estimate, customer-equipment, equipment-name, and customer links for cross-device retrieval.
- Field payment collection records for admin QuickBooks reconciliation.
- QuickBooks change-event metadata for the currently authorized company realm. The raw provider payload, realm ID, customer content, and credentials are not retained or returned to the app.
- Transactional email and staff-reviewed service-text audit records, linked to the customer, job, maintenance agreement, estimate/invoice, and attachment names. Each attempt retains its channel, typed workflow/template, authenticated staff actor, consent snapshot, sent/failed/suppressed state, safe provider detail, and result time. Text recipients are normalized and validated before storage. Active staff may append their own evidence; only administrators may list company-wide communication history. The backend stores no message body and does not itself send automated SMS.
- Administrator-only server activity events for role changes, shared-document uploads, payment metadata, customer-communication records, booking claims, and QuickBooks authorization lifecycle actions. Tokens, card data, and customer-content fields are intentionally not recorded.
- An optional public online-booking request inbox. It never creates a job directly: dispatch imports, qualifies, and schedules each request.
- Optional customer-portal link metadata. Only a SHA-256 token hash is stored; management responses contain no URL or token. Open count and last-opened time are operational hints only and may include mail or security previews.
- No customer-financing application data. The backend returns only a static approved provider name, HTTPS handoff URL, and optional estimate amount limits; applicant, credit, underwriting, rate, term, and decision data remain with the provider.
- Administrator supplier-order attempts. The server retains the idempotency key, exact safe request hash/snapshot, purchase-order identity, connector kind, original actor, state, safe error code, and sanitized accepted acknowledgement. Supplier credentials, account secrets, and raw provider responses are never stored in these rows or returned to the app.
- Backend metadata in `gunnaire_backend.sqlite3`.

The primary admin `eric.gunn@gunnaire.com` is seeded automatically and cannot be deactivated.

Shared-document uploads validate all metadata before a file is written and reject files above `GUNNAIRE_MAX_DOCUMENT_BYTES` (12 MiB by default). Browser CORS is deny-by-default; configure only the specific HTTPS origins that need it with `GUNNAIRE_ALLOWED_CORS_ORIGINS`. Native GunnAire Ops clients are unaffected.

## Staff push notifications

Staff alerts are optional and account-bound. GunnAire Ops asks for Apple notification permission only after a signed-in user chooses **Settings → Staff Notifications → Enable Staff Alerts**. The app registers with APNs on every opted-in launch/foreground, forwards the current token directly to the backend, and never caches that token locally. Registration, lookup, and removal use `POST /api/push-devices`, `GET /api/push-devices/current`, and `DELETE /api/push-devices/{installationID}`; all three require a current revocable GunnAire application session. The shared development API token and legacy one-time provider token cannot create a registration.

The backend queues one idempotent alert per active installation when a new field-payment collection task is assigned. Assignment creation never waits for APNs. A background worker sends through Apple's HTTP/2 provider API, retains transient failures with bounded retry, and deactivates invalid or unregistered device tokens. Logout, session expiry, and user deactivation immediately suppress pending deliveries for that registration. The visible alert is deliberately generic—**New collection task**—and its private route contains only a version, event identifier, route type, and invoice UUID. The app re-applies current business-account, role, assignment, invoice-visibility, and outstanding-balance checks after a tap.

Create the APNs signing key only in the authorized Apple Developer account. Put its Team ID, Key ID, base64-encoded `.p8` contents, bundle topic, and the separate token-encryption key into the deployment secret manager. Never commit or upload the `.p8` file to this repository. The backend generates APNs provider JWTs from that key, caches them for less than Apple's one-hour provider-token window, and automatically clears the cache and retries once when APNs reports a stale or invalid provider token. The service accepts only topic `com.gunnaire.businesssuite`; Debug registrations use Apple's sandbox and Release/TestFlight registrations use production APNs. `GET /api/readiness` reports missing/invalid provider configuration, undecryptable registrations, credential rejection, stale backlog, and recent permanent failures without exposing a token or notification payload.

Source `2026.08.28.13` includes this path, but it is not production-active until that reviewed source is deployed, the APNs secrets are configured, the App Store privacy answers include the linked device identifier used for app functionality, and an opted-in signed physical device passes sandbox and production delivery tests.

## Online booking handoff

Keep public intake disabled by default. When a reviewed website form and HTTPS deployment are ready, set `GUNNAIRE_PUBLIC_BOOKING_ENABLED=true`. The form posts JSON to `POST /api/public/service-requests` with `customerName`, a `phone` or `email`, `summary`, `requestedServiceType` (`service`, `estimate`, `install`, or `maintenance`), `urgency`, and explicit `contactConsent: true`. An empty `website` honeypot may be included.

The endpoint is rate-limited per source IP (default: five requests/hour), stores only request data, and returns an acknowledgement. It does not expose availability or create a customer/job. Authenticated Dispatch/Admin inbox responses label these requests with `source: website`; production backend `2026.08.27.3` and newer clients support the attribution, while clients remain tolerant of older responses. Dispatchers import requests from **Schedule → Incoming Requests → Import Online**, qualify them, and create the appointment; scheduling claims the server request so it cannot be imported again. Add website-specific bot protection, terms/privacy links, and a contact-consent notice before enabling it publicly.

## Customer portal handoff

The customer portal is intentionally disabled by default. It is not a general customer-login system or a public business API. When the business is ready to publish it behind HTTPS, set:

```sh
export GUNNAIRE_CUSTOMER_PORTAL_ENABLED=true
export GUNNAIRE_CUSTOMER_PORTAL_BASE_URL="https://portal.gunnaire.com"
export GUNNAIRE_CUSTOMER_PORTAL_MAX_DAYS=30
```

An administrator can then create an expiring, revocable link from a job in GunnAire Ops. The link shows only the escaped appointment, linked-invoice summary, and—when explicitly selected—the exact pending-estimate label and amount provided at creation time. It cannot browse customer data, change scheduling, download files, or take a payment. The estimate option is all-or-none and is bound to the estimate UUID plus a SHA-256 revision digest created from the local customer/job/amount/line-item snapshot. The server requires valid customer email and UUID business references, rejects malformed/negative/non-finite amounts and non-integral expiry values, and accepts one normalized HTTPS origin without credentials, path, query, or fragment.

Tokens are random, only their SHA-256 hashes are retained, capability URLs are redacted from access logs, and create/revoke actions enter the audit log. Public responses are non-cacheable and use CSP, frame, referrer, MIME, permissions, and cross-origin isolation headers. Successful opens increment non-sensitive management metadata; this is deliberately labeled **Opened**, not **Viewed** or **Read**, because email and security scanners may follow a link. A linked estimate may accept one named confirmation only; replay returns the original receipt rather than changing its identity. An administrator then imports that response into the exact CloudKit-backed estimate. The app revalidates the customer/job relationship, amount, option label, revision digest, link/response timestamps, and any existing approval evidence before applying it, and reports the server response as `applied` or `needs_attention`. An applied response cannot be downgraded. Staff must still explicitly share the link; no email is sent automatically.

Before enabling it for customers, deploy reviewed backend `2026.09.06.19` or newer, host the route on the exact configured HTTPS origin, publish a customer-facing privacy notice, add edge abuse/rate controls, and verify create/open/approval/reconciliation/expiry/revocation from approved production accounts. This candidate makes applied resolutions immutable across concurrent requests, commits their audit evidence atomically, and rechecks approval-link expiry and revocation. See `PORTAL_APPROVAL_REVIEW.md` for regression evidence. Backend readiness reports the portal as needing attention while disabled, error for an unsafe origin, and ready only for a valid enabled HTTPS origin.

## Customer self-service accounts

The account portal is separate from the expiring link portal above and remains disabled by default. Before enabling it, configure `GUNNAIRE_CUSTOMER_ACCOUNTS_ENABLED=true`, `GUNNAIRE_CUSTOMER_ACCOUNTS_BASE_URL` to the exact public HTTPS origin that serves `/account` and `/account/verify`, `GUNNAIRE_EMAIL_PROVIDER_API_KEY` to a Postmark server token, and `GUNNAIRE_EMAIL_FROM_ADDRESS` to a verified sender. Keep the token in the host secret store; never commit it. A missing origin, token, or sender makes signup return 503 without issuing a link. Confirm the hosted route and a real sign-in email with approved test addresses before inviting customers.

The backend limits magic-link attempts by its socket peer, ignoring untrusted `X-Forwarded-For`. No trusted-proxy identity mechanism is configured for this route. Behind a shared reverse proxy, the default five attempts per hour may therefore be shared by **all** customers; configure a trusted edge rate limit and abuse controls before public use. A failed or uncertain email send returns 503; the short-lived link stays usable if the provider accepted it but its response was lost. A staff administrator must link each signup to a business customer. Invoice access additionally requires that the customer's QuickBooks ID resolves in the active realm with a primary email matching the verified signup email; changing the realm or that email suspends invoice display for review. A customer with a different billing email needs the QuickBooks record corrected or an explicit reviewed account policy before invoices can appear. This source does not establish a live Postmark setup, hosted route, privacy notice, signed app build, or customer acceptance.

## Customer financing handoff

Customer financing is disabled by default. After an approved provider supplies a production, provider-hosted application URL, configure:

```sh
export GUNNAIRE_CUSTOMER_FINANCING_ENABLED=true
export GUNNAIRE_CUSTOMER_FINANCING_PROVIDER_NAME="Approved HVAC Finance"
export GUNNAIRE_CUSTOMER_FINANCING_APPLICATION_URL="https://provider.example.com/gunnaire/apply"
export GUNNAIRE_CUSTOMER_FINANCING_MIN_AMOUNT=500
export GUNNAIRE_CUSTOMER_FINANCING_MAX_AMOUNT=50000
```

`GET /api/customer-financing` requires an active staff session and returns contract version 1. It contains only the static provider name, validated HTTPS application URL, optional amount limits, and explicit `providerHostedApplication: true` / `canSubmitApplication: false` controls. The endpoint rejects credential-bearing, non-HTTPS, fragmented, or malformed URLs and invalid amount ranges without returning the unsafe URL.

Eligible open or accepted estimates expose the referral inside **More Estimate Actions**. GunnAire Ops opens the provider's site without appending customer, estimate, or amount data to the URL and records only a CloudKit-backed job activity that the referral link opened. The app and backend never collect an application, Social Security number, credit response, underwriting result, rate, term, or approval status. Complete provider onboarding, legal/privacy review, staff training, and production-device acceptance before enabling this flag.

## Supplier connector boundary

`GET /api/supplier-connectors` and `POST /api/supplier-connectors/orders` require an active Admin application session. Discovery returns safe readiness records only. Backend source `2026.08.30.16` requires supplier contract version 2. Submission requires a 16–128 character `Idempotency-Key`, validates a strict USD purchase-order payload with one to one hundred stable-ID lines, rejects unsupported or secret-shaped fields, and stores no supplier credential or raw provider response. Every line contains a bounded item name, internal SKU and/or supplier part number, positive quantity, and nonnegative expected unit cost.

The built-in registry intentionally contains no live adapter. A deployment module may register a reviewed `SupplierConnectorAdapter` only after the supplier authorizes the business account and provides the exact integration contract, test account, branch/pricing rules, and order authority. The adapter must implement `submit_order` and `recover_order`. Its acknowledgement must return one `confirmedLines` entry for every requested line ID, no extras or duplicates, the exact requested quantity, a compatible supplier part number when present, and a valid confirmed unit cost. Any mismatch is an invalid/unknown adapter outcome and cannot be stored as accepted. A timeout or unknown provider result moves the attempt to `unknown`; every retry calls only `recover_order` with the original request and key. The backend never resubmits an uncertain order. One active or accepted attempt is permitted per local purchase order, and an accepted response is replayed only when the request hash and idempotency key match. Discovery treats an active contract-version-1 adapter as upgrade-required rather than ready.

The app exposes a compact **Approved Connector** lane in the existing supplier-confirmation sheet and otherwise retains manual confirmation. Johnstone DirectConnect/Punch-out and Lennox Partner remain unavailable until their separate provider onboarding is complete. See `VENDOR_CONNECTORS.md`.

## QuickBooks OAuth bridge

`POST /api/qbo/exchange`, `/api/qbo/refresh`, and `/api/qbo/revoke` are administrator-only backend operations used by the app after the registered HTTPS callback hands the authorization code back to `gunnaireops://`. The bridge encrypts and retains the rotating Intuit refresh token in its persistent database; the app receives only a short-lived access token. The client realm and sandbox/production environment must match the saved backend connection before it can refresh. Set a valid `GUNNAIRE_QBO_TOKEN_ENCRYPTION_KEY` and `GUNNAIRE_QBO_ENVIRONMENT` before authorizing QuickBooks. Store that Fernet key only in the deployment secret manager, keep it stable while a QBO connection exists, and rotate it only through a planned decrypt/re-encrypt migration. Run this backend behind HTTPS in production business-identity mode before connecting a production QBO company; an approved Google or Apple application session receives the same server-enforced role.

The realm-bound accounting configuration includes the default sales item plus income, expense/COGS, Accounts Payable, bank, and credit-card accounts. Version `2026.08.30.15` adds the three Accounts Payable columns as a forward-compatible migration with empty defaults for an existing database. An existing realm therefore remains readable but intentionally fails readiness until an administrator using GunnAire Ops build `2026083001` or later reopens **QuickBooks Management → Overview → Accounting Mappings**, selects a provider account whose type is exactly `Accounts Payable`, and saves the reviewed configuration. Do not populate or guess that reference from an environment variable.

## QuickBooks change webhooks

Configure Intuit's current CloudEvents v1.0 webhook destination as:

```text
https://gunnaire-api.onrender.com/api/qbo/webhooks
```

Copy the verifier token supplied by Intuit into the encrypted Render variable `GUNNAIRE_QBO_WEBHOOK_VERIFIER_TOKEN`. The receiver verifies the `intuit-signature` HMAC against the exact request body, rejects legacy or malformed payloads, accepts only events for the currently authorized QBO company realm, and deduplicates Intuit event IDs. It retains only the event ID, entity type/ID, operation, and timestamps. Admin clients can read pending metadata at `GET /api/qbo/webhook-events`; the app acknowledges the exact event IDs only after a complete successful QBO refresh. Failed syncs and events that arrive during a sync remain pending.

Subscribe the entities the app reconciles: Customer, Item, Estimate, Invoice, Vendor, Bill, Purchase, Payment, SalesReceipt, Deposit, PaymentMethod, and Attachable. Add `VendorCredit` only after GunnAire Ops build `2026083001` or later is deployed; that build includes Vendor Credit pagination in the required complete-sync path, so its pending events are acknowledged only after the fetch succeeds. Use Intuit's portal test-event function after both sandbox and production are configured. Until the verifier token exists, the endpoint fails closed and backend readiness reports QuickBooks Change Alerts as requiring attention.

## Quick Checks

```sh
curl http://macstudio.local:8787/health
curl -H "Authorization: Bearer replace-with-a-long-random-token" http://macstudio.local:8787/api/users
curl -H "Authorization: Bearer replace-with-a-long-random-token" http://macstudio.local:8787/api/customer-financing
# Requires Backend/requirements.txt, including cryptography and google-auth.
python3 -m unittest discover -s Backend -p 'test_*.py' -v
```

`/health` includes a non-secret `serviceVersion` marker. After every production
backend change, verify that the live HTTPS response reports the expected marker
before treating the deployment as current.

Field payment records are accepted at `POST /api/payments`. The app sends metadata only: amount, method, customer/invoice references, last four digits, authorization reference, notes, and collector email. Full card numbers, CVC values, and bank account numbers are not stored by this backend.

Administrators can review recent shared-server activity from **Settings → Sync → Shared Server Activity**, or request `GET /api/audit-events`. This log supports operational review; it is not a replacement for an immutable compliance archive or tested backup policy.

Administrators can request `GET /api/readiness` or use **Settings → Sync →
Shared Server Readiness** to verify persistent data placement, SQLite integrity
and write access, document-storage write access, business authentication mode,
customer-financing handoff readiness, encrypted QBO authorization, and recent backup evidence. Details never include
paths, tokens, secrets, or customer content.

Use `Backend/backup_backend.py` for manifest-backed backup creation,
verification, and a non-overwriting restore drill. See
`BACKEND_OPERATIONS_RUNBOOK.md` for the production procedure and ownership
gates. The running service also creates a verified backup on its own once the
latest verified backup is `GUNNAIRE_BACKUP_INTERVAL_HOURS` old (default 20,
always below the 24-hour readiness target). Its artifacts are named
`<data dir>/backups/gunnaire-auto-backup-<timestamp>`; it rotates them to the
newest `GUNNAIRE_BACKUP_RETAIN_COUNT` (default 3) before checking that free
disk space is at least twice the live data size, never removes the artifact
`backup_status.json` cites or any directory it did not create, sweeps
leftovers of an interrupted copy, backs off after repeated failures, and
records the outcome of its last attempt in the readiness detail. A
`backup_status.json` record proves local verification only; retain the
artifact outside Render and its persistent disk.


## Candidate request-memory bounds (2026-10-15)

Common metadata JSON requests are limited to 1 MiB before reading. The reader
requires ASCII decimal Content-Length, rejects duplicate lengths and unsupported
Transfer-Encoding, and rejects truncated bodies. Existing route error contracts
remain HTTP 400. Document uploads retain their configured decoded-file limit
(default 12 MiB) and their separate base64 envelope limit; oversized documents
remain HTTP 413.

At most one `/api/documents` upload may decode/store/respond at once per process.
Excess requests are rejected before reading or storing their body with HTTP 503.
An HTTP client still sending a body can instead observe a connection closure;
it must retain the original file and present/retry the failed upload. Native
attachment flows retain local files and record upload failure. This is not an
idempotency guarantee for arbitrary lost replies after a successful upload.
Slots release after both successful and failed storage attempts.

Both the root launcher and Render's canonical `cd Backend; python3 gunnaire_backend.py`
entrypoint use the shared `BoundedBusinessServer` (64 connection handlers,
10-second socket timeout). Excess connections close before a handler is created. The upload
limit does not bound every replica/download/provider allocation or establish an
RSS budget. Synthetic local macOS profiling of eight concurrent 12 MiB uploads,
small role-filtered replica reads and a 24 MiB backup reduced observed server
peak RSS from about 443 MiB to 180 MiB, with excess uploads rejected and then
successfully retried sequentially. Client buffers were in a separate process.
This does not identify the cause of the October Render restarts or prove safety
at the server's maximum connection count / maximum replica payload.

Regression coverage: `python -m unittest Backend.test_request_body_limits` uses
isolated storage and real authenticated HTTP to verify >1 MiB and exact-limit
upload/readback, limit+1 rejection, capacity rejection and slot cleanup.

Current candidate `2026.11.02.1` admits at most one document-byte
download per process across general document and staff workspace media routes.
The shared slot spans verified filesystem read, post-read authority/binding checks,
and socket write; it releases on success, rejection, timeout or disconnect. Busy
requests return HTTP503 without reading the file. Manifests/authorization metadata
remain available. Existing hash/size proof, no-symlink reads, attachment headers and
post-read revocation checks remain intact. Files are still buffered (up to64MiB);
this bounds simultaneous download allocations, not individual or global RSS.
Direct streaming was rejected because it would send bytes before verification;
NAS relocation alone would retain the same allocation. Clients must retain local
state and retry failed GETs; automatic native retry is not asserted. Other replica
and provider/PDF allocation paths remain outside this cap.

Historical two-slot evidence (superseded by the current one-slot limit):
a synthetic eight-client64MiB download probe (separate client process, paused
responses) measured server RSS about1200MiB before and383MiB after this cap.
Two responses were admitted; six received503 and subsequently retried with exact
size/hash readback. RSS remained near peak afterward; allocator retention and
other work still require host-quota/mixed-load/soak verification. This is not a
production memory budget or evidence identifying the Render restart cause.

Real TCP reset and non-reading-client timeout regressions exercise both download
routes, then require a successful byte-identical download using the released slot.
The timeout fixture uses the same BoundedBusinessServer mechanism with0.3seconds
instead of production10seconds; it does not disable diagnostics or alter product
timeouts. A mixed local process probe observed two12MiB uploads plus general/staff
64MiB downloads during verified backup, with12 representative47,433-byte replica
responses. Sampled peakRSS427MiB; workload2.893seconds/52.53MiB/s including a
two-second receive pause. All uploads/readbacks/downloads/replica/backup checks
passed. Sampling can miss short peaks; post-GCRSS stayed near427MiB. This is not
a quota guarantee, maximum-replica stress test, long soak or incident diagnosis.

### October 2026 certificate trust advisory

The canonical requirements require `certifi>=2026.10.19` for the CA bundle used by Requests and HTTPX. Install from the repository-root requirements file and verify the resolved Certifi version in the actual deployment. Native Render system trust stores also require a new build; custom CA bundles and Docker images require separate verification. A healthy endpoint does not establish patched outbound TLS trust. See https://render.com/docs/advisory-emudhra. Deployment requires the normal backup, compatibility, and approval gates; no deployment is performed by changing this file.

### Exact Render entrypoint quota check (2026-10-27)

The direct-entrypoint regression fills all 64 connection slots, verifies refusal
of a 65th request, then verifies socket expiry and health recovery. Default-capacity
coverage also holds one download and verifies that the other route rejects before
reading bytes, then succeeds after release. Both document caps are now one per
process; file-size and integrity limits are unchanged.

A mixed synthetic run using the exact Render entrypoint exceeded a conservative
512,000,000-byte sampled RSS guard with the previous two-upload/two-download
limits (514,359,296 bytes). The guard terminated that fixture process. Retest
evidence for the reduced limits is recorded outside the source checkout. This
macOS experiment cannot establish Linux cgroup/0.5 CPU or production-data headroom.
Keep live quota, populated replica, provider/PDF, and sustained-load verification
as release gates. Do not automatically replay uploads after uncertain transports.

The corrected fifteen-wave mixed run (360 initial requests; 92.891 seconds)
peaked at 418,611,200 bytes across 1,557 RSS samples. All 60 replica pages and
document readbacks passed hash checks, all monitored health responses stayed
below five seconds, and the fixture backup verified. It survived the
512,000,000-byte guard but FAILED the retained 409,600,000-byte (20% headroom)
target. This remains a release gate, not an accepted production memory margin.
105 rejected downloads subsequently succeeded; 75 uncertain upload transports
were not replayed. Admission limits sacrifice throughput during large transfers.

### Verified document-buffer repair (2026-10-27)

Allocation profiling of the same fifteen-wave workload identified document chunks
and their joined copy as the largest traced buffers (about 79.7 MB each when a
download overlapped upload verification). Between waves live traced allocations
returned to about 42.6 MB while RSS stayed elevated. This supports temporary
duplication plus allocator retention in the fixture; it does not exclude a
production leak or other native allocations. Profiler overhead is excluded from
the release workload measurement.

The reader now pre-sizes BytesIO once to the validated file length rather than
retaining a chunk list plus a joined full-size copy. An initial growing-BytesIO
experiment worsened RSS and was rejected after the guard stopped it at
599,769,088 bytes; its failed evidence is retained. It still returns immutable bytes only after
size, descriptor identity/timestamps and SHA-256 verification; no unverified
streaming was introduced. A maximum-size 64 MiB read measured peak traced
allocation 134,346,173 bytes before and 67,243,408 bytes after on CPython 3.14.7.
A subprocess regression enforces less than 96 MiB peak for that verified read
and exact output length/hash. This allocation gate is distinct from the unchanged
512,000,000-byte RSS limit and 409,600,000-byte headroom target.

With pre-sizing, the unchanged fifteen-wave workload passed all original gates:
peak RSS 246,710,272 bytes (previous chunk-list baseline 418,611,200), duration
93.284 seconds and 1,529 samples. Health, document hashes, replica hashes and
automatic backup verification passed. The final-wave RSS plateau was about
245.6 MB and final idle RSS about 216.1 MB. These are local CPython/macOS results;
Linux 512 MB / 0.5 CPU, production-populated replica and provider/PDF workloads
remain deployment verification gates. Earlier failed runs remain evidence.

The same workload extended to 45 waves also passed: 249,806,848-byte peak across
4,547 samples / 272.609 seconds. RSS plateaued near 249 MB and ended at
185,647,104 bytes. All 180 replica reads, 315 safe download retries, 127 upload
readbacks and fixture backup verification passed; maximum health latency 30 ms.
233 uncertain upload transports were not replayed. No unbounded growth was
observed over this interval; native allocations and longer production runs remain
outside that conclusion. This extension stresses memory, not Render's disk quota.


### Retained document upload operations

New clients retain a UUID before sending a document and first read
`GET /api/document-uploads/{operationID}`. Only a versioned
`document-upload-recovery-v1` response with explicit `document: null` permits
an initial POST. A found result must match the retained local bytes and metadata.
A missing route, failed lookup, or uncertain transport result never authorizes a
blind write replay. Deploy the supporting backend before distributing these clients.

`POST /api/documents` accepts optional `operationID` for backward compatibility.
The same actor, operation and normalized request recover the original ID and hash;
changed payloads or another actor receive 409. Stored operation proof is immutable.
Recovery verifies stored bytes and current authority. Legacy unkeyed uploads remain
supported, but legacy uncertain native attachments cannot mint recovery identities.
Actor-bound upload identities are excluded from staff replica transfer.

One upload slot still rejects overload before reading large bodies. Some clients
observe a broken pipe instead of the early 503. Neither is upload completion;
clients retain their original operation and reconcile through the versioned GET.
The quota workload and 20% headroom requirement are unchanged. Linux synthetic
success does not establish the historical production restart cause or live headroom.

### Offline maintenance admission (opt-in)

`GUNNAIRE_MAINTENANCE_MODE=1` (or `true`) enables maintenance on the next
process start. Unset, `0`, or `false` retains existing behavior. Other values
fail closed with a configuration error. There is no HTTP toggle. Enabling or
removing this setting in production requires separate deployment/configuration
approval; this feature does not itself change any deployed setting.

Startup still performs the explicit, existing schema initialization and migration
transaction, including required identity/schema backfills. That transaction is
**not** a frozen-business validation phase. In maintenance it skips the ordinary
primary-administrator upsert: an inactive or non-admin account is not reactivated
or promoted. On an empty database no administrator is provisioned in this mode.
After initialization, backend database scopes open the existing database with
SQLite `mode=ro` and `query_only=ON`. Missing databases are not created by reads.
Application logging and storage-directory setup are not business-record writes.

Only exact query-free `GET /health`, `GET /api/session`, and `GET /api/readiness`
are admitted (plus existing nonmutating CORS OPTIONS). Existing authentication
and administrator requirements remain. A valid local application session is
checked without updating last-used timestamps; expired/revoked/inactive sessions
are denied without revocation/deactivation writes. Remote Google identity-token
fallback is disabled. Existing explicitly configured development API-token mode
retains its original semantics; maintenance never enables it. Readiness reports
`status: maintenance`, `releaseReady: false`, and write/provider checks as
`not_run`; it does not execute disk fsync or SQLite write probes.

All other supported GET, POST and DELETE routes return HTTP 503 before auth,
body handling, claims or callbacks. This includes provider-backed reads, portal
open tracking, mail recovery, uploads, supplier orders, OAuth callbacks, webhook
ingress and webhook acknowledgments. Webhook events remain pending; 503 is not
an acknowledgment. Clients must retain pending work. Maintenance is intentionally
not a full functioning customer/office app mode.

APNs, estimate publication and scheduled-backup workers do not start. Their
execution/claim boundaries and automatic backup sweep/prune paths are suppressed
before work. Known QBO/Google/Drive/mail/APNs/transactional-email gateways and
provider job mutation boundaries also reject direct calls, including token
exchange/refresh/revoke paths. The local-AI HTTP entrypoint uses the same admission
policy. This is application-level suppression, not an OS network sandbox for
arbitrary code or operator scripts. Explicit standalone backup/migration tools
remain separate operator actions and are not invoked by maintenance startup.

Synthetic maintenance tests compare complete logical database snapshots around
session reads, queued work and token operations, including 134 unacknowledged
synthetic webhook events. Existing normal-mode suites and unchanged Linux quota
workloads remain required. A production maintenance start still requires a fresh
verified backup and reconciled working encryption/provider configuration; it is
not permission to deploy or evidence of production secret continuity.

The older production revision `c6d4077` does not implement this flag. A rollback
to that revision must not be assumed to retain provider/worker suppression.
Any release plan must separately approve its downtime, startup migrations,
configuration continuity, fresh backup and post-deployment rollback policy.

### Integrated upload and storage changes

This candidate also includes the November 9 upload disk admission, checkpoint
and rotation safeguards. See `UPLOAD_DISK_ADMISSION.txt`, `UPLOAD_RELEASE_GATES.txt`,
`RECOVERY_SNAPSHOT_VERIFICATION.txt` and `STORAGE_ROTATION.md`. Maintenance mode
and the storage rotation gate have separate purposes. Starting maintenance
does not establish custody of the keys or authorize offline migration.
The integrated service still needs isolated Linux quota validation with the
512000000-byte cap and 409600000-byte headroom gate before production release.
