# ADR-014: EU region и managed DB

Статус: Proposed · 11.12.2026

## Контекст
Начальный бюджет и малая команда.

## Проблема
Необходимо выбрать решение, сохраняющее границы доверия, совместимость и стоимость сопровождения.

## Рассмотренные варианты
Single VM all, managed DB + VM, Kubernetes.

## Критерии
Backup, RPO/RTO, cost, toil.

## Решение
Managed PostgreSQL + small API VM, staged HA; PITR for P2.

## Обоснование
Операционная простота и restore capability.

## Положительные последствия
Предсказуемая эксплуатация.

## Отрицательные последствия
Managed DB стоимость; single node beta availability.

## Альтернативы
Separate self-host DB only with proven restore ownership.

## Условия пересмотра
SLO, budget, volume/latency thresholds.
