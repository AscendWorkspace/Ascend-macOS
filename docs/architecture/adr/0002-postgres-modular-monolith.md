# ADR-0002. PostgreSQL и modular monolith

## Контекст

Команда небольшая. Sync, rooms, sessions и ranking имеют общие транзакции и единый audit.

## Варианты

SQLite server, managed backend, modular monolith на Rust, микросервисы.

## Решение

Axum/Tokio, PostgreSQL, один binary и worker mode. Разделять доменные модули кодом и таблицами, выделять process или service только после SLO evidence.

## Последствия

Дешёвый deploy и транзакционные границы. Один процесс требует дисциплины ownership и migration compatibility. Горизонтальное приложение возможно до отдельного realtime слоя.

## Пересмотр

Переходить к read replica, realtime process или partitioning при порогах из `14-performance-and-costs.md`.
