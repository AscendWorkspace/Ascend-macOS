# 04. Нативный iOS

Выбор: iOS 26+ deployment target, SDK 27.2 (предложение, не требование App Store). Swift 6 strict concurrency для новых targets, постепенный переход shared macOS Swift 5. iPhone tab navigation: Today, Skills, Focus, Progress, Profile; Rooms входит в Focus и позднее отдельный tab при востребованности. iPad NavigationSplitView, keyboard/pointer, adaptive layouts. Сохранять RPG identity через акценты, а не desktop sidebar; системные tab bars, sheets, navigation, Dynamic Type, VoiceOver, Reduce Motion, contrast, light/dark, локализация. Focus hero доступен без тяжёлого Metal renderer; профиль и AI не блокируют local use.

## Матрица переноса

| Функция / исходник | iOS реализация | Ограничения/разрешения |
|---|---|---|
| `GameState`, xp, quests (including daily), planner | Rust FFI без переписывания правил; adapt clocks/paths | локальный sandbox, migration tests |
| `Store`, `EngineProcess`, `Models` | feature stores + EngineClient, DTO reuse после contract tests | Process/Pipe нет; bounded background FFI |
| `SkillTreeLayout`, `DependencyGraph`, `QuestTreeScope` | чистый layout/graph reuse, touch pan/zoom, accessibility list fallback | не переносить AppKit views |
| `ASCENDApp`, `Screens`, `Forms`, `SettingsView`, `Workspace*`, `SidebarIsland` | новое mobile UI, SwiftUI primitives | UIApplication/scene lifecycle, keyboard, safe areas |
| `SessionMotion`, `FocusOrb`, `OrbMetalRenderer` | простые native animations, затем выборочный Metal reuse | энергоэффективность, Reduce Motion, thermal state |
| `Journal`, analytics, daily plans | локальные экран/Chart; paginated history | приватность, no cloud journal default |
| `AIProtocol`, `AIContext`, `AIRequestWire`, `AITransport`, `AIService` | reuse Foundation/SSE и DTO, actor transport, explicit user review | сеть, consent, provider terms gate; не брать ChatGPT OAuth за публично поддерживаемый API |
| `ChatGPTAuth`, `AIConversation` | AuthenticationServices/official provider flow, local Keychain, app support | OAuth loopback macOS не переносить; не делиться токенами |
| `AIVoiceInput`, `WhisperAudio`, `WhisperDictation` | AVAudioEngine/Speech, опционально static whisper.cpp | NSMicrophoneUsageDescription, NSSpeechRecognitionUsageDescription при Speech, offline availability varies, большие weights |
| `Notifications`, `NotificationPlan` | UNUserNotificationCenter, scheduled local reminders, APNs for room | user authorization, no helper process |
| `FocusGate` | optional FamilyControls individual auth, ManagedSettings shields, DeviceActivity extensions | distribution entitlement; opaque tokens; no general app/browser monitoring |
| `PresenceMonitor`, `CameraPresenceCapture`, `FacePresenceDetector` | optional foreground local detection only, defer until product validation | NSCameraUsageDescription; no locked/background continuous camera, no upload |
| Widgets/Live Activities | новый WidgetKit target, ActivityKit, App Intents optional | system lifecycle, privacy; not authoritative timer |
| `ProfileAvatar`, export/backup | PhotosPicker, document importer/exporter, local app storage | security-scoped URL when applicable; validate file/image bounds |

## Таймер и lifecycle

Два режима personal: обычный countdown работает от `planned_end_utc` + monotonic anchor в текущем процессе; при lock UI продолжает показывать время, не требуется executing loop. После process kill/reboot восстанавливать persisted start/target/accumulated, обнаруживать wall clock rollback/jump и показывать ручное подтверждение/паузу; не автоматически выдавать ranked XP. Strict local (`Engine::advance` + leases) сохраняет macOS семантику: при потере подтверждения считает только наблюдённое время. На iOS strict foreground-only, не пытаться обходить ограничение; обычный countdown не заявляет проверку присутствия. В DB записывать transitions и checkpoint только при изменениях/редком safety checkpoint; cancel/complete atomic. При network loss local продолжается, ranked lease expires, UI предлагает personal save. App killed: read authoritative rank state on next launch, expire abandoned interval; low battery: persisted state + user warning, без фонового busy loop.

```mermaid
stateDiagram-v2
 [*] --> Idle
 Idle --> Running: start
 Running --> Paused: explicit pause / strict gap
 Paused --> Running: resume
 Running --> AwaitConfirm: deadline or finish
 Paused --> AwaitConfirm: finish
 AwaitConfirm --> Completed: commit receipt
 Running --> Cancelled: discard
 Paused --> Cancelled: discard
 AwaitConfirm --> Cancelled: discard
 Completed --> [*]
 Cancelled --> [*]
```

## Live Activities: Dynamic Island и Lock Screen

`FocusActivityAttributes` immutable `sessionID`, mode (personal/room), safe display title; `ContentState` phase, targetDate, accumulatedSeconds, lastTransition, revision, staleDate. Использовать `Text(timerInterval:countsDown:)` для countdown, без отправки секунд. Compact leading — glyph mode; trailing — timer; minimal — monochrome glyph + progress; expanded — timer, mode, pause/finish intents (если безопасно); lock screen — цель (скрыть по default), timer, paused/connection indicator. Tap deep-link `ascend://focus/<id>` проверяет owner; controls выполняют typed operation, idempotency, не меняют DB через extension напрямую. При отсутствии activity authorization обычный timer доступен. `NSSupportsLiveActivities`, widget extension, optional App Group для минимального read-only snapshot; никакой полноразмерной SQLite/токенов/дневника в widget. При logout end activities + clear shared snapshots. При паузе/finish обновлять/закрывать activity; APNs for remote room transitions; no per-second push. Ограничения ActivityKit: до 8 ч active, Lock Screen может хранить до 4 ч дополнительно; extension без доступа к сети. stale content показывает «Откройте Ascend»; нельзя принимать displayed time как ledger. Официально: [ActivityKit](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities), [APNs updates](https://developer.apple.com/documentation/ActivityKit/starting-and-updating-live-activities-with-activitykit-push-notifications).

## App lifecycle / sync states

`ScenePhase.active`: refresh token single-flight, pull changes, rehydrate timer, reconcile Live Activities, subscribe rooms. `.inactive/.background`: flush SQLite outbox, suspend WS, end camera/audio, bounded background task only for pending commit, schedule BGAppRefresh best-effort. On lock: no guaranteed heartbeat; room presence becomes unknown. No user login required for core. State machine offline/connecting/syncing/pending/confirmed/conflict/rejected/error displayed unobtrusively; journal draft and rejected edits retained locally. Account deletion/revocation blocks cloud access but explicit export/local recovery where lawful.
