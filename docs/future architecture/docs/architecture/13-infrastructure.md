# 13. Инфраструктура и DevOps

## Решение и требования

Первая production-версия размещается в регионе ЕС: небольшой сервер приложения, управляемый PostgreSQL, HTTPS и отдельное резервное копирование. Docker Compose подходит для локальной разработки и небольшой инсталляции; staging изолирован. Миграции БД выполняются отдельной ролью по стратегии expand-contract, без разрушительных автоматических изменений при запуске. Масштабирование — по измеренным задержкам, CPU, использованию памяти, очередям и диску.

Целевые показатели: beta 99,5% доступности, после резервирования P2 — 99,9%; p95 чтения менее 250 мс, записи менее 500 мс. Это проектные SLO, не результаты измерений. Для P2 предусматриваем PITR с RPO до 15 минут и RTO до часа; резервные копии регулярно проверяются реальным восстановлением. Секреты, приватное содержимое и токены не попадают в логи.

## Детальная техническая спецификация

EU region, one app node + managed PostgreSQL with encrypted backups and private networking if provider supports; staging separate credentials/DB, local Docker Compose (app + Postgres + mock APNs/IdP), production small VM/container with reverse proxy TLS, systemd or Compose, no Kubernetes. Managed DB reduces patching/backup toil; self-host PostgreSQL on separate VM only if team can restore and monitor reliably, with explicit risk acceptance. Start using managed service with restore capability; daily backups alone do not satisfy tight RPO, choose PITR or WAL archive where required. Object store only avatars/short-lived snapshot/export and backups; separate access keys and private buckets. No public raw DB port. Infrastructure as code Terraform/OpenTofu after stable choices; remote state encrypted, secrets outside Git. Backup includes database and configuration but not raw access token; keys protected by KMS/secret store, separate environments; rotate signing/APNs/IdP credentials.

```mermaid
flowchart TD
 C[macOS/iOS] -->|TLS| E[Reverse proxy / rate limit]
 E --> A[Axum API + WS]
 A --> P[(Private PostgreSQL)]
 W[Worker process] --> P
 W --> AP[APNs / email]
 A --> O[Private object store]
 P --> B[Encrypted offsite backups / PITR]
 A --> M[Metrics / logs / traces]
 W --> M
 P --> M
 CI[GitHub Actions] --> R[Signed container registry]
 R --> A
```

GitHub Actions build pinned Rust toolchain + MSRV, cargo fmt/clippy/test locked, cargo audit/deny and SBOM; macOS Xcode 27.2 build + simulator tests and physical device release gate; signed CI artifacts, immutable image digest, environment approval for prod. OIDC short-lived deploy credentials, no secrets exposed to fork PR. Run PostgreSQL migrations via separate role, expand-contract: add nullable columns/index concurrently where appropriate, deploy compatible app, backfill batched, enforce constraints later; rollback app while schema additive, irreversible data transformation requires verified restore and explicit release gate. Never automatic destructive migration on app boot. Rolling 2 nodes at growth stage; WS clients reconnect with sequence; old API compatible through migration window. Staging sanitized synthetic data, not production journals.

SLO proposals: early beta 99.5% API monthly availability (single node), P2 production 99.9% if redundant nodes/DB; p95 read <250ms, write <500ms regional, room durable event <1s p95, sync ack <1s for typical small batch; not guarantees before load test. RPO ≤24h initial beta, P2 ≤15min PITR/WAL archive; RTO ≤4h beta, ≤1h P2. Daily encrypted backup + PITR for P2; weekly restore validation automated, monthly manual exercise including schema/ledger reconciliation. Alert disk >70%, CPU >70% sustained, pool saturation, DB lock waits/p95, outbox age >60s, sync rejection rates, websocket queue, auth failures, clock drift, backup age. Structured logs redacted; metrics request class/latency/size not user text; traces sample low volume and strip headers. Crash reports opt-in, no private text. Incident runbook: declare severity, isolate bad deploy/revoke credentials, disable ranked awards feature flag while preserve personal offline, restore database to isolated instance and reconcile ledger/receipts, communicate and evaluate GDPR notification obligations, postmortem. Keep auditable admin corrections; no direct SQL manual score changes without controlled procedure.
