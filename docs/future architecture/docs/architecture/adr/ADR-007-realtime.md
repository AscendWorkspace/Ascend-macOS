# ADR-007: REST commands + WebSocket

Статус: Proposed · 11.12.2026

## Контекст
Rooms требуют быстрых durable updates и presence.

## Проблема
Необходимо выбрать решение, сохраняющее границы доверия, совместимость и стоимость сопровождения.

## Рассмотренные варианты
Polling, SSE, WS, push only.

## Критерии
Latency, reconnect, battery, authorization.

## Решение
REST typed writes, WS subscriptions/ack, APNs hints; durable seq, TTL presence.

## Обоснование
Не смешиваем ephemeral presence и room authority.

## Положительные последствия
No per-second fanout; replay.

## Отрицательные последствия
Socket lifecycle и backpressure.

## Альтернативы
SSE + REST если WS инфраструктура не нужна.

## Условия пересмотра
Measured fanout/cost or mobile constraints.
