# Выбор границы выполнения

Все варианты оцениваются для одного продукта с автономным дневником и публичными комнатами. Затраты и сложность ниже — сравнительные проектные оценки.

| Критерий | A. Локальная игра + хранилище | B. Серверная игра | C. Общий движок целиком с двух сторон | D. Личная игра и серверные команды |
|---|---|---|---|---|
| Доверие и читы | Приём снимка позволяет влиять на общий счёт | Возможна проверка всех переходов, наблюдение работы всё равно ограничено | Нужны разные права даже при идентичном коде | Узкий путь записи очков, аудит каждой записи |
| Офлайн и задержка | Все личные действия мгновенны | Чтение кеша, запись требует очереди или сети | Быстрый локальный прогноз | Личный режим мгновенный, общие действия требуют подтверждения |
| CPU, батарея и трафик | Расчёт на устройстве, обмен снимками дорог | RTT и сеть на каждый переход | Повторный расчёт и обмен расхождениями | Личный расчёт один раз, изменения пачками |
| Сервер и масштаб | Дёшево для хранения; безопасность требует нового сервиса | Нужен CPU для графиков каждого пользователя | Полная загрузка GameState на сервере растёт с историей | Небольшие транзакции на пользователя, read models для рейтинга |
| Разработка и тесты | Просто до первой комнаты | Один движок, сложно вернуть полную автономность | Матрица пар версий, воспроизведение недетерминированных дат и UUID | Две явные группы команд, отдельные тесты, один набор общих чистых правил |
| Синхронизация и сопровождение | Конфликтует весь профиль | Простая онлайн-истина, длительный офлайн дорог | Сложное согласование прогнозов версий клиента | OCC только для личных объектов, авторитетное общее состояние читается с сервера |

Выбор D обусловлен тремя свойствами кода: complete использует пользовательскую оценку сложности, Repository загружает весь GameState, advance зависит от наблюдения на конкретном устройстве. Серверу не нужны ни история дневника, ни модель присутствия для проверки уникальности начала и конца серверной сессии. Общими оставить идентификаторы, схему валидируемых значений, арифметику личных наград и проверки графов там, где семантика совпадает. Серверный рейтинг имеет собственное версионированное правило.

```mermaid
flowchart TB
  Mac[macOS SwiftUI] --> Local[Личный runtime Rust]
  iOS[iOS SwiftUI] --> Local
  Local --> S[(SQLite профиля)]
  S --> O[Outbox команд]
  O --> API[Axum]
  API --> Sync[Личная реплика]
  API --> Shared[Комнаты и серверные сессии]
  Sync --> PG[(PostgreSQL)]
  Shared --> PG
  PG --> Rank[Проекция рейтинга]
```

```mermaid
sequenceDiagram
 participant M as Mac
 participant B as Backend
 participant I as iPhone
 M->>B: push изменения квеста
 I->>B: pull после cursor
 B-->>I: версия квеста
 I->>B: start серверной сессии
 B-->>M: событие комнаты
 I->>B: finish
 B-->>I: квитанция и очки
```

**Репозиторий.** `ascend-engine` — отдельный приватный Rust workspace. Публичный macOS-клиент содержит Swift и платформенные адаптеры. Разработчик хранит независимые checkout рядом или задаёт `ASCEND_ENGINE_DIR`; submodule не используется. Релиз фиксирует SHA движка в `assets/EngineRevision` и манифесте. Публичный CI не получает Rust-код, сборка и выпуск с сайта идут в доверенной среде.

Целевое распределение компонентов между отдельными репозиториями (сервер, iOS и FFI пока проектируются):

```text
Cargo.toml, Cargo.lock, rust-toolchain.toml, LICENSE, COPYRIGHT
crates/
  ascend-core/src/{lib,model,engine,xp,discipline,balance,character}.rs
  ascend-planner/src/lib.rs
  ascend-storage/src/{lib,schema.sql,migrations/}
  ascend-runtime/src/{lib,command,clock,snapshot,ai}.rs
  ascend-bridge/src/main.rs
  ascend-ffi/{Cargo.toml,include/ascend.h,src/lib.rs}
  ascend-protocol/src/{lib,personal,rooms,sessions,errors}.rs
  ascend-server/src/{main,identity,profiles,sync,sessions,rooms,presence,ranking,moderation,jobs,admin}.rs
apps/
  macos/{Sources,Resources,NotificationSender}/
  ios/{Ascend.xcodeproj,Ascend,Widgets,PrivacyInfo.xcprivacy,UITests}/
shared-swift/{Package.swift,Sources/{EngineClient,SyncClient,ViewModels},Tests}/
infrastructure/{compose.yaml,terraform/,monitoring/,runbooks/}
migrations/postgres/
tests/{contracts,migration,concurrency,load}/
fixtures/, scripts/, .github/workflows/, docs/architecture/
```

Каждый crate имеет Cargo.toml. Перемещение native/ допустимо после зелёной сборки обоих клиентов, отдельным PR. SyncClient сначала в Swift для переиспользования URLSession, авторизации и жизненного цикла Apple. Отдельные ascend-domain, ascend-sync, ascend-rooms и ascend-anticheat на старте добавили бы публичные границы без независимого потребителя.

```mermaid
flowchart LR
 Bridge --> Runtime
 FFI --> Runtime
 Runtime --> Core
 Runtime --> Planner
 Planner --> Core
 Runtime --> Storage
 Storage --> Core
 Runtime --> Protocol
 Server --> Protocol
 Server --> Core
 Server --> PostgreSQL
 Swift --> FFI
```

Стрелка означает зависимость. Server импортирует из Core только чистые проверки и типы значений. Protocol содержит версии DTO и коды ошибок, без I/O. Presentation не получает доступ к соединению SQLite. Модули сервера вызывают владельца операции через явную функцию с транзакцией, циклические вызовы заменяются событием после записи.
