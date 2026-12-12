# 10. Античит и безопасность

## Решение и требования

Недоверенное клиентское устройство никогда не задаёт длительность рейтинговой сессии, XP, дату начисления или роль. Сервер открывает сессию, выдаёт ограниченную по времени lease, принимает обновления от управляющего устройства и вычисляет подтверждённые интервалы по собственным часам. При истечении lease пробел не засчитывается. Сервер допускает только одну активную рейтинговую сессию пользователя; завершение, квота, запись в журнал и производный рейтинг изменяются в одной транзакции.

На iOS блокировка экрана или завершение процесса лишают возможности гарантировать heartbeat. Поэтому строгий ranked-режим работает в активном приложении, а обычная личная сессия может продолжаться по timestamp. App Attest усиливает проверку легитимности приложения, но не доказывает фактическое обучение; бот с настоящим устройством остаётся возможным. Камера, микрофон и наблюдение за приложениями не используются как серверное доказательство.

## Детальная техническая спецификация

Assume every client is controlled by user, code public, device clock/database/FFI/HTTP editable. Asset boundaries: personal data/confidentiality, ranked integrity, account tokens, room membership, service availability, moderation audit. Client TLS authenticates server, not correctness of client telemetry. Server owns ranked state, validates permissions, idempotency and time. No client XP upload path into ranked tables.

```mermaid
flowchart LR
 subgraph U[Untrusted zone]
  C[App / modified app]
  L[(Local DB)]
  C <--> L
  A[AI / device reports]
 end
 C -->|TLS / auth / typed commands| G[API trust boundary]
 A --> C
 subgraph S[Trusted service]
  G --> V[ACL + validation + quotas]
  V --> P[Personal tables]
  V --> R[Ranked state machine]
  R --> Ledger[(Rank ledger)]
  Ledger --> Board[Public projection]
 end
```

## Ranked session protocol v1

Deliberate decision: foreground online verification, not continuous background verification. Support all platforms equally with explicit personal fallback. Room countdown can run locked; ranking stops accumulating during lost lease. Rank UX must clearly explain this; if product wants locked-screen ranked, new ADR and weaker evidence policy, never silent retroactive credit.

- Start authenticated device + idempotency key + duration (300..7200), server selects start/end/time, `state=running`, `lease_until=min(now+75s,deadline)`, `last_observed_at=now`, `confirmed_seconds=0`, `version=1`, random nonce/lease generation. Lock user guard, expire abandoned active state, unique partial index one active session (running/paused). User-provided desired room checked membership/shared deadline. Quotas start ≤10/hr, ≤20/day initial, not punitive permanent bans.
- Renew only in foreground approximately every 25s, authenticated controlling device, expected lease generation and version, fresh server challenge or single-use nonce, sequence, same idempotency key for retries. Server receipt time `t`, if t within lease and before deadline, append interval `[last_observed_at, min(t,deadline)]` once, rotate nonce and update last timestamp/lease; no client wall clock/seconds. If lease expired, do not credit gap or unconfirmed tail; set paused, explicit resume starts new segment (same owner lock, max deadline unchanged). To prevent lease extensions by delayed duplicate, receipt returns original response, no state transition. Heartbeat doesn't prove person is working; only connectivity. To reduce bot farming use caps, rate limits, anomaly review, App Attest optional signal.
- Pause/finish before expiry may confirm interval to server time bounded by lease/deadline; after expiry only prior confirmed intervals. Stop at deadline; if no final observation after last renew, only recorded segments count. Reconciler finalizes expired deadline/abandoned sessions using same locking/receipt and no additional credit; paused sessions hold exclusive slot until cancel/finish/deadline. Finish or cancel idempotent terminal transitions; no overlapping segments; duplicate request after process restart returns persisted result. A different idempotency key for same terminal finish reads existing canonical result, never second award. Explicit takeover changes controlling device under user lock, invalidates old nonce, credits no missing gap. Server clock uses DB clock after lock; monotonic ordering `max(last_observed_at,now)` only for comparisons, backwards/large skew closes verification and logs; NTP monitoring. User time ignored. Client may ask personal save of remaining time independently.
- Finish tx: lock room first if shared action requires it, then user guard then session; verify current membership/eligibility if needed; calculate segments from DB, split day, min threshold; `INSERT` ledger unique `(session_id,utc_day,award_kind)` with deterministic key, update quota and leaderboard in same tx, store receipt/outbox. `ON CONFLICT` never blindly add quota or points: first lock and read terminal status/receipt; only newly inserted awards affect projection. No awards on cancellation unless explicit partial-finish command. Room kick closes with policy partial finish using prior confirmed intervals; no future credit; audit. Ledger correction transaction validates moderator permission, reverses <= remaining award, updates projection, not quota. User sees reason and appeal channel.

### Offline tampering case

Attacker modifies SQLite skill XP, character XP, session seconds and JSON; structural `GameState::validate` may still pass. Sync personal schema accepts only personal content, marks legacy/local provenance, or rejects invalid data, but cannot call Ranked use case. Ranked start ID/lease/segments exist only server-side; fake session ID has no server row; past timestamp ignored; finish cannot create missing ranked session; repeated op id bound hash and session terminal unique; account lock avoids double device start. Thus local history cannot enter public leaderboard. Even genuine App Attest cannot prove real-world work. A bot with valid device can maintain an online session; rate caps, anomaly signals and moderation bound impact, do not eliminate.

## Threat matrix

| Threat | Control | Residual risk |
|---|---|---|
| IDOR/BOLA, role spoof | actor from token, scoped FK, ACL on every room/sync/query, negative tests | implementation bug |
| Replay/duplicate finish | durable op hash/receipt, unique ledger, row locks, nonce/seq | compromised valid account |
| Clock tamper/overlap | DB UTC timestamps, single active partial index, nonoverlap segments | server time drift |
| Bot/Sybil farming | rate caps, opt-in, anomaly patterns, email/IdP abuse monitoring, optional App Attest | authentic unattended device, multiple accounts |
| Token theft | Keychain, short access, hashed rotating refresh, family revoke, reauth for sensitive actions | unlocked stolen device |
| SQL injection/mass assignment | prepared SQLx queries, typed allowlist, no generic patch for authority | parser bugs |
| Malicious uploads | size/type/decompression limits, image reencode, object storage quarantine, no executable code | content abuse |
| DDoS/WS flood | edge and per-user/IP/device limits, bounded queues, timeouts, admission, 429 | distributed abuse |
| Prompt injection | treat AI output untrusted, user confirmation, domain validation, no ranked access | personal wrong suggestions |
| Admin abuse | separate scoped roles/MFA, dual approval for bulk reversals, append audit, least privilege | insider risk |
| Supply chain | lockfile, pinned CI actions, SBOM, cargo audit/deny, signed artifacts, update policy | unknown CVEs |
| Privacy leaks | no raw sensors/server logs, E2EE option, TLS/encrypted backups, retention/deletion | endpoint compromise |

App Attest: generate per user/device key, server one-time challenge, verify attestation chain/app id/environment, store public key/counter, assertion binds method/path/body digest+nonce; reject replay (serialize per key), gradually roll out. Check isSupported, support outage/reinstallation, do not treat unsupported Mac as cheat; additional risk signal not hard universal gate. DeviceCheck coarse abuse signal only; not cross-platform identity or proof. Official [App Attest](https://developer.apple.com/documentation/DeviceCheck/establishing-your-app-s-integrity), [validation](https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server?language=objc). Protect account/device registration with rate limits, CAPTCHA only where necessary. No camera-based anti-cheat upload. OWASP API Security Top 10 and MASVS as checklist: https://api-security.owasp.org/ and https://mas.owasp.org/MASVS/.
