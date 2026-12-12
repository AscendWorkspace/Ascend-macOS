# ADR-002: FFI вместо subprocess на iOS

Статус: Proposed · 11.12.2026

## Контекст
EngineProcess и Whisper CLI зависят от macOS Process.

## Проблема
Необходимо выбрать решение, сохраняющее границы доверия, совместимость и стоимость сопровождения.

## Рассмотренные варианты
JSON over C ABI, UniFFI typed, rewrite Swift.

## Критерии
Совместимость, ownership, latency, минимальный diff.

## Решение
UniFFI staticlib/XCFramework; переходный JSON adapter, затем typed interface.

## Обоснование
Не дублирует domain и уменьшает ручную память.

## Положительные последствия
Общий core, локальное исполнение.

## Отрицательные последствия
FFI build/ABI и лицензирование.

## Альтернативы
C ABI fallback, если UniFFI PoC не проходит.

## Условия пересмотра
Неудачный device/simulator link или критический overhead.
