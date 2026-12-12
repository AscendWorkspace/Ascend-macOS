# 03. Rust core, local runtime и FFI

**Состояние выделения runtime.** Rust workspace и его контрактные тесты вынесены в отдельный `ascend-engine`. `LocalEngine::open(path)` / `execute_legacy_json(bytes)` / `close()` работают через owner thread с bounded queue; CLI `ascend-bridge` использует тот же API. Путь профиля выбирает хост. Версии приложения и движка независимы; JSONL сохраняет команды и схему состояния; protocol v2 отражает несовместимое изменение metadata и обязательный путь профиля. SQLite schema не меняется. Публичный macOS-клиент собирается с отдельным checkout движка (`ASCEND_ENGINE_DIR`), без submodule. FFI, XCFramework, новый серверный протокол, outbox и синхронизация ещё не реализованы.


Сохранить `GameState`, `engine.rs` правила квестов, `mechanics.rs`, `xp.rs`, `discipline.rs`, `balance.rs`, `character.rs` и `planner::recommend/propose/history`. Сначала characterization tests для существующих поведений, затем извлечь `Engine` из `bridge/src/main.rs` в `ascend-runtime`. Не переносить `Command::Export/PreviewImport` в сетевой API. Runtime владеет Repository и state одним writer thread, каналы команд bounded, возврат typed error/receipt. Путь базы передаёт native app; в iOS Application Support, не bundle или произвольный путь из network.

```mermaid
flowchart TD
 T[IPC or UniFFI] --> R[LocalRuntime command queue]
 R --> Use[Personal use cases]
 Use --> D[GameState and pure rules]
 Use --> Clock[Clock interface]
 Use --> Repo[Repository transaction]
 Repo --> DB[(SQLite)]
 Repo --> Out[Sync outbox]
 Use --> View[Summary / compact timer projection]
```

Интерфейс Clock: `now_utc()`, `monotonic_elapsed()`, `local_day(zone)`. Не сохранять `Instant` как переносимый timestamp. Ввести явные `start`, `pause`, `resume`, `cancel`, `complete` с idempotency token; legacy toggle adapter остаётся локально. Разделить ручную практику и запущенный таймер. Правила личного XP версии `personal_v1`: frozen historical rewards, integer milli-XP, `GameState::validate` не переписывает старые записи. Сервер sync personal проверяет schema и граф, рассчитывает trusted consistency личного журнала по принятому payload; не смешивает с ranked. Для импорта исторический reward сохраняется как `legacy_personal` с проверкой структурной целостности, не пересчитывается задним числом.

### FFI

Переходный вариант: сохранить JSON command/response bytes поверх typed UniFFI `LocalEngine.execute_legacy_json`, только внутри процесса. Плюс — минимальная миграция Store/Models, минус — копирование больших snapshots и schema drift. После паритета typed operations (`start_session`, `submit`, `load_page`, `timer_state`) и enums DTO; не передавать pointer на SQLite, не возвращать ссылки на внутренние Vec. UniFFI генерирует управление ownership и Swift exceptions, но Sendable и cancellation проверяются вручную. Альтернатива C ABI требует opaque handle, `free_buffer`, length/status, panic boundary; выше риск ошибок памяти. Выбираем UniFFI, C ABI только fallback если proof-of-concept заблокирован.

```rust
// Эскиз API, не существующий код
#[derive(uniffi::Object)]
pub struct LocalEngine { /* bounded sender to single owner thread */ }
// async fn execute(command: LocalCommand) -> Result<Receipt, LocalError>
// fn close() -> Result<(), LocalError>
```

Swift: protocol `EngineClient: Sendable`; `actor LocalEngineAdapter` сериализует вызовы, тяжёлые синхронные FFI выполняются на dedicated queue, не MainActor. `@MainActor` feature store получает immutable DTO. Cancellation прекращает ожидание, не отменяет committed transaction; при неизвестном результате повторить operation_id. FFI panic не пересекает ABI, fatal runtime error закрывает handle, повторное open и reconcile. Защитить close/in-flight race, никакого double free. Бounded input ~1 MiB для обычных DTO; streaming/pagination для import и snapshots, локальный legacy лимит пока прежний.

### Сборка

На macOS с pinned Xcode 27.2: rustup targets `aarch64-apple-ios`, `aarch64-apple-ios-sim`; опционально `x86_64-apple-ios` для нужного CI. `crate-type=["staticlib"]`; `IPHONEOS_DEPLOYMENT_TARGET=26.0`, SDKROOT через xcrun отдельно device/simulator; `cargo build --locked --release -p ascend-ffi --target ...`. Generate Swift/header/modulemap совместимой pinned UniFFI, объединять только simulator slices через lipo при необходимости, `xcodebuild -create-xcframework -library ... -headers ... -library ... -headers ... -output AscendCore.xcframework`. Swift package wrapper binaryTarget + generated Swift, resource privacy manifest. Не смешивать device и simulator в одном fat slice. Проверить linking bundled SQLite и отсутствие duplicate sqlite symbols, iOS file protection/backup, dependency licenses и binary size. Rust target support — [rustc book](https://doc.rust-lang.org/stable/rustc/platform-support/apple-ios.html), [UniFFI guide](https://mozilla.github.io/uniffi-rs/next/swift/uniffi-bindgen-swift.html). Версия toolchain в архиве не проверена на iOS: CI обязателен.
