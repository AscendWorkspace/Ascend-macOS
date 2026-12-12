# Инфраструктура и эксплуатация

Первая production-схема — один container image с `ascend-server` и worker-режимом, managed PostgreSQL, объектное хранилище для резервных копий и TLS reverse proxy. Docker Compose описывает локальный PostgreSQL и сервис. Terraform допустим после фиксации провайдера и бюджета.

```mermaid
flowchart LR
  Internet --> TLS[HTTPS reverse proxy]
  TLS --> App[ascend-server x2]
  App --> PG[(Managed PostgreSQL primary)]
  App --> Jobs[Worker в том же image]
  App --> Obj[(S3 backup bucket)]
  App --> APNs[Apple Push]
  Metrics[OpenTelemetry] --> Obs[Logs metrics traces]
```

Разделить staging и production credentials, базы и bucket. GitHub Actions делает format, clippy, tests, migration test, container scan, contract tests и подписанный image. Deploy сначала применяет additive migration, затем приложение, затем фоновые backfill jobs. Rollback приложения разрешён до destructive migration. Удаление или переименование столбца проходит через две версии.

RPO для managed PostgreSQL — 15 минут, RTO — 60 минут на старте. Ежедневный logical export и непрерывные managed backups копируются в отдельный региональный bucket с lifecycle 35 дней. Раз в квартал выполнять восстановление в изолированную базу и checksum ledger, snapshots и tombstones. Локальные резервные копии остаются на устройстве и не считаются облачным DR.

SLO первой версии — 99.5% успешных API запросов в месяц, p95 обычной команды до 500 мс, p95 finish до 750 мс, realtime reconnect до 10 секунд. Алерты на 5xx, pool exhaustion, migration lock, replication lag, jobs oldest age, sync reject rate, WS count и leaderboard lag. В логах request_id, user/device hash, route, latency и outcome. Не писать токены, дневник, AI prompt и полный payload. Incident runbook содержит freeze ranking, revoke device, restore database, replay projection и communication.

Ориентир пилота — два небольших VM или один managed app до измеренного отказа. PostgreSQL хранить managed. Hetzner указывает для Object Storage базовую оплату с включёнными 1 TB storage и 1 TB egress, точную сумму проверять в счёте региона и даты перед запуском. [Hetzner Object Storage](https://www.hetzner.com/storage/object-storage/)
