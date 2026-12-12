# 02. Целевая архитектура (TO-BE)

## Выбор модели

Оценка 1–5 (5 лучше), экспертная, не бенчмарк. Вес: доверие 3, offline 3, latency 2, cost 2, battery/traffic 1, сложность 2, versioning 2, sync 2, тесты 1, масштабирование 1, сопровождение 2.

| Критерий | A local + storage | B server only | C общий runtime | D разделённый runtime |
|---|---:|---:|---:|---:|
| Доверие и anti-cheat | 1 | 5 | 4 | 5 |
| Offline | 5 | 1 | 5 | 5 |
| Latency / UX | 5 | 2 | 5 | 5 |
| Стоимость сервера | 5 | 2 | 3 | 4 |
| Батарея/трафик | 4 | 2 | 4 | 4 |
| Начальная сложность | 4 | 3 | 3 | 3 |
| Versioning | 3 | 4 | 3 | 4 |
| Sync | 2 | 4 | 3 | 3 |
| Тестируемость | 3 | 4 | 4 | 4 |
| Масштабирование | 3 | 3 | 4 | 4 |
| Сопровождение | 3 | 3 | 3 | 4 |

A не может безопасно обслуживать рейтинг без добавления авторитетной логики. B разрушает local-first и привязывает таймер к доступности сервера. C сохраняет функциональность, но прямое использование GameState как серверного агрегата влечёт доверие локальным параметрам и загрузку истории целиком. D позволяет делить чистые вычисления, но не инфраструктуру и полномочия; цена — две модели сессии, явный mapping и контрактные тесты. Это гибрид на уровне продукта, не один универсальный runtime. Не переписывать всю локальную механику.

```mermaid
flowchart TB
 subgraph Clients[Недоверенные клиенты]
  Mac[macOS SwiftUI] --> IPC[IPC adapter]
  Phone[iOS SwiftUI] --> FFI[UniFFI adapter]
  IPC --> Runtime[Local runtime]
  FFI --> Runtime
  Runtime --> Core[Core / planner]
  Runtime --> SQLite[(Per-profile SQLite + outbox)]
  Mac --> Sync[Sync client]
  Phone --> Sync
 end
 Sync -->|HTTPS| API[Axum API]
 Mac -->|WSS| RT[Realtime]
 Phone -->|WSS| RT
 subgraph Trusted[Server boundary]
  API --> Auth[Identity and ACL]
  API --> Personal[Personal sync]
  API --> Rank[Ranked sessions and ledger]
  RT --> Rooms[Rooms / presence]
  Auth --> PG[(PostgreSQL)]
  Personal --> PG
  Rank --> PG
  Rooms --> PG
  PG --> Worker[Outbox worker]
  Worker --> LB[Leaderboard projections]
  Worker --> APNS[APNs]
 end
```

## Авторитетность

| Область | Истина | Кеш / производные | Не доверять |
|---|---|---|---|
| Личный профиль без аккаунта | SQLite | UI summary | не является публичным доказательством |
| Облачный личный профиль | серверная принятая ревизия + локальные pending overlays | SQLite, аналитика | клиентскому owner_id, rev, claimed score |
| Ranked session | PostgreSQL, server timestamps, state transitions | display deadline, status | duration, clock, difficulty, camera |
| Ranked points | append-only ledger с корректировками | aggregate rank, cached list | client score / history |
| Комнаты | PostgreSQL membership/room events | TTL presence, UI list | роль из запроса, local membership |
| Дневник/AI | локально по умолчанию | локальный поиск/summary | отправке без opt-in |

Домен: чистые правила/типы без SQL/HTTP; application: use cases, транзакции, Clock, identity context; infrastructure: SQLite/PostgreSQL/APNs; transport: JSONL/FFI/HTTP/WS; presentation: SwiftUI. Personal XP и ranked points не взаимозаменяемы. Ranked online session может завершиться как личная запись, но обратная связь никогда не повышает ranked.

## Репозиторий

Принято решение вынести общий Rust workspace в самостоятельный `ascend-engine` для использования macOS, будущим iOS-клиентом и другими платформами. `ascend-macOS` использует отдельный локальный checkout через `ASCEND_ENGINE_DIR` без submodule; точный commit фиксируется для релиза, версии продукта и движка независимы. Транзакционные и протокольные изменения требуют совместимых PR и контрактных тестов в обоих репозиториях. Не переносить GPL код в отдельный репозиторий с целью обхода лицензии. Целевое распределение компонентов (не всё реализовано; `ascend-core`, `ascend-planner`, `ascend-storage`, `ascend-runtime`, `ascend-bridge` уже вынесены в отдельный репозиторий; остальные пути ниже — проектируемые компоненты, а не указание на один физический монорепозиторий):

```text
Cargo.toml
crates/
  ascend-core/           # существующий personal domain
  ascend-planner/        # рекомендации/analytics
  ascend-storage/        # SQLite + numbered migrations
  ascend-runtime/        # локальные use cases, clock, receipts
  ascend-protocol/       # versioned local/network DTO, schemas
  ascend-bridge/         # thin JSONL executable
  ascend-ffi/            # staticlib/UniFFI
  ascend-sync/           # queue, merge, HTTP transport interface
  ascend-server/         # modular monolith
    src/{identity,personal,sessions,ranked,rooms,presence,moderation,notifications,admin}/
    migrations/
apps/
  macos/                # перенос native/ только после стабильного runtime
  ios/                  # Xcode project + app/Widget/optional ScreenTime extensions
  shared-swift/         # packages: DTO, adapters, formatters, graph math
contracts/              # OpenAPI, JSON schemas, fixtures
infrastructure/         # compose, IaC, runbooks
scripts/                # build-xcframework, CI, release
fixtures/ tests/ docs/architecture/
```

```mermaid
flowchart TD
 macOS --> bridge
 iOS --> ffi
 bridge --> runtime
 ffi --> runtime
 runtime --> core
 runtime --> storage
 runtime --> planner
 storage --> core
 planner --> core
 sync --> protocol
 sync --> runtime
 server --> protocol
 server -. shared pure validated functions .-> core
 server --> pg[PostgreSQL adapter]
```

Не создавать crates для Rooms и Leaderboards до независимой необходимости. Core не импортирует storage, sync, server. Server не зависит от local runtime/SQLite. В момент P0 правовой проверки определить, разрешено ли фактическое совместное использование GPL core сервером и iOS distribution; до решения не публиковать iOS binary.

## Взаимодействие платформ

```mermaid
sequenceDiagram
 participant M as Mac
 participant R as Local runtime
 participant P as iPhone
 participant A as API
 participant D as Postgres
 M->>R: personal command via IPC
 R-->>M: durable receipt + outbox
 M->>A: push personal operations
 A->>D: transaction / change log
 P->>A: pull changes
 A-->>P: canonical records
 P->>P: FFI apply locally
 P->>A: start ranked session
 A->>D: server lease
 A-->>P: deadline + nonce
 P->>A: finish ranked session
 A->>D: ledger + projection
 A-->>P: authoritative points
 M->>A: read leaderboard
```
