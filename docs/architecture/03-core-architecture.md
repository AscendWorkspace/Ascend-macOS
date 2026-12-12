# Контракты локального ядра

**Состояние выделения runtime.** Rust workspace и его контрактные тесты вынесены в отдельный `ascend-engine`. `LocalEngine::open(path)` / `execute_legacy_json(bytes)` / `close()` работают через owner thread с bounded queue; CLI `ascend-bridge` использует тот же API. Путь профиля выбирает хост. Версии приложения и движка независимы; JSONL сохраняет команды и схему состояния; protocol v2 отражает несовместимое изменение metadata и обязательный путь профиля. SQLite schema не меняется. Публичный macOS-клиент собирается с отдельным checkout движка (`ASCEND_ENGINE_DIR`), без submodule. FFI, XCFramework, новый серверный протокол, outbox и синхронизация ещё не реализованы.

Извлечь Engine::run, advance и сборку snapshot из main.rs в ascend-runtime. Конструктор принимает директорию профиля и часы с now_utc, monotonic и local_day. В тестах фиксировать также генератор UUID. Команды импорта по пути остаются только у desktop-адаптера с выбранным пользователем файлом. Таймер передаёт типизированное наблюдение длительности; серверный API этот вход не принимает.

```mermaid
flowchart TB
  Transport[stdio или C ABI] --> Dispatch[Runtime.execute]
  Clock[Clock и локальные сигналы] --> Dispatch
  Dispatch --> Engine[GameState.complete и validate]
  Dispatch --> Repo[Repository.apply]
  Repo --> TX[SQLite commit плюс outbox]
  Engine --> XP[xp.practice и level]
  Dispatch --> Snapshot[Снимок представления]
  Snapshot --> Planner[planner.history и recommend]
```

**Первый ABI.** staticlib экспортирует ascend_open(path,len,out_handle), ascend_call(handle,bytes,len,out_buffer), ascend_buffer_free и ascend_close. Все длины в size_t, UTF-8 проверяется, пустой указатель допустим только при нулевой длине по контракту. Вход принадлежит Swift до возврата, выход выделяет и освобождает одна Rust-библиотека. Никаких Rust enum, String, Vec или Swift reference через ABI. Сообщение ошибки копируется в буфер, числовой статус различает повреждение, конфликт, несовместимость и нехватку места. Panic перехватить на границе при unwind, пометить handle неисправным; при abort процесс восстановится из последнего commit. Ограничить размер до декодирования, версионировать ABI и envelope отдельно. Закрытие после завершения всех вызовов. Отмена ожидающего Swift Task после записи означает необходимость прочитать receipt.

**Почему JSON сначала.** Сравнить один и тот же запрос и ответ с EngineProcess на fixtures намного дешевле, чем одновременно заменить транспорт и десятки Codable-моделей. Сохранить компактные ответы и добавить пагинацию истории. Типизированная Swift-обёртка скрывает строковые словари сразу. UniFFI генерирует биндинги и владение объектами, но добавляет версии генератора и runtime. Переход на typed UniFFI для горячего чтения допустим по Instruments, когда декодирование занимает >25% времени операции и p95 выходит за бюджет 100 мс. Версионировать обе поверхности до завершения миграции. [UniFFI](https://mozilla.github.io/uniffi-rs/latest/)

Один handle на открытый профиль. На Apple последовательный исполнитель на выделенной очереди для блокирующего FFI, actor управляет жизненным циклом и порядком, MainActor публикует только готовую страницу. Не держать actor-инвариант через await без идентификатора поколения. Перейти с профиля A на B можно после draining очереди и инвалидирования generation. Модель DI ограничена EngineClient, Clock, CredentialStore и APIClient; внедрять тестовые реализации через init.
