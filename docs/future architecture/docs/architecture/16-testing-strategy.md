# 16. Стратегия тестирования

## Решение и требования

Главные проверяемые инварианты: один пользователь не имеет двух активных рейтинговых сессий, один источник не начисляет очки дважды, рейтинг равен разрешённой сумме журнала, дневная квота не превышена, а локальные операции и outbox сохраняются атомарно. Удалённая сущность не восстанавливается устаревшей операцией; пользователь не получает данные приватной комнаты после отзыва доступа.

Проверки включают property-based tests доменной логики, конкурентные транзакции на реальном PostgreSQL, моделирование двух устройств с потерей связи, fuzzing импортов и протоколов, тесты Swift/Rust FFI, UI на устройстве, load/soak и ограниченные chaos-тесты. Существующие проверки репозитория не запускались: отсутствуют Cargo/rustup и Xcode. Наличие тестовых файлов не считается успешным прохождением.

## Детальная техническая спецификация

Invariants (property/model tests): (I1) ranked score derives only from server ledger; (I2) one active ranked session/user; (I3) segments nonoverlap and within server deadline; (I4) award unique per session/day/kind, daily cap ≤120000 milli, reversals never exceed award; (I5) projection=sum eligible ledger; (I6) all personal FKs same owner, DAG acyclic; (I7) local write+outbox atomic and cursor applied with changes; (I8) duplicate op same hash gives same result, divergent payload rejected; (I9) deleted entity not resurrected by stale op; (I10) room owner active member or room archived, unauthorized user sees no private events; (I11) no secrets/camera/diary in telemetry; (I12) migration preserves counts, IDs, personal XP and history, rank zero.

| Layer | Tests / oracle |
|---|---|
| Core | existing xp/scenarios/daily quest tests + proptest random partitions/levels/DAG edits, integer boundaries, day rollover |
| Storage | SQLite v1 fixtures, disk full, CAS two writers, crash between mutation/outbox/ack, corrupt input, backup restore, import limit, idempotent reimport |
| FFI | Rust/Swift DTO golden, invalid bytes/UTF-8, concurrent open/close, cancellation/timeout after commit, memory and thread sanitizer on supported targets |
| Server integration | real Postgres in Compose; same idempotency key and 100 parallel distinct finish keys, two devices start simultaneously, race renew vs finish, quota across UTC midnight, rollback before ledger/receipt, projection rebuild |
| Sync | deterministic two-device model randomized partitions, delayed/duplicate/reordered requests, concurrent delete/update, expired cursor snapshot, partial batch, graph cycles, stale client, revocation after outbox |
| Auth/security | invalid issuer/aud/signature/nonce, refresh replay & retry race, cross-user IDs, mass assignment, revoked WS, invite brute force, body limits, no private logs |
| Rooms | owner disconnect/leave, role change during subscription, kick/join race, room delete while active, server restart, replay gap, slow socket backpressure, double-device takeover |
| iOS UI | XCTest UI and real device: launch/offline, lock/unlock, process kill, clock/timezone shift, notifications denied, Live Activity disabled/stale, dynamic type, VoiceOver, Reduce Motion, low memory/thermal |
| macOS | preserve existing scripts native/tests; golden IPC, strict presence leases, focus rules, import/export, AI proposals, menu bar/orb, backup |
| Fuzz | cargo-fuzz for protocol parser, import JSON/CSV, AI plan, sync DTO; bounded memory/size, no panic escaping FFI |
| Load | k6/Locust or custom WS: 20/200/2000 RPS, 125/1250/12500 WS, soak 4h, measure p95/p99, DB locks, queue, bytes/socket; chaos kill app/DB failover/network loss in staging |

CI phases: lint/format/security scan every PR; unit+integration contract every PR; Xcode device/sim on release, manual entitlement/physical hardware test; nightly migration and property tests; pre-P2 load and security review. No production deployment until all P0/P1 acceptance met. Independent negative tests deliberately send user_id/XP/seconds to ranked write, expect unknown field error or no influence; tamper local fixtures and verify rank unchanged. No real user data in test fixtures. Test evidence record commit, toolchain, logs and benchmark parameters. Current environment no Cargo/rustup/Xcode, therefore no test results asserted.
