# Local/test platform review — 2026-10-14

Implemented and tested boundaries:

- Trial/account identity is durable SQLite server state. No client clock, cached flag, process restart or same-account re-registration resets it. Test and production databases/durations are distinct. Registration cannot request admin role.
- Simulation is explicit, zero charge, and separate from real orders. Pending order does not unlock; final confirmation is authenticated, owner-scoped and transactional. Repeated or concurrent same-order confirmations cannot add more access. Multiple distinct confirmed orders read the latest entitlement inside the transaction.
- Native requests validate configured origins, reject redirects, cap response bytes, avoid cookies/cache, redact credential debug descriptions and send tokens only as headers. HTTPS verifies system trust. No server secret enters the app, static site, exported files or logs.
- Local sessions are Keychain-backed per service origin. Restoring does not retain an unusable token after failed `/me`. Offline sign-out clears local state and suppresses auto-restore; a server revocation failure is explicit. Authentication generations reject stale in-flight results.
- Website sessions use HttpOnly/SameSite cookies (Secure in production), JSON plus custom request headers and origin checks. CSP prevents inline/untrusted scripts and framing; feedback is rendered as text. Admin APIs require the server's role, not a UI flag.
- Feedback and launch UUIDs are persisted by the server; a changed body with the same UUID gives 409. Native feedback survives app restart outside cache, is scoped per account+origin and is retried without creating a new record. Launch events and distinct launched users are different metrics.
- Auth uses scrypt with per-account random salts. Request bodies, response bytes and rate-limit memory are bounded. Local rate limits are not claimed as a production edge defense. Indexed timestamp queries bound recent-admin-record retrieval; UI lists the 200-record limit.

Remaining public-launch dependencies:

Verified identity/email ownership and recovery, production registration policy, legal/privacy copy, HTTPS deployment, managed backups and restore exercises, monitoring, shared rate limits for a scaled deployment, real merchant integration and signed webhook settlement. Test registration is not a defense against creating another email identity. A locally copied client can be reverse-engineered; valuable hosted operations must remain server-enforced. This code makes no claim of absolute anti-copy protection.

No Alibaba Cloud resource was bought or published; no real payment occurred. Browser evidence contains synthetic `.test` identities only. The Node preview and Swift fixture database directories are isolated from the user's projects and credentials.
