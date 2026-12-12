# 06. Проектирование базы данных

## Решение и требования

PostgreSQL является источником истины для аккаунтов, принятого облачного состояния, комнат и рейтингов. Личные сущности имеют составные ключи с user_id, предотвращающие случайные ссылки на чужие записи. Рейтинговые сессии, интервалы и журнал очков отделены от личных сессий. Схема включает уникальный индекс одной активной ranked-сессии на пользователя, уникальность начислений и ограничения квоты.

Все новые таблицы и индексы описаны в приложении `contracts/schema.sql`. Часть сложных инвариантов (ацикличность графа, корректность роли владельца, непересечение интервалов, предел корректировки XP) обеспечивается транзакциями и проверками приложения, а не только DDL. SQL — проектный пример; выполнить миграции и интеграционные тесты на PostgreSQL до разработки клиента.

## Детальная техническая спецификация

All UUIDs server-scoped (personal entity UUID may originate client, user composite key prevents collision); server UTC timestamptz; integer seconds/milli-points; JSONB only bounded, validated fields/legacy personal documents. Row version bigint nonnegative; timestamps updated server-side. Personal aggregates and ranked state separated. SQL prototype in [contracts/schema.sql](contracts/schema.sql), illustrative and not applied to production. Full DDL implementation must add data retention jobs, migration tests, RLS or ACL tests; no claim it has been run.

```mermaid
erDiagram
 USERS ||--|| PROFILES : owns
 USERS ||--o{ IDENTITIES : links
 USERS ||--o{ DEVICES : registers
 DEVICES ||--o{ AUTH_SESSIONS : authenticates
 USERS ||--o{ SKILLS : owns
 SKILLS ||--o{ SKILL_EDGES : source
 SKILLS ||--o{ QUESTS : owns
 QUESTS ||--o{ QUEST_DEPENDENCIES : source
 QUESTS ||--o{ PERSONAL_SESSIONS : records
 USERS ||--o{ PERSONAL_DOCS : owns
 USERS ||--o{ SYNC_RECEIPTS : owns
 USERS ||--o{ SYNC_CHANGES : owns
 USERS ||--|| USER_GUARDS : serializes
 USERS ||--o{ RANKED_SESSIONS : starts
 RANKED_SESSIONS ||--o{ RANKED_SEGMENTS : includes
 RANKED_SESSIONS ||--o{ XP_LEDGER : grants
 USERS ||--o{ RANK_DAILY : totals
 USERS ||--o{ LEADERBOARD_ENTRIES : ranks
 ROOMS ||--o{ ROOM_MEMBERS : contains
 USERS ||--o{ ROOM_MEMBERS : joins
 ROOMS ||--o{ ROOM_INVITATIONS : invites
 ROOMS ||--o{ ROOM_SESSIONS : schedules
 ROOM_SESSIONS ||--o{ ROOM_PARTICIPANTS : contains
 RANKED_SESSIONS ||--o| ROOM_PARTICIPANTS : links
 ROOMS ||--o{ ROOM_EVENTS : emits
 USERS ||--o{ MODERATION_ACTIONS : subject
```

## Data dictionary / constraints

See SQL for types, unique/PK/FK/check/index details. `user_id` is owner; write authority for ranked tables always server. Deletion generally cascade private user data after deletion workflow, room ownership transferred or room archived first; ledger erase/pseudonymize only under legal procedure, not an ordinary delete command. Sync tombstones retained 90 days (proposal); old cursors reset. No cross-user FK to private content.

| Table | Purpose and fields | Ownership / transaction |
|---|---|---|
| users, identities, profiles | user id/status/created, provider issuer+subject, public display/opt-in/rev | identity, profile patch; public only opt-in |
| devices, auth_sessions | device platform/last_seen/revoked, token hash/family/expires | per device, revoke cascades sessions; no raw refresh |
| user_guards | user_id, sync_rev; serialize graph/sync/rank | lock within write transaction |
| skills, skill_edges | title/domain, rev/deleted, prerequisite | composite user key, no self-edge; DAG checked under guard |
| quests, quest_dependencies | skill, title/status/kind, validated fields, rev, edges | same user FK; preserve historical link, logical deletion |
| personal_sessions | session ID, quest, seconds/day/legacy XP and provenance | append-only except explicit correction/removal per personal policy, never ranked source |
| personal_docs | daily plans, weekly targets, checkins, settings, optional encrypted journal, opaque validated payload | per kind schema/version and CAS; no plaintext diary default |
| sync_receipts, sync_changes | op id/hash/result/rev, ordered change seq and ordinal | durable dedup; data mutations and sequence allocation same tx |
| ranked_sessions, ranked_segments | owner, device, state, planned duration, server time, lease, confirmed seconds; interval rows | one active per user; segment only server interval; room association via participant |
| rank_daily, xp_ledger | UTC day quota, session/version/delta/award type/reversal | finish under user lock; unique source; signed corrections referencing award |
| leaderboard_entries | scope, period, score, user, timestamp | derived; deterministic index, opt-out filter |
| rooms, room_members, room_invitations | visibility/status/owner/revision; member role, ban/leave status; hashed invite+expiry+uses | ACL; exactly one owner by room pointer and active membership transaction |
| room_sessions, room_participants | room/session deadline/status, member user and optional ranked session | room lock + user lock; no overlap, join cutoff |
| room_events | room seq, event type and payload | durable ordered replay; no ephemeral heartbeat persistence |
| blocks, reports, moderation_actions, audit_logs | reporter/subject, state, reason, actor/admin/action metadata | moderation only; retention limits; no journal content |
| outbox | topic/id/body/attempts/next_at | inserted with transaction; worker claims SKIP LOCKED, at-least-once |

No separate achievements table in MVP: derived personal achievements; future server-verified achievements new ledger projection. No seasons table until P3; UTC ISO week and global scope initially. Daily quest completions use the existing unique logical key `(user, quest, local_day)` in personal_sessions. Sync cursor on client; server device acknowledgement is advisory, never auth. Room stats projected from eligible sessions only, not client personal XP.

Isolation READ COMMITTED + explicit guard locks and unique constraints; deadlock retries only same idempotency key with bounded jitter. PostgreSQL sequences alone don't ensure commit ordering: allocate `sync_rev` under user guard and insert change ordinals within same tx; room rev similarly. Snapshot transaction REPEATABLE READ captures high-watermark and rows; do not hold transaction across HTTP pages: materialized snapshot export (short TTL, encrypted) or bounded small snapshot. Cursor `(rev,ordinal)` with opaque server-bound token; ensure paginated boundary cannot skip multiple changes in same tx.

### Дополнительные служебные таблицы SQL

`ranked_command_receipts` — отдельная область дедупликации рейтинговых команд (user/op/device/hash/result); `device_attestations` — привязанные к устройству public key, counter и revoke state; `device_push_tokens` — шифрованные push/activity tokens, удаляются при logout/revoke; `snapshot_manifests` — временные снимки, watermark, digest, expiry, доступ только владельцу; `imports/import_chunks` — staging и квитанции импорта по уникальному batch id и хешу. Истечение снимка удаляет также объект; логический delete комнаты допускает owner_id=NULL только вне active state. После юридически необходимого удаления пользователя соблюдать порядок FK и удаления связанных объектов; до release протестировать полный deletion workflow.
