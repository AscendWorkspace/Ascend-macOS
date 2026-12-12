# ADR-010: Минимизация данных и private defaults

Статус: Proposed · 11.12.2026

## Контекст
Journal, sensors, AI содержат чувствительные данные.

## Проблема
Необходимо выбрать решение, сохраняющее границы доверия, совместимость и стоимость сопровождения.

## Рассмотренные варианты
Cloud all, opt-in, E2EE default.

## Критерии
Privacy, functionality, recovery.

## Решение
Local default для journal/sensors/AI; E2EE opt-in later.

## Обоснование
Rank не зависит от приватных наблюдений.

## Положительные последствия
Минимизация и безопасный local UX.

## Отрицательные последствия
Нет cloud journal MVP.

## Альтернативы
E2EE после crypto/recovery review.

## Условия пересмотра
Потребность пользователей и готовность key management.
