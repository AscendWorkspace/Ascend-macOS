# ADR-0003. OCC, outbox и change log

## Контекст

SQLite сейчас защищает полную ревизию. Cloud должен переживать два устройства, retries, удаление и длительный offline.

## Варианты

Загрузка SQLite, state snapshots, event sourcing, CRDT, entity OCC с outbox.

## Решение

Локальная mutation и outbox фиксируются вместе. Server проверяет base revision, сохраняет receipt и change под owner head lock. Snapshot и cursor применяются атомарно. Tombstones ограничены retention.

## Последствия

Конфликты понятны по сущностям. Нужны rebase UI и migration tests. Дневник и AI history остаются локальными до отдельного E2EE решения.

## Пересмотр

CRDT рассматривать только для реально совместно редактируемых документов, которых нет в первой версии.
