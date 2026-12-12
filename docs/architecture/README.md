# Архитектура Ascend

Эта директория содержит аудит репозитория на commit `24fca03`, целевую архитектуру, модели данных, требования Apple, threat model и план миграции.

| Документ | Назначение |
|---|---|
| [00 Executive summary](00-executive-summary.md) | решения и порядок |
| [01 Audit](01-current-architecture-audit.md) | факты по текущему коду |
| [02 Target](02-target-architecture.md) | границы доверия и repository |
| [03 Core](03-core-architecture.md) | runtime и FFI |
| [04 iOS](04-ios-architecture.md) | platform adaptation |
| [05 Backend](05-backend-architecture.md) | modular monolith |
| [06 Database](06-database-design.md) | PostgreSQL, SQLite, DDL |
| [07 Sync](07-cloud-sync.md) | OCC, outbox, cursors |
| [08 Rooms](08-rooms-and-realtime.md) | membership and WS |
| [09 Leaderboards](09-leaderboards.md) | ranked ledger |
| [10 Security](10-anticheat-and-security.md) | trust boundaries |
| [11 Auth](11-authentication.md) | Apple identity and sessions |
| [12 API](12-api-contracts.md) | HTTP and WS contracts |
| [13 Infrastructure](13-infrastructure.md) | deployment and SLO |
| [14 Costs](14-performance-and-costs.md) | scale model |
| [15 Migration](15-migration-plan.md) | data-preserving steps |
| [16 Testing](16-testing-strategy.md) | invariants and test plan |
| [17 Roadmap](17-implementation-roadmap.md) | P0–P3 engineering tasks |
| [18 Apple](18-apple-requirements.md) | iOS 27 and distribution |
| [19 Privacy](19-privacy-and-licensing.md) | GPL, GDPR and data map |
| [20 Risks](20-risk-register.md) | remaining risks |

Key decisions are recorded in [ADR](adr/).
