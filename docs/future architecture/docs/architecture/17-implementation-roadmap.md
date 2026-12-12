# 17. Дорожная карта реализации

[Реализация и проверка P0, 12.12.2026](P0-verification.md). Результаты исходного аудита архива сохранены отдельно от проверки рабочих деревьев.

## Решение и требования

Дорожная карта состоит из 24 инженерных задач, разбитых на P0–P3. Каждая задача должна быть отдельным проверяемым PR с указанными зависимостями, критериями готовности и тестами. P0 — правовая проверка, эталонное поведение текущего движка, извлечение runtime, миграции и FFI. P1 — локальный iOS, аккаунты, импорт и cloud sync. P2 — серверные ranked-сессии, ledger, комнаты и безопасный realtime. P3 — необязательные улучшения, включая E2EE и сезоны.

AI coding agent получает узкую задачу, список актуальных файлов и инвариантов, допустимые изменения и стратегию отката. Не объединять глубокий рефакторинг с выпуском социальной функции и не развёртывать инфраструктуру автоматически.

## Детальная техническая спецификация

Each item is an independently reviewable PR; coding agent must read relevant files, keep scope, tests, migration rollback, no production deploy. Dependencies explicit; tasks may parallelize after contracts. P0 mandatory before distributing iOS; P1 personal product; P2 multiuser; P3 optional.

| ID | Priority / task / files | Depends | Definition of done |
|---|---|---|---|
| A01 | P0 legal gate: COPYRIGHT/LICENSE/dependency SBOM, contributor rights | — | written legal distribution decision; approved licenses |
| A02 | P0 run existing Rust/Swift/native scripts CI, record fixtures and baseline | — | actual green tests and golden snapshots |
| A03 | P0 `ascend-runtime`: extract Engine and command dispatcher from bridge; Clock interface | A02 | same JSONL output, behavior, fixture data |
| A04 | P0 `ascend-storage` numbered migrations + backup/recovery | A02 | v1 migration crash tests; no data loss |
| A05 | P0 typed local commands/receipts, replace toggle with explicit state | A03,A04 | retry mismatch detected; legacy adapter parity |
| A06 | P0 `ascend-ffi` XCFramework + Swift EngineClient | A03,A05 | Xcode simulator/device link, stress tests, no UI blocking |
| A07 | P0 privacy/entitlement inventory, Info.plist, license gate | A01,A06 | signed test build, manifest scan |
| A08 | P1 iOS navigation + local skills/quests/journal/analytics | A06 | native UX accessibility, offline parity |
| A09 | P1 iOS timer + ActivityKit + notifications | A05,A06 | kill/lock/reopen, stale activity, permission denied |
| A10 | P1 Rust server skeleton, Compose, SQL migrations, observability | A01 | integration CI; no public database, health checks |
| A11 | P1 IdP exchange/refresh, devices, logout/delete/export | A10 | auth replay, ACL, revoked devices tested |
| A12 | P1 personal schema and sync server operation registry | A10,A11 | CAS/graph/receipt, no rank write path |
| A13 | P1 local outbox/pull/snapshot + conflict UI Mac/iOS | A04,A05,A12 | two-device randomized tests, recover after crash |
| A14 | P1 legacy import preview/commit | A12,A13 | exact preserved personal XP, idempotent, rank zero |
| A15 | P1 AI/Speech iOS adaptation (optional release flag) | A07,A08 | provider terms reviewed, no external context by default |
| A16 | P2 ranked session state machine, nonce/lease, daily quota | A10,A11 | state/concurrency property tests, foreground fallback |
| A17 | P2 ledger/projector/corrections, rank score UI | A16 | duplicate finish race, corrections, no client XP |
| A18 | P2 room ACL, invites, owner lifecycle, moderation | A11,A16 | role/ban/kick tests, reporting/blocking |
| A19 | P2 WS replay/presence/APNs | A18 | no unauthorized event after kick, restart recovery |
| A20 | P2 global/room weekly leaderboard, opt-in and neighbors | A17,A18 | rank ties, projection reconcile, private room ACL |
| A21 | P2 production SLO, backup drill, load/security review | A13,A19,A20 | evidence of RPO/RTO, stress, rollback |
| A22 | P3 E2EE journal, optional sync of AI history | A13 | crypto design review/recovery test, opt-in |
| A23 | P3 Screen Time extensions, optional local presence | A07,A09 | entitlement approved; battery/privacy device tests |
| A24 | P3 teams/friends/seasons and scale cache | A20,A21 | ADR, measurements, no new independent XP balance |

Agent task template: objective → current source files → contracts/invariants (16) → allowed changes → migration and fallback → tests with exact evidence → review questions. Do not mix refactor and feature rollout. First deliver A01–A03, not ranked feature. Branch/PR per task; acceptance owner approves product thresholds, security policy and license changes. Revisit ADR after real measurements, not assumed user count.
