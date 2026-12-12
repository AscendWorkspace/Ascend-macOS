# Implementation Roadmap

## P0 — основание

1. Зафиксировать audit fixtures и legacy migration matrix. Готово при воспроизведении текущего JSON и зелёном `cargo test --locked --workspace`.
2. Вынести `ascend-runtime` из `ascend-bridge/src/main.rs`, внедрить Clock, UUID source, error envelope. Готово при сохранении всех bridge tests.
3. Добавить `ascend-protocol` с `/v1` schemas, canonical hash и error codes.
4. Реализовать SQLite outbox и `sync_state` как одну transaction с локальной mutation.
5. Создать Axum modular monolith, PG migrations, health/readiness, structured logs and backup restore job.

## P1 — iOS и аккаунт

6. Собрать Rust XCFramework и iOS app shell. Показать local Today, Skills, Quests, Session, Journal.
7. Перенести notification, Keychain and App Group adapters. Оставить camera, app monitoring and desktop orb вне MVP.
8. Реализовать Sign in with Apple, device/session rotation, account link preview and export/delete.
9. Реализовать snapshot, OCC operations, cursors, tombstones, conflict UI and retries.
10. Реализовать server focus session and ranked ledger. Запустить weekly leaderboard только после tamper/race E2E.

## P2 — комнаты и эксплуатация

11. Добавить rooms, membership roles, invites, HTTP transitions and WS replay.
12. Добавить presence TTL, reconnect, APNs invites, moderation and appeals.
13. Добавить projection generation, top/me/around queries, retention jobs, dashboards and restore rehearsal.
14. Провести 10k load, accessibility, privacy manifest, App Attest distribution request and TestFlight review.

## P3 — отложенные расширения

15. Friends and team scopes, seasons beyond weekly, richer moderation.
16. Optional encrypted diary sync, AI Gateway quotas, widgets and Live Activity improvements.
17. Redis/realtime split, read replicas or partitioning only after threshold evidence.

Для coding agent каждая задача должна иметь входные fixtures, список изменяемых каталогов, migration id, negative tests, acceptance command и rollback note. Параллельные работы допускаются только после появления protocol fixtures. Сначала реализовать чтение нового API и feature flag, затем запись. Не совмещать transport extraction и product feature в одном PR.
