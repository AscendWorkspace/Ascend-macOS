# 05. Архитектура backend

## Решение и требования

Выбираем модульный монолит на Rust/Axum с PostgreSQL. Отдельный режим worker обрабатывает transactional outbox: уведомления, пересчёт производных представлений и фоновые задачи. В первой версии нет распределённых транзакций, микросервисов и Redis. SQLite остаётся клиентской БД. Managed PostgreSQL и OIDC уменьшают операционные обязанности небольшой команды. Клиенты обращаются к типизированным HTTP-командам; полномочия определяются токеном, а не содержимым запроса.

Границы модулей, таблиц и транзакций приведены ниже. При обращении сразу к комнате и пользователю порядок блокировок фиксирован: комната → пользовательские guard rows → сессия → дневная квота → журнал → проекция/outbox. Сетевые запросы внутри транзакции запрещены.

## Детальная техническая спецификация

Axum + Tokio + tower-http + SQLx/PostgreSQL + serde + tracing/OpenTelemetry; pin versions after MSRV/license checks. Axum fits Rust typed commands and ecosystem; Actix Web viable, no measurable reason to switch; Go/TypeScript would ease hiring but add shared-rules mapping. SQLite server is cheap for private alpha, but one writer and HA/ranking/concurrent room transactions argue PostgreSQL from first multi-user release. Supabase can supply managed Postgres/Auth/Storage; Firebase realtime and offline SDK useful but relational invariants/ledger/graph harder; CloudKit good Apple-centric private sync but not ideal for portable server-ranked authority. Managed identity + managed DB + own Rust API is default; never expose privileged service-role key or direct ranked writes from clients. See costs.

Modular monolith, one deployable service + worker mode of same binary; SQL transactional outbox avoids distributed transaction. Modules own tables and write entrypoints; cross-module calls through use cases, no network hops. Single Postgres region EU. REST HTTP for commands/queries, WS read-only subscriptions/control messages. No Kafka/Redis until metrics show need; Redis later ephemeral presence/cache, not durable authority.

| Module | Inputs / outputs | Owns; transaction and ACL | Scaling |
|---|---|---|---|
| Identity | verified IdP assertion → auth session | users, identities, auth_sessions; issuer/sub unique, token rotation under row lock | managed IdP, cache JWKS |
| Accounts/Profiles | actor, profile patch → rev | profiles, devices, privacy flags; owner only, public projection separate | user partition |
| Personal/Skills/Quests | typed sync ops → accepted/rejected | skills, edges, quests (including daily), deps, plans, personal history; user lock, DAG validation | partition by user |
| Synchronization | device, cursor, ops → receipts/changes | sync_state, receipts, changes; same tx as mutation; owner scope | cursor retention/partition |
| Sessions | online command → lifecycle status | ranked_sessions, segments, per-user state; server clock, single active lock | transaction by user |
| Progression/Leaderboards | verified interval → ledger + projections | rank_daily, xp_ledger, leaderboard entries; no user-supplied scores | partitions/worker/read cache |
| Rooms | actor, room action → event | rooms, members, invites, room_sessions, participants; room lock/ACL | room affinity |
| Presence | WS authenticated connection → TTL status | in-memory by user/device/room; no durable proof | Redis TTL + fanout after multi-node |
| Anti-Abuse | validated command/event → decision | quotas, moderation flags, risk events; no bypass of ledger | async anomaly worker |
| Notifications | outbox event → APNs dispatch | device tokens, dispatch attempts; sensitive content minimized | independent worker, retry |
| Moderation/Admin | scoped admin actor → review action | reports, blocks, moderation actions, audit; MFA, least privilege | restricted admin API |
| AI Gateway (P3 optional) | opted-in context → model output | quota, provider credentials server-side only; no ranked command | separate if cost/security needs |

Transactions: lock order when both domains touched = room row → sorted user guard rows → session rows → daily counters → ledger → projection/outbox; no HTTP/APNs/AI inside DB tx. Personal user lock does not acquire room lock. Ranked finish outside room uses only user guard; room removal uses room+user lock. Account deletion marks account disabling under user lock, then asynchronous room cleanup in prescribed order. Every query checks account active + membership/visibility; public endpoint uses dedicated projection. SQL bind parameters, DTO deny unknown fields for write commands and limits; API never executes arbitrary SQL or local JSON command enum. Migration role distinct from application role, deny ranked ledger UPDATE/DELETE except audited maintenance/legal deletion path; private API schema inaccessible to browser. Use row-level policies as defense in depth, not sole permission layer.

Service split criteria: realtime multi-node after connection/memory/availability limits; leaderboard projection worker after query CPU; AI gateway for separate cost/secret isolation. No microservices before sustained resource contention and operational ownership.
