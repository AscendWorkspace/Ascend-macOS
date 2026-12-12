# ADR-003: Modular monolith на Rust/PostgreSQL

Статус: Proposed · 11.12.2026

## Контекст
Нужны аккаунты, транзакции XP и комнаты; небольшая команда.

## Проблема
Необходимо выбрать решение, сохраняющее границы доверия, совместимость и стоимость сопровождения.

## Рассмотренные варианты
Axum/Postgres, SQLite server, Firebase, CloudKit, microservices.

## Критерии
Consistency, ops cost, portable clients.

## Решение
Axum modular monolith, managed PostgreSQL; worker mode, без Redis на старте.

## Обоснование
FK, row locks, ledger и sync в одной транзакции.

## Положительные последствия
Низкая операционная сложность.

## Отрицательные последствия
Один deployment domain, DB hotspot.

## Альтернативы
Supabase managed DB/Auth, SQLite только изолированный prototype.

## Условия пересмотра
Измеренные SLO breaches, независимая нагрузка модулей.
