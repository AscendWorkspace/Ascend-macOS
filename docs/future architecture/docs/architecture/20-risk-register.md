# 20. Реестр рисков и повторная проверка

Шкала вероятности/влияния: L/M/H. Это проектная оценка, не измеренная частота.

| ID | Риск | Вероятность / влияние | Mitigation / gate | Residual |
|---|---|---|---|---|
| R01 | GPL/App Store конфликт | M/H | A01 до distribution, legal opinion + rights inventory | release blocked |
| R02 | iOS process/background incompatibility | H/H | runtime/FFI, countdown timestamp, real device tests | strict foreground only |
| R03 | Валидный bot/unattended timer | H/M | caps, online segments, anomaly review, no claim of proof | невозможно исключить |
| R04 | Offline forged XP reaches rank | M/H | separate schema/use case, negative tests | implementation defect only |
| R05 | Double finish/concurrent quota | M/H | user guard + partial unique + ledger unique + receipt | deadlock retries |
| R06 | Sync lost update/delete resurrect | M/H | CAS, tombstone, snapshot/rebase, conflict copy | manual resolution |
| R07 | Data loss migration | M/H | v1 backup, hash/count, crash tests, no downgrade | device storage failure |
| R08 | Auth takeover/token replay | M/H | OIDC verification, refresh rotation, Keychain, MFA/admin | compromised account |
| R09 | Private room data leak | M/H | authorize subscribe AND fanout, revoke, ACL tests | race/bug |
| R10 | Privacy leak through AI/push/logs | M/H | explicit consent, redact, no raw sensors, lock screen privacy | endpoint compromise |
| R11 | 574MB Whisper model memory/thermal | H/M | Speech fallback, smaller model PoC, no default download | unsupported devices |
| R12 | Excessive DB growth/WS fanout | M/H | quotas, retention, partitions, load tests, scale gates | provider bill |
| R13 | FamilyControls entitlement denied | M/M | optional feature, no launch dependency | fewer focus features |
| R14 | AI OAuth/provider compatibility | M/H | supported API terms verified; optional BYOK | provider policy changes |
| R15 | Rank perceived unfair on lock screen | H/M | personal fallback, explicit foreground ranked rules; research beta | product compromise |
| R16 | Restore resurrects deleted accounts | M/H | deletion registry outside restore scope, erase replay | operational error |
| R17 | Incomplete dependency/license/CVE review | H/H | cargo deny/audit + SBOM + legal gate | unknown vulnerabilities |
| R18 | Wrong cost/traffic assumption | H/M | instrument DAU/MAU, actual provider quotes, budget alerts | variability |

## Self-review of the design

- A single universal `GameState` server aggregate would allow trust confusion and heavy history scans; rejected. Shared pure rules only, rank has own domain.
- Lease expiry cannot prove continuous work; do not credit tail/gaps; user can still legitimately leave phone idle. Product label «server-observed», not «verified study».
- Server timestamps and unique operation IDs alone don't prevent races; lock per user, partial unique active, transactional ledger + projection. Terminal retry returns original result. No client difficulty.
- Global serial sequence can skip uncommitted changes; use per-user/per-room revision allocated under lock with ordinal. Snapshot watermark and staged apply required. Expired cursor rebase, no stale replay resurrection.
- Room owner disconnected isn't owner left; durable membership distinct presence, restart recovers state, no WS per-second tick. Server authorization on fanout closes leakage race.
- Account deletion and room ownership may violate lock order; mark account disabled then cleanup with room→user order. Restore must replay deletion registry. Privacy default no journals/sensors/AI tokens in cloud.
- Redis not source of rank, tie ordering documented; avoid premature distributed stack. Postgres costs at 1M can be high; benchmark, compact transient logs and make budget gate.
- GPL licensing remains actual blocker, not solved by technical separation; professional review. Current app code remains unchanged.

## Непроверенные условия перед началом реализации

Статический обзор не заменяет полную построчную ревизию, threat-model review другой командой, device builds, runtime tests, performance measurements, legal advice. SQL и OpenAPI ниже — проектные примеры, не проверены живым PostgreSQL/OpenAPI validator. Полный каталог транзитивных лицензий/уязвимостей, точные API availability, provider terms и реальные quotes — задачи A01/A02/A07/A21. Выбранные product defaults (iOS 26+, 25s/75s leases, 5–120min, 120 ranked pts/day, 50 room members, 90d tombstones) требуют одобрения автора, не факты текущего кода. Перед P2 принять явное решение о ranked lock screen: строгий foreground-only либо менее достоверная модель с ограничениями; текущий проект выбирает первое. Никаких обещаний стопроцентного античита.
