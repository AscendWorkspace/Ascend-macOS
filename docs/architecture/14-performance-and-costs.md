# Нагрузка, стоимость и переходы

Оценка ниже — модель планирования. Она предполагает 25% DAU, 2 sync batch на активного пользователя в день, 0.1 завершённой сессии на DAU и 5% DAU в комнате. Реальные значения нужно снять после telemetry без записи дневника.

| Всего аккаунтов | DAU | API средний / пик RPS | WS peak | PostgreSQL | Профиль |
|---:|---:|---:|---:|---|---|
| 100 | 25 | <1 / 5 | 10 | <1 GB | один server, Compose |
| 1 000 | 250 | 1 / 20 | 100 | 2–5 GB | managed DB, backups |
| 10 000 | 2 500 | 10 / 100 | 1 000 | 20–60 GB | два app экземпляра, projection worker |
| 100 000 | 25 000 | 100 / 1 000 | 10 000 | 0.2–0.6 TB | pool tuning, realtime split при lag |
| 1 000 000 | 250 000 | 1 000 / 10 000 | 100 000 | 2–6 TB | sharding/read replicas/pubsub по измерениям |

Размер хранения предполагает около 20 KB личных структур и 2 KB server event/ledger на активный аккаунт в месяц. Сессии и журнал могут быть больше. Проверить эту гипотезу на генераторе 100k операций. Трафик timer не ежесекундный. WS передаёт события и heartbeat, а клиент вычисляет отображение по `ends_at`.

| Этап | Ориентир €/мес без НДС | Условие перехода |
|---|---:|---|
| 100–1k | 20–55 | managed PostgreSQL, 1 app, storage и backups |
| 10k | 80–250 | две app реплики, monitoring, projection worker |
| 100k | 500–1,500 | отдельный realtime process или read replica при p95/lag |
| 1M | 3,000–10,000+ | capacity test, replicas, partitioning and pub/sub |

Стоимость зависит от региона, резервирования, egress и провайдера. Увеличивать инфраструктуру только когда p95 превышает SLO 3 из 7 дней, DB CPU >60% sustained, pool wait >100 ms, WS event lag >2 s, leaderboard generation lag >5 min или backup restore нарушает RTO. Redis, Kafka и Kubernetes не входят в базовый план.
