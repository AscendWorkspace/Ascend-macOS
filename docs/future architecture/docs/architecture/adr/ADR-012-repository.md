# ADR-012: Monorepo и постепенная миграция

Статус: Proposed · 11.12.2026

## Контекст
Нужны совместимые schema/API/clients, команда небольшая.

## Проблема
Необходимо выбрать решение, сохраняющее границы доверия, совместимость и стоимость сопровождения.

## Рассмотренные варианты
Mono, polyrepo, separate core.

## Критерии
Atomic PR, CI, access, licensing.

## Решение
Monorepo, existing mac native stays until parity; no rewrite.

## Обоснование
Прозрачные dependency boundaries и incremental rollback.

## Положительные последствия
Общий тестовый контур.

## Отрицательные последствия
CI grows, access complexity.

## Альтернативы
Split repo only for ownership/license justified reason.

## Условия пересмотра
Независимые teams/release cadence или legal requirement.
