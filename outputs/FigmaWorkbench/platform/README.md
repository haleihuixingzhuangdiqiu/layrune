# Layrune Platform / 服务平台

Local/test implementation of the website, accounts, server-authoritative trials, simulated orders, feedback, launch metrics, and protected admin console. Node.js 24 built-ins only (HTTP, SQLite, scrypt); no third-party packages. No public deployment or real payments have been performed.

## Run / 本地启动

```sh
cd outputs/FigmaWorkbench/platform
FIGMAN_DATA_DIR="$HOME/Library/Application Support/FigmanPlatform" node server.mjs
```

Open `http://127.0.0.1:4319` (the same origin as the current macOS test build). `/` serves the product demo, `/account` serves the existing account/feedback UI, and `/admin` is the protected dashboard. The product build is read from sibling `outputs/SigmanWebsite/dist`; keep it beside the platform when preparing a deployment. Use a persistent directory outside the app bundle; the default `.data` is for development only. The service listens only on loopback. Test and production live in separate subdirectories/databases. Stop with Control-C. An app reinstall or cache cleanup must never delete this server directory.

### 当前工作区的已有服务

当前唯一入口为 **http://127.0.0.1:4319/**；旧的 `4318` 是一次性验收地址，已停用。App、网站与账户使用同一服务。先检查 `http://127.0.0.1:4319/api/health`，服务正常时直接复用，不再启动第二份。

当前数据库在工作区 `work/platform-local-state/test/figman.sqlite`。若需要恢复此工作区的服务，从工作区根目录执行以下命令（Node.js 24+）：

```sh
FIGMAN_DATA_DIR="$PWD/work/platform-local-state" PORT=4319 node outputs/FigmaWorkbench/platform/server.mjs
```

不要切换到新的空数据目录冒充恢复已有账户。以上为本机预览，尚不是公网官网。

Test accounts can register in the UI. The trial begins when the server creates the normalized email account and lasts **10 minutes**. Production accounts have **1 day**. Client clock, arbitrary request dates, local preferences, login, server restart and app reinstall do not reset a surviving account's trial. Local test registration does not verify mailbox ownership; production registration is therefore disabled until a real verified identity provider is integrated. Creating an unrelated account is not claimed to be prevented by this test flow.

Create a local test administrator interactively (credentials are hidden, never accepted in arguments):

```sh
npm run admin
```

Use the same `FIGMAN_DATA_DIR`, `FIGMAN_ENV` and public origin as the server. The HTTP registration endpoint always creates a member; roles cannot be set by the client. Administrators can read the last 200 orders and feedback entries, total launches, distinct launching accounts, app launches, website visits, simulated orders and real-order count. This version intentionally has **no real order provider**, so real confirmed orders are zero.

## API contract / 客户端接口

JSON UTF-8. Native clients use `Authorization: Bearer <session-token>`; store the session in Keychain, not app settings or exports. Web clients use HttpOnly SameSite=Strict cookies and `X-Layrune-Request: 1` for POST. A same-origin policy and no CORS prevent cross-origin use. Production cookies are Secure. Request bodies are limited to 32 KiB.

| Method / path | Request | Result |
|---|---|---|
| GET `/api/health` | none | `ok,environment,simulationEnabled,serverTime` |
| POST `/api/auth/register` | `email,password` (12–128 chars) | `token,user,entitlement` |
| POST `/api/auth/login` | `email,password` | `token,user,entitlement` |
| POST `/api/auth/logout` | `{}` | revokes current session |
| GET `/api/me` | auth | `user,entitlement` |
| GET `/api/entitlements` | auth | entitlement object |
| POST `/api/actions/authorize` | `feature: ai_export/codex_handoff/cloud_sync` | `allowed,feature,entitlement` or 402 |
| POST `/api/orders` | `idempotencyKey` | `order` in pending state |
| POST `/api/orders/:id/confirm` | `idempotencyKey,confirmSimulation:true` | `order,entitlement` |
| POST `/api/feedback` | `idempotencyKey,message,source:app/website` | `id,replayed` |
| POST `/api/events/launch` | `idempotencyKey,source:app/website` | `id,replayed` |
| GET `/api/admin/dashboard` | admin auth | `environment,serverTime,metrics,orders,feedback` |

`user={id,email,role}`. `entitlement={environment,serverTime,trialStartedAt,trialEndsAt,state,canUseProtectedFeatures,paidUntil,simulationEnabled}`. Dates are ISO8601 UTC. State is `trial`, `expired`, or `active`. Error shape: `{error:{code,messages:{zh,en}}, entitlement?}`. A 402 includes fresh entitlement. Never infer authorization from a displayed local countdown. The app must call `/api/actions/authorize` before a protected action and fail closed if the service is unavailable. Local compiled code can still be reverse-engineered; this service is not a claim that offline local work cannot be patched. Valuable hosted capabilities must ultimately be performed and gated on the server.

Retry keys: 8–100 ASCII letters/digits/underscore/hyphen; UUIDs recommended. Feedback and launch idempotency are per user and survive restart. Reusing a key with a different body yields **409 conflict**; do not misreport it as a permission or quota error. Payment creation alone never grants access. Only the explicit final confirmation activates the simulated order; repeated or concurrent confirmations of the same order add access once, even if a retry accidentally has a new key. Confirmed simulation adds 30 days. It never charges money and is labelled `kind=simulated, amountMinor=0, currency=CNY`. Do not call confirmation when a payment dialog merely opens.

An app process should generate one launch UUID and retry that same event. Website visits use one per session/tab. Multiple launches by one user count as multiple events but one unique launched user. A feedback failure must retain its original UUID/body for retry.

## Security and deployment / 安全与阿里云部署准备

- Passwords use random per-user salts and scrypt, not plaintext. Sessions store SHA-256 digests, expire server-side, and revoke on logout. Production registration is closed; administrator provisioning is offline only.
- SQLite uses WAL, transactions, foreign keys and a private 0700 directory/0600 DB. Back up the database with SQLite's backup API or a consistent checkpoint/snapshot, including pending WAL; never copy a live DB file alone. Keep data on persistent encrypted storage. Restrict host access, back up off-host and test restoration.
- Logs contain no passwords, session tokens, PATs, feedback text or complete authentication responses. Website renders user content using textContent; CSP blocks inline scripts, framing, external scripts and inline handlers. Auth rate limits are local-process admission controls; deploy an edge rate limiter before public exposure.
- For Alibaba Cloud: prepare a single ECS/container host, persistent disk, HTTPS reverse proxy/ALB and a private service listener. Set `FIGMAN_ENV=production`, `FIGMAN_PUBLIC_ORIGIN=https://your-approved-host`, `FIGMAN_DATA_DIR=/persistent/private/path`; do not place secrets in the app or static site. For a staging simulation explicitly set `FIGMAN_ENABLE_SIMULATION=1`. Otherwise production simulation is disabled.
- No cloud resources purchased, domain registered, public endpoint deployed or payment merchant credential configured. Public launch still needs verified identity/email recovery, TLS/host hardening, backups/monitoring, retention policy, privacy/terms, payment merchant/provider integration and signed verified webhooks. Real prices, taxes and receipts are not implemented. Horizontal scale requires shared durable transactions and shared rate limits; SQLite current mode is single service instance.
- The website's Figma scopes/limits guidance links directly to official docs. Seat, file plan and endpoint tier all matter. 401/403, 409 and 429 remain distinct; additional scopes do not eliminate rate limits.

## Verification / 验收

```sh
npm test
```

Actual loopback HTTP tests (isolated temporary SQLite dirs) cover trial/expiry/402, pending order without unlock, explicit simulated confirmation, concurrent idempotency, persistence and client-clock spoofing, production 1-day vs test 10-minute duration, session expiry/revocation, RBAC, CSRF/origin protection, payload limits, feedback retries/conflicts, metrics, environment separation and bilingual responses.

2026-10-14 browser acceptance: Chinese registration created a 10-minute server trial; final simulated payment unlocked access; feedback succeeded; English toggle translated all main visible sections and success states; member access to `/admin` was denied; an isolated synthetic administrator saw 1 simulated order, 0 real orders, 1 feedback entry, 2 total website events and 2 unique launching accounts. Desktop light-theme screenshots were visually inspected. Narrow viewport layout was subsequently checked through DOM geometry; dark web theme has not had reliable visual acceptance. Synthetic browser data is held only under `/private/tmp/figman-platform-preview-20261014`, never in the app package or production data.

## macOS integration / macOS 接入

The native integration is in `PlatformClient.swift`, `PlatformController.swift`, and `PlatformAccountView.swift`. It reads only public bundle keys: `FigmanServiceURL` and `FigmanServiceEnvironment` (`test` explicitly permits HTTP on 127.0.0.1 or localhost; production requires HTTPS). No default temporary server is hardcoded. The root view presents `PlatformAccountView(controller:)` when `controller.showAccount` is true and injects `await controller.authorize(feature:)` into protected operations. Missing configuration, network errors and expired trials fail closed; cached display state never authorizes execution.

Native session tokens use Keychain service `com.lgj.figman.platform.session` with an origin hash as the account identifier, separate from Figma PAT/OAuth. A changed origin never receives an old service's token. Restoring only publishes a session after `/api/me` succeeds, so transient failures remain retryable. Sign-out clears the in-memory account immediately, suppresses auto-restore, and attempts local Keychain deletion plus server revocation independently; unconfirmed remote revocation is reported explicitly. An authentication generation prevents a late restore/authorization response from replacing a newer sign-in/sign-out state.

Feedback outbox is stored outside disposable caches at `Application Support/FigmanAccount/feedback-outbox.json`, owner-readable only, scoped to service origin plus user ID. Retries preserve UUID and message; another account cannot submit that queue. Each app process has one launch UUID; retries cannot inflate launch counts. Dates render with the selected Layrune language. Account API errors have local Chinese and English messages; raw server text never reaches native error labels.

The native client has 8 focused tests, including an actual Swift URLSession → isolated Node HTTP trial-expiry/payment/feedback/logout round trip, plus unsafe URL rejection, server-time entitlement consistency, redacted credential descriptions, outbox persistence/account isolation/conflict detection, HTTP error typing, redirect rejection and bounded responses. This is separate from native on-screen acceptance of the final app build, owned by the main task.

Public packaging helper: `python3 scripts/package-platform-config.py <public.json> <unsigned Info.plist>`. Accepts exactly `FigmanServiceURL` and `FigmanServiceEnvironment`, rejects any extra/secret key, credentials, query, fragment or non-root path. Production requires standard-port HTTPS; HTTP is accepted only for explicit test on 127.0.0.1/localhost. Four Python tests cover valid packaging, rejection, atomic metadata preservation and non-disclosure of rejected content. Use `FIGMAN_PLATFORM_PUBLIC_CONFIG` in the build script; no environment file or service data belongs in the app bundle.

Pending simulated-order request IDs now survive native restarts and website page reloads, scoped per account and origin. Browser feedback retries retain their UUID/body in session storage; native feedback uses its durable outbox. Browser reload verification confirmed the same pending order ID after reopening; no extra confirmation was submitted. A 390px browser DOM check reported document width=scrollWidth=390 and a 358px main content width with 16px margins; dark-mode browser emulation did not yield a reliable dark screenshot, so dark visual acceptance remains unclaimed.

Native QA can construct `PlatformController(configuration: ..., outboxURL: <isolated file>, ephemeralSession: true)`. This mode never constructs or accesses a Keychain store, does not write account/order preferences, and keeps the session token only in memory. It still calls real account/entitlement/payment APIs and cannot bypass expiry or protected-feature checks. Without an explicit outbox URL it uses a unique temporary QA folder. Production defaults remain Keychain-backed.
