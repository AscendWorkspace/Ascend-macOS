# Ascend — архитектура следующего поколения

[Реализация и проверка P0, 12.12.2026](P0-verification.md). Результаты исходного аудита архива сохранены отдельно от проверки рабочих деревьев.

**Версия документации:** 0.1, 11.12.2026. **Исходная база:** Ascend macOS 0.10.1 из предоставленного архива. Это предлагаемая архитектура, не реализованный backend. Начните с [резюме](00-executive-summary.md), затем [аудит](01-current-architecture-audit.md), [целевая архитектура](02-target-architecture.md) и [roadmap](17-implementation-roadmap.md).

| Раздел | Содержание |
|---|---|
| [00](00-executive-summary.md) | Ключевые решения, ограничения и приоритеты |
| [01](01-current-architecture-audit.md) | Статический аудит текущего кода, AS-IS |
| [02](02-target-architecture.md) | Выбор архитектуры, TO-BE, дерево репозитория |
| [03](03-core-architecture.md) | Rust runtime, FFI, сборка |
| [04](04-ios-architecture.md) | iOS, таймеры, Live Activities, перенос функций |
| [05](05-backend-architecture.md) | Backend, границы модулей и транзакций |
| [06](06-database-design.md) | PostgreSQL, ER и ограничения |
| [07](07-cloud-sync.md) | Cloud sync, offline и конфликты |
| [08](08-rooms-and-realtime.md) | Rooms, ACL, presence и realtime |
| [09](09-leaderboards.md) | Рейтинги и формула очков |
| [10](10-anticheat-and-security.md) | Anti-cheat, модель угроз и инварианты |
| [11](11-authentication.md) | Аккаунты, авторизация и токены |
| [12](12-api-contracts.md) | REST/WS API и контракты |
| [13](13-infrastructure.md) | Инфраструктура и эксплуатация |
| [14](14-performance-and-costs.md) | Модель нагрузки и бюджет |
| [15](15-migration-plan.md) | Миграция без потери данных |
| [16](16-testing-strategy.md) | Стратегия тестирования |
| [17](17-implementation-roadmap.md) | Инженерные задачи P0–P3 |
| [18](18-apple-requirements.md) | Проверенные требования Apple и ссылки |
| [19](19-privacy-and-licensing.md) | GPL, GDPR и privacy |
| [20](20-risk-register.md) | Риски и самопроверка |
| [ADR](adr/README.md) | Architecture Decision Records |
| [Контракты](contracts/README.md) | SQL DDL, OpenAPI draft и транзакция XP |

## Как применять

Документы являются проектной базой для отдельных PR/AI coding agents. Перед P0 проверьте доступность и лицензию, фактическое состояние CI и Xcode; согласуйте продуктовые правила рейтинга и deployment target. Диаграммы Mermaid отображаются в GitHub/редакторах с поддержкой Mermaid. Критические решения зафиксированы ADR; изменение правил требует нового ADR, а не неявного изменения API. Все числа нагрузки/цен — модели, не измерения. Часть технических описаний и контрактов на английском; основное резюме, аудит и ключевые рекомендации на русском. Production-код не изменён.
