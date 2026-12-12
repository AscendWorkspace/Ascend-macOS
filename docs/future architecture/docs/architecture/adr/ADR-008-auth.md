# ADR-008: Managed identity + Ascend sessions

Статус: Proposed · 11.12.2026

## Контекст
Нужен безопасный multi-platform account.

## Проблема
Необходимо выбрать решение, сохраняющее границы доверия, совместимость и стоимость сопровождения.

## Рассмотренные варианты
Own password auth, managed OIDC, Apple-only.

## Критерии
Security, recovery, cost, portability.

## Решение
Managed IdP Apple/email; own short API tokens, rotating refresh family, device revocation.

## Обоснование
Уменьшает password burden и связывает auth с ACL.

## Положительные последствия
Anonymous local mode, portable IDs.

## Отрицательные последствия
Vendor/availability cost.

## Альтернативы
Другой OIDC provider при DPA/cost concerns.

## Условия пересмотра
IdP terms, outages, pricing, recovery requirements.
