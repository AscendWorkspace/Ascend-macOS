# Реестр рисков

| Риск | Вероятность / эффект | Контроль и триггер |
|---|---|---|
| App Store/GPL несовместимость | средняя / высокая | legal review, clean dependency notices, TestFlight gate |
| Локальное изменение истории | высокая / средняя | ranked ledger принимает только server session, tamper E2E |
| Race при finish или refresh | средняя / высокая | DB locks, unique constraints, concurrency tests |
| Потеря outbox при повреждённой БД | низкая / высокая | atomic WAL backup, staging restore, export prompt |
| Несовместимый schema/client | средняя / высокая | additive migrations, min version, contract fixtures |
| Ложное anti-abuse решение | средняя / высокая | hold, manual review, appeal, no camera evidence |
| WS fan-out expense | средняя / средняя | no per-second timer, seq replay, thresholds |
| Privacy leak through AI/rooms | средняя / высокая | allowlist, local default, ACL replay check, logs redaction |
| iOS background termination | высокая / средняя | monotonic foreground, planned ends_at, pending receipt |
| Слишком ранняя инфраструктура | средняя / средняя | modular monolith, measured promotion thresholds |
| Серверная потеря или corruption | низкая / высокая | managed backup, quarterly restore, RPO/RTO drill |
| Владелец комнаты исчез | средняя / средняя | explicit successor, archive fallback |

Неполностью устранимое ограничение продукта — сервис подтверждает использование разрешённого таймера и последовательность серверных команд. Он не подтверждает обучение, качество результата или присутствие человека в реальном мире. Это свойство продукта должно быть видно в правилах рейтинга и пользовательском интерфейсе.
