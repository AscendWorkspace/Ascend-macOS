# Миграция без потери профилей

Каждый этап — отдельный PR и rollback через предыдущую версию приложения или снимок базы.

| Приоритет | Этап и готовность | Компоненты, риск и откат |
|---|---|---|
| P0 | Зафиксировать fixtures старых JSON, schema version и инварианты. Пройти Rust и integration CI | core, storage, bridge. Риск незамеченного legacy поля. Откат не меняет runtime |
| P0 | Runtime извлечён из bridge, использует Clock, LocalEngine и отдельный приватный workspace. Действующий macOS процесс работает через JSONL adapter; новый envelope и FFI остаются следующими этапами | ascend-runtime, bridge, EngineProcess. Строковый JSON сохраняется. Откат — старый bridge |
| P0 | Добавить SQLite v2 `cloud_base`, `outbox`, `sync_state`, экспорт статуса pending. Миграция транзакционная, v1 backup сохраняется | storage. Риск WAL/partial migration. Открывать v2 только после backup и migration test |
| P0 | Создать `ascend-protocol`, контрактные fixtures и server skeleton с health/readiness | protocol, server, Compose. Платежи и production не требуются |
| P1 | XCFramework для device/simulator и iOS shell. Реализовать Сегодня, Skills, Quests, Session, Journal local-only | ffi, apps/ios. macOS остаётся рабочим. Отдельный archive на физическом устройстве |
| P1 | Sign in with Apple, device sessions, account link preview и server personal sync | identity, sync, PG. Импорт прежнего XP помечен self_reported, не ranked |
| P1 | Серверные focus sessions, receipt/ledger, opt-in weekly leaderboard. Два устройства и offline tamper tests зелёные | sessions, progression, ranking. Любой race блокирует rollout рейтинга |
| P2 | Rooms persistence, HTTP commands, WS replay and presence TTL. 50-user load test | rooms, realtime, APNs. Чат и voice не входят |
| P2 | Moderation, appeals, App Attest/DeviceCheck signals, deletion/export and privacy review | moderation, identity, iOS entitlements. Unsupported attestation понижает trust signal |
| P3 | seasons, friends/teams, optional E2EE diary, AI Gateway, Redis or realtime split after telemetry | будущие extensions. ADR пересматривается только при фактическом спросе |

Миграция XP сохраняет `character_xp_milli`, skill XP, sessions и explanations как личную историю. Сервер импортирует digest и provenance `local_import`, не создаёт `xp_ledger` и не начисляет прошлые ranked points. Пользователь видит дату начала ranked участия и разницу с личным уровнем. Ошибка импорта откатывается к локальной копии и не удаляет исходные UUID.

Критерии готовности каждого этапа — fixtures, migration test, restart/retry test, measurable p95, rollback rehearsal и документированный ручной сценарий. Нельзя включать следующий feature flag без завершённого предыдущего набора.
