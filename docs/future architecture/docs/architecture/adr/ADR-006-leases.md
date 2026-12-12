# ADR-006: Ranked foreground leases

Статус: Proposed · 11.12.2026

## Контекст
iOS приостанавливает фон, а устройство недоверенное.

## Проблема
Необходимо выбрать решение, сохраняющее границы доверия, совместимость и стоимость сопровождения.

## Рассмотренные варианты
Server deadline-only, foreground renewals, invasive monitoring.

## Критерии
Privacy, false credit, cross-platform fairness, battery.

## Решение
25s renew/75s lease; только observed segments; personal fallback on lock.

## Обоснование
Нет возможности проверить реальное обучение или постоянный background.

## Положительные последствия
Bounded gap, no invasive data.

## Отрицательные последствия
Не начисляет за долгий lock, возможны боты.

## Альтернативы
Deadline-only lower-trust rank с отдельной продуктовой политикой.

## Условия пересмотра
Beta показывает неприемлемый lock-screen UX; требуется новая policy.
