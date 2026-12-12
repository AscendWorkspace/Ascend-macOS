# ADR-009: Postgres ledger и projection

Статус: Proposed · 11.12.2026

## Контекст
Рейтинг должен быть корректным при retries и reversals.

## Проблема
Необходимо выбрать решение, сохраняющее границы доверия, совместимость и стоимость сопровождения.

## Рассмотренные варианты
SQL aggregation each read, materialized view, incremental table, Redis authority.

## Критерии
Correctness, rank latency, recoverability.

## Решение
Incremental PG weekly projection, Redis cache only when measured.

## Обоснование
Транзакция с ledger обеспечивает consistency.

## Положительные последствия
Rebuild and audit.

## Отрицательные последствия
Exact rank count may be costly.

## Альтернативы
Snapshot ranks / Redis cache at scale.

## Условия пересмотра
p95 rank queries miss SLO.
