# 15. Миграция существующего приложения

## Решение и требования

Переход выполняется последовательными изменениями, не переписыванием приложения. Вначале сохраняем поведение текущего IPC и тестовые эталоны, выделяем runtime и добавляем версионные миграции SQLite. Затем подключаем FFI и iOS, создаём backend, аккаунты и синхронизацию, после чего — ranked-сессии, комнаты и рейтинги. macOS остаётся рабочей на всех этапах.

Перед миграцией сохраняется согласованный backup SQLite, проверяются UUID, количество сущностей и суммы XP. Исторический прогресс импортируется как `legacy_personal` без начисления рейтинговых очков. Ошибки импорта не приводят к перезаписи исходной базы; повторная отправка пакета безопасна. Откат схемы после новых записей требует отдельного восстановления/экспорта, а не запуска старого бинарника на новой БД.

## Детальная техническая спецификация

| Phase | Change / dependencies | Acceptance and rollback |
|---|---|---|
| M0 baseline | Record archive SHA, CI characterization; legal approval GPL/App Store; inventory dependency licenses/API contracts; no source behavior change | Existing fixture and smoke tests pass, legal path documented; stop if blocked |
| M1 runtime extraction | Extract Engine into independent `ascend-engine` workspace; use `LocalEngine` bounded owner thread and portable JSONL bridge; inject Clock; pin engine commit in macOS release manifest; separate product and engine identity, preserve profile path | Golden parity for XP/quests/daily recurrence/strict/import/AI, no data change; old binary drop-in rollback |
| M2 SQLite v2 | Add numbered migrations, local op receipts, outbox, per-entity rev/namespace, explicit pause/resume; transactional backup and v1 fixture, preserve UUIDs | v1→v2 counts/rewards/history byte-equivalent semantically; kill at every migration step; v1 binary only with original backup, do not reopen v2 using old code |
| M3 FFI | New `ascend-ffi`, `EngineClient`, `LocalEngineAdapter`, build-xcframework script; typed errors, JSON transition | Device/simulator link & lifecycle, same commands/results, no deadlock/leak; feature flag mac IPC remains |
| M4 iOS local | `apps/ios`, SwiftUI features, timer policies, ActivityKit, notifications, file import/export; optional AI/Speech behind flags | No login local flow; lock/kill/clock change tests; TestFlight after license gate; no cloud dependency |
| M5 backend + accounts | `ascend-server`, initial Postgres migrations, IdP, auth, privacy/export/delete | ACL/rotation/revocation tests; feature flags, additive schema rollback |
| M6 personal sync | `ascend-sync`, migration/import preview, snapshots, push/pull, client overlay; Mac + iPhone | lost response/conflicts/tombstones/expired cursor; original local backup retained, disable sync no data loss |
| M7 rank | server-only sessions, ledger, limits, UTC, correction/admin, private beta | concurrent finish stress, no overlap, local DB tamper cannot grant rank; kill-switch ranked grants, personal unaffected |
| M8 rooms | rooms/membership, WS replay, moderation/report/block, APNs | membership revocation, restart, duplicate actions, owner leave, background; disable rooms flag |
| M9 leaderboard | weekly global/room opt-in, projection reconcile | sums match ledger, rank tie, privacy, load; hide public board while preserve ledger |
| M10 future | friends/teams/seasons, optional E2EE, Screen Time, AI gateway as justified | separate ADR/metrics and feature gate |

Order allows Mac to remain usable; local iOS can be developed concurrently with backend after runtime contract stabilizes, cloud sync before rooms/rank public release. Early rank prototype may precede sync deployment but not production. Avoid moving `native/` directory until stable CI to keep diff reviewable. New code changes in future implementation only, not this audit.

## Existing data

Read `Repository::load` consistent snapshot, SQLite backup API (not copy active WAL file), verify `GameState::validate`, count each entity and sum milli-XP, hash manifest. Preserve session UUID/date/UTC offset/recorded reward/explanation, settings, goals, journal, AI history (local separate), recurring quest definitions and their session history. Mark source `legacy_personal` on import; no server ranked point grant. Staging import manifest with deterministic batch ID + chunk hash, verify duplicates by ID and payload; collision with divergent same ID becomes conflict, no silent overwrite. Cloud import may use staged tables and atomic finalize under user lock; large import split by consistent graph batches, visible progress and resume; final account pointer commit after validation. If user declines account, remain local. If restore backup, avoid double upload by original op IDs and import receipt; preserve original read-only backup and export for at least user-chosen retention. For migration failure rollback before data switch, after switch use forward repair or restore v1 with explicit warning that new writes must be exported/replayed. No destructive downgrade. UI message: «Ваш личный прогресс сохранён. Рейтинг начинается с новых онлайн-сессий; это одинаковое правило для всех».
