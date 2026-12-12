# ADR-004: Operation-based sync с CAS

Статус: Proposed · 11.12.2026

## Контекст
SQLite file upload и LWW потеряют изменения.

## Проблема
Необходимо выбрать решение, сохраняющее границы доверия, совместимость и стоимость сопровождения.

## Рассмотренные варианты
Snapshot-only, CRDT, event sourcing, operations+changelog.

## Критерии
Конфликты, deletion, idempotency, cost.

## Решение
Typed ops, per-user revision/ordinal, transactional outbox, snapshot/rebase, tombstones.

## Обоснование
DAG и XP требуют семантических checks.

## Положительные последствия
Контролируемые конфликты, offline.

## Отрицательные последствия
Пользовательские конфликты и retention.

## Альтернативы
CRDT только для совместного текста, если потребуется.

## Условия пересмотра
Потребность в real-time co-editing или измеренная чрезмерная конфликтность.
