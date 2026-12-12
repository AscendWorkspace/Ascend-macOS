# 01. Аудит существующей реализации (AS-IS)

## Состав и модель исполнения

`Cargo.toml`: workspace 0.10.1, Rust edition 2024, MSRV 1.90; `rust-toolchain.toml` pin 1.100.1. `ascend-core` зависит от serde, chrono, uuid, thiserror; `ascend-planner` от core/chrono; `ascend-storage` от core, rusqlite 0.42 (bundled, backup), serde/json, csv, sha2; `ascend-bridge` связывает всё в бинарник `ascend-engine`. `Cargo.lock` существует; зависимости закреплены, но лицензии и CVE транзитивного дерева не верифицированы. `scripts/build-app.sh` собирает arm64 macOS 13+, Swift 5 mode, SwiftUI/AppKit/Charts/AVFoundation/Vision/Metal/Network/Security/Speech, упаковывает engine, notification helper и whisper-cli. Нативного Xcode iOS target в архиве нет.

```mermaid
flowchart LR
  V[SwiftUI / AppKit] --> S[Store @MainActor]
  S --> P[EngineProcess: serial pipes]
  P --> B[ascend-engine: Command / Engine]
  B --> C[ascend-core: GameState]
  B --> R[ascend-storage: Repository]
  B --> PL[ascend-planner]
  PL --> C
  R --> C
  R --> DB[(SQLite WAL)]
  S --> F[FocusReporter / PresenceMonitor]
  S --> N[Notification helper]
  V --> AI[AIService / AITransport]
  AI --> O[Provider HTTPS]
  AI --> K[Keychain / local conversation]
  V --> W[Whisper CLI / Speech]
```

## Реестр подтверждённых наблюдений и рисков

| ID | Источник и факт | Последствие / мера |
|---|---|---|
| A01 | `crates/ascend-bridge/src/main.rs` `Command`, `Engine::run`, `main`, `read_command`: синхронный JSONL stdin/stdout, лимит входа 50 MiB; команда включает произвольные локальные пути импорта/экспорта | P0: не сетевой протокол. Выделить локальные transport adapters; API на сервере иной, ограниченный и авторизованный. |
| A02 | `native/Sources/EngineProcess.swift` `init`, `exchange`, `send`, `shutdown`: Process, Pipe, Darwin poll, последовательная queue, таймаут 30 с, ответ до 128 MiB, при ошибке shutdown | P0: Process неприменим iOS. Таймаут не доказывает отсутствие commit. На FFI и сервере нужен operation receipt. |
| A03 | `native/Sources/Store.swift` `Store`, `SessionClockState`, `tick`, `applyTimer`: @MainActor, отдельная публикация секунд, очередь команд и Timer 1 с, компактные ответы | Плюс: UI не полностью перерисовывается каждую секунду. Риск: фоновая приостановка iOS, централизованный Store. Разделить по feature и transport. |
| A04 | `crates/ascend-storage/src/schema.sql`, `Repository::open/load/save_changes`: singleton profiles id=1, JSON blobs, SQLite WAL, FULL synchronous, FK, транзакция чтения, CAS revision | Плюс: защита целостности одного локального профиля. Ревизия всей базы — не версия сущности/глобальный sync cursor; конкурентный экземпляр получает Conflict. |
| A05 | `Repository::apply` клонирует GameState, валидирует и сохраняет до замены in-memory; `save_changes` пишет изменённые строки, `checkpoint` обновляет active и общий revision | P1: память/стоимость с историей растут; частые checkpoints не должны генерировать cloud mutations. Сохранить атомарность, выделить checkpoint channel. |
| A06 | `schema.sql` user_version=1; `Repository::open` отклоняет >1 и выполняет schema; нет цепочки v2+ | P0: добавить versioned migrations с fixtures, snapshot backup, downgrade guard; не изменять v1 на месте без rollback. |
| A07 | `GameState` (`core/src/model.rs`) содержит Vec skills/quests/sessions/plans/targets/checkins/journal/events, active, settings, character_xp; UUID v4 (`Id`) | Удобно локально; сервер не должен загружать весь агрегат на каждый запрос. ID стабильны при импорте, но FK должны включать tenant/user scope. |
| A08 | `GameState::complete` (`engine.rs:255+`): повтор session id возвращает 0; нестрогий режим принимает длительность и результат; строгий требует совпадение active и elapsed | P0 для рейтинга: это личное правило, не доверенное доказательство. Повтор с другим payload не различается; расширить receipts, не ломая старый контракт. |
| A09 | `xp::practice`: учёт до 125% оценки, difficulty 0.5–2, daily pool 180/300 минут и коэффициенты 1/.5/.25; `complete` habit 1 XP × difficulty, max 4 XP/день, project bonus до practice; `validate` сверяет суммы sessions/skill/character | Плюс: защита от ряда локальных накруток. Согласованно изменённая SQLite/JSON может пройти проверку; reward_milli в sessions не криптографическое свидетельство. |
| A10 | `xp::rated_milli`: max domain + 1/4 остальных, `level`: пороги 20L²+80L XP | Локальный rated ≠ публичный рейтинг. Сохранить формулу личного уровня и integer milli-XP. |
| A11 | `Engine::advance`: Instant, delta >5s останавливает таймер, leases presence/focus, checkpoint; `Repository::open` восстанавливает paused; `Command::Pause` toggle | Не переносить toggle в retryable API; абсолютные pause/resume. iOS не может регулярно tick при lock. Ввести явные политики countdown vs strict. |
| A12 | `Command::Complete`: Clock.today() Local date, UTC и local offset; `GameState::week` Monday; planner, discipline и ежедневные квесты работают с NaiveDate | P1: локальный timezone/user day отдельно от UTC ranked day; IANA timezone для личной политики. Изменение часов не меняет серверные интервалы. |
| A13 | `GameState::create_quest/update_quest/planning_error/validate` проверяют зависимости и бюджеты проекта; `quest_status_on` и `quest_unlocked_on` учитывают выполнение ежедневного квеста в текущий локальный день; бессрочные или ограниченные календарными днями квесты; discipline — доля выполнений с весом приоритета 1–3 за 28 дней, включая сегодня | Сохранить DAG/историю и per-day idempotency; сервер валидирует циклы под per-user lock, не простой merge массивов. |
| A14 | `Repository::apply_ai_operation`: scope, revision, request hash, receipt в транзакции; `bridge/src/ai.rs` AI plan validation; `AIService` и `AIIntent`/`AIProtocol` ограничивают предложения | Сильный паттерн для sync; scope локальный, не аккаунт. На сервере AI не имеет права выдавать ranked XP. |
| A15 | `AITransport.swift` URLSession ephemeral, запрет redirect, endpoint api.openai.com/v1, bearer, streaming; `ChatGPTAuth.swift` Keychain, loopback callback и NSWorkspace; `AIService` async refresh, consent `includeContext` | Перенести HTTP parser/DTO, заменить browser flow. Проверить разрешённость публичного OAuth и условий провайдера; до проверки iOS BYOK или официальный backend API. Не копировать токены на сервер. |
| A16 | `AIConversation.swift` local application support и mode 0700, `WhisperDictation.swift` weights 574041195 bytes, pinned SHA256 и URL; `AIVoiceInput.swift` Process CLI, Speech/AV | iOS: никакого CLI; Speech либо статическая whisper.cpp после memory/thermal profiling. Не загружать модель без согласия. |
| A17 | `FocusGate.swift`: NSWorkspace.frontmostApplication, browser automation Process; `PresenceMonitor.swift`, `CameraPresenceCapture.swift`, `FacePresenceDetector.swift`: AVFoundation/Vision, foreground observation | iOS не предоставляет эквивалентный общий foreground app monitor; Screen Time capability с entitlement, foreground camera only. Локальные сенсоры не proof of work. |
| A18 | `Notifications.swift` запускает отдельный helper, `NotificationPlan.swift` формирует уведомления; `assets/ASCEND.entitlements` audio-input/camera/apple-events | Перенести логику плана, iOS UNUserNotificationCenter, permission on demand, отдельные iOS capabilities. |
| A19 | `Repository::backup/daily_backup/read_import/replace/read_csv/export_*` резервные копии, bounded import, replay, атомарные операции; `ConfirmImport` меняет профиль | В cloud account не применять destructive replace. Dry-run, import batch receipt, namespace, сохранение локального оригинала. Бэкапы SQLite содержат приватное. |
| A20 | `Engine::response` формирует полное состояние + история, дисциплина, planner, attrs и directory; компактный timer path отдельно | Возможный CPU/memory hot spot при годах истории, не измерено. Pagination/read models; не отправлять локальный directory в сеть. |
| A21 | `native/Sources/Models.swift` Swift mirror Rust serde DTO, UI `Screens`, `Forms`, `ASCENDApp`, `Appearance` | Schema drift при изменениях; fixtures contract tests и versioned models. Не копировать AppKit UI. |
| A22 | `native/Sources/SkillTreeLayout.swift`, `DependencyGraph`, `QuestTreeScope`, `SessionParticleSimulation`, `SessionMotion` | Математику layout/graph и motion можно выделить после проверки imports и performance, визуальный слой адаптировать для touch/VoiceOver. |
| A23 | `.github/workflows/ci.yml`, `release.yml`, `scripts/run-ci.sh`, `release-gate.sh`, `build-manifest.py`, `verify-artifact.py`, `build-whisper.sh` pin commit и проверка артефакта | Сильная исходная CI-база; добавить iOS targets, schema/contract/security gates, SBOM, licenses. CI наличие ≠ фактическое прохождение. |
| A24 | `COPYRIGHT`, `LICENSE`: GPL-3.0-only, сторонние лицензии отдельно | P0 юридический release gate; не предполагать право relicensing, проверить историю авторства. |

## Покрытие и тесты

Rust: `core/src/scenarios.rs`, `engine.rs`, `xp.rs`, `mechanics.rs`, `storage/src/lib.rs` tests, `bridge/src/strict_tests.rs`, `core/tests/sample_profile.rs`; planner tests. Swift/native: `StabilityTests`, `PresenceTests`, `AIProtocolTests`, `AIOptimizationTests`, `AIStreamCompatibilityTests`, `SessionGoalsTests`, `SkillTreeLayoutTests`, `QuestTreeTests`, `NotificationPlanTests`, `OrbLifecycleTests`, `WorkspacePolishTests`; Python bridge smoke/deadlines/AI proposal regressions и tree/session goals. Наличие проверок, не их результат.

Остальные Swift-файлы группируются: AI UI/editor/scrolling/context/conversation/request wire/parallel plan; dashboard/settings/forms/workspace/date/time/scrolling; graph/tree/layout; session hero/start/motion/Metal/orb/particles; localization/English/appearance/avatar; focus/presence; notifications; voice/audio. Их API-совместимость требует отдельного module-by-module compile gate. Подтверждённые ограничения выше не означают, что найден каждый баг. Не оценены фактические показатели производительности, все ветви AI streaming, binary dependencies, entitlement review, приватность всех логов. См. P0 backlog.
