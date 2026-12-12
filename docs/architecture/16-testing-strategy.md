# Тестирование и инварианты

## Инварианты

- Один `(user_id, operation_id, request_hash)` даёт один результат.
- `xp_ledger` положительный грант имеет один источник и не превышает лимит сезона.
- Клиент не может записать ledger, rank, server start или server finish произвольным числом.
- У пользователя не более одной active ranked session.
- `room_events` имеют непрерывный порядок внутри восстановимого диапазона.
- Принятый sync change применён локально ровно один раз.
- Удалённый объект не воскресает старым create после compaction.
- Личная запись не исчезает из-за offline или rejected cloud operation.
- Ledger и leaderboard projection воспроизводимы по `rule_version`.

| Слой | Проверки |
|---|---|
| Core | unit, property tests для XP и уровня, proptest для DAG и часовых поясов |
| Storage | migration v1→v2, WAL crash simulation, import size/JSON limits, concurrent revision conflict |
| Protocol | JSON Schema, contract fixtures старого клиента, unknown optional fields, error mapping |
| Server | integration с PostgreSQL, transaction race, idempotency/replay, ACL/BOLA, rate limits |
| Sync | двух устройств, delete/update offline, long outage, cursor watermark, corrupt staging |
| Rooms | join/kick/transfer race, reconnect replay, stale membership, 50/500 client load |
| Security | dependency audit, fuzz body/CBOR/JSON, token rotation, refresh reuse, App Attest fallback |
| Apple | Swift/Rust ABI, XCFramework device/sim, UI iPhone/iPad, background/lock/thermal, notifications, accessibility |
| E2E | registration, local link, ranked session, room reconnect, export/delete, rollback |

Chaos ограничить отключением PostgreSQL, сетевой задержкой, WS restart и kill во время transaction commit. Property tests не доказывают качество реальной работы. Physical-device checks и App Store review остаются release gates. Текущая базовая проверка — Rust 25+79+8+15 тестов и integration group, запуск подтверждён в аудите.
