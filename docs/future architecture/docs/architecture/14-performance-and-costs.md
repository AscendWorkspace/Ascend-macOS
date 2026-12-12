# 14. Производительность, масштабирование и стоимость

## Решение и требования

Модель рассчитана для 100, 1 тыс., 10 тыс., 100 тыс. и 1 млн зарегистрированных пользователей. Допущения: DAU 25% зарегистрированных, 5% DAU одновременно подключены на пике, две фокус-сессии в день, половина рейтинговые. При 1 млн пользователей оценка — около 1 944 пиковых HTTP RPS и 12 500 WebSocket-подключений. Измерений реального Ascend нет; числа необходимо заменить фактической телеметрией после beta.

Базовая инфраструктура оценивается в €35–100/месяц, а для крупного масштаба — €1 500–8 000 и выше в зависимости от диска, MAU, требований HA/PITR и тарифов. Источники цен — Hetzner и Supabase; налоги, AI и команда не включены. Важнее измерить размер строк и журналов, чем заранее вводить Kafka/Kubernetes. Стоимость масштабирования может оказаться существенно выше при большом объёме истории и активной аудитории.

## Детальная техническая спецификация

Estimate as of 2026-12-11, not benchmarks. Registered N, DAU=25% N, peak connected=5% DAU (=1.25% N), average 2 focus sessions/DAU/day, 25 min, half ranked, 25s renew → 60 renewals per ranked session, ~20 sync/API requests per DAU/day plus ~4 session requests = 84 requests/DAU/day. Peak HTTP factor 8× daily mean. Room active connections assumed all peak connected as upper bound; average active room size 10, peak rooms ceil(sockets/10). Heartbeats 25s, separate from HTTP, presence not persisted. Server durable personal ops 20/DAU/day, ~0.8 KB raw each; 2 personal history rows at 1 KB, ~60 ranked segments × 0.25KB, receipts/ledger metadata ~5KB/DAU/day; roughly 38KB/DAU/day raw, 2.5× indexes/overhead => 95KB/day; change log retained 90d, segments 30d after reconciliation, permanent history and ledger 1 year+ per retention, effective steady first-year estimate 12–20MB per registered user depending retention. No camera/audio/AI logs.

| Registered | DAU | Peak HTTP RPS (avg) | Peak WS | Peak rooms | Sessions/day | DB size first year rough | Monthly infra EUR |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 100 | 25 | 0.19 (0.024) | 2 | 1 | 50 | 1.2–2 GB | 35–100 |
| 1,000 | 250 | 1.9 (0.24) | 13 | 2 | 500 | 12–20 GB | 45–150 |
| 10,000 | 2,500 | 19 (2.43) | 125 | 13 | 5,000 | 120–200 GB | 100–400 |
| 100,000 | 25,000 | 194 (24.3) | 1,250 | 125 | 50,000 | 1.2–2 TB | 400–2,000 |
| 1,000,000 | 250,000 | 1,944 (243) | 12,500 | 1,250 | 500,000 | 12–20 TB | 1,500–8,000+ |

Traffic scenario: avg 2 KiB/request roundtrip (renew small, sync larger), 84*DAU*30*2 KiB ≈ 0.12/1.2/12/123/1230 GB monthly total across rows; WS average fanout ~100 B/s per peak socket during 8h/day gives ~0.17/1.1/10.8/108/1080 GB; actual reconnect snapshots and media may dominate. DB peak writes ≤HTTP peak × 3–8 row writes plus burst, at 1M scale ~6k–16k row writes/s upper scenario; benchmark rather than infer IOPS. WS memory assumption 50–150 KiB/socket app buffers+TLS (must measure) → 0.6–1.8 GiB for 12.5k sockets before runtime/OS, use several nodes. CPU estimates are only sizing hypotheses: beta app 2 shared vCPU/2–4GB, 10k app 2–4 vCPU, 100k 2–4 app instances 4vCPU; 1M multiple 4–16 vCPU nodes with separate WS/worker. Postgres 2–4GB small, 16–64GB larger cache; storage/IO dominates many tiers. Historical retention, segments compaction and sync partition cleanup matter earlier than microservices. 20MB/user upper first-year storage can make high-scale managed DB much more expensive; verify actual row sizes and compression, backup multiplication; if growth exceeds budget shorten transient retention only after legal/product review.

## Pricing inputs (verified provider pages)

- Hetzner EU price adjustment effective 15 June 2026: CX23 €5.49, CX33 €8.49, CAX21 €10.49, CAX31 €20.99, CCX23 €85.99/month excl VAT/IPv4; official https://docs.hetzner.com/general/infrastructure-and-availability/price-adjustment/ . Use CAX21/31 arm64 if all container dependencies tested, CX x86 fallback. Add backup/IPv4/traffic extras; not implied included.
- Supabase Pro starts $25/month, includes 8GB DB disk, 100k MAU, 250GB egress; overage per pricing page, PITR starts $100/month; official https://supabase.com/pricing . Cost model uses assumed conversion $1≈€0.90 for planning, not live FX quote. €22.5 base + €10.49 app + backups/monitoring → €35–100 alpha; for PITR add ~€90+, revise. At 1M MAU, Auth overage and managed disk can exceed range; do not assume 1M registrations=MAU; use 40% MAU assumption for scenario; $0.00325 per excess MAU (~$975 for 300k excess), 12TB disk at $0.125/GB alone ~ $1500/month if quoted rate applies; add compute, HA, egress, storage and monitoring. Consider alternative managed PG price quote and separate IdP, cost gates. Price pages checked, not provisioning quotes.
- Example P2 10k: app 2× CAX31 €42 + managed DB/storage €60–180 + PITR/backup/metrics €50–150 = ~€150–370. For 100k+ workload, partitioning and retention optimization may lower storage; high availability/replica and service staff not free. VAT, Apple developer membership, domain/email, AI provider usage, on-call, legal and support excluded. If AI Gateway enabled, per-user budget, hard monthly spend cap and token accounting; AI expenses modeled separately from core service.

## Scale gates

Benchmark with synthetic 1y history, 20/200/2000 peak RPS and 125/1250/12500 WS; sustained p95 breaches, CPU >70% or pool >80%, replication lag >5s, outbox >60s, disk >70%, memory per socket measured. First optimize query plans, indexes, batch/partition, compact segments, then vertical scaling, then second API node/LB; introduce Redis only for distributed presence/fanout or measured rank read bottleneck; split worker if queue latency interferes. Re-estimate with actual DAU, adoption, retention, cost per DAU every release. No claim these tiers can serve load without tests.
