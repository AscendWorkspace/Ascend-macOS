# ADR-0006. Runtime library и узкий C ABI

## Контекст

Текущий `ascend-bridge` — stdio процесс для macOS. iOS не должен запускать такой локальный process.

## Варианты

Сохранить JSON process, UniFFI сразу, вручную типизированный C ABI, перенести core на Swift.

## Решение

Сначала извлечь runtime и сохранить JSON fixtures. Затем статическая Rust library с узким C ABI и XCFramework. UniFFI оценить после Instruments.

## Последствия

Повторное использование core и контролируемое владение памятью. Нужны device/simulator archives, cancellation semantics и ABI tests.

## Пересмотр

UniFFI допустим при существенной стоимости ручных bindings и стабильной версии генератора.
