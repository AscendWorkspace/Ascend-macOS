# 09. Рейтинговая система

## Решение и требования

Ввести только два показателя: существующий личный XP и Ranked Points. Последний рассчитывается сервером по подтверждённым интервалам сетевой сессии. Предлагаемые правила v1: сессия от 5 до 120 минут, минимум 300 подтверждённых секунд, одна рейтинговая единица за минуту до 120 в сутки UTC. Сложность пользовательского квеста, привычки и исторический XP не влияют на рейтинг. Формула с целочисленным milli-point учитывает накопленное время, исключая преимущество от округления при дроблении.

В первой версии — недельные глобальный и комнатный рейтинги с добровольным участием. При равных очках пользователи делят место, порядок отображения детерминирован. PostgreSQL хранит журнал и транзакционную проекцию; Redis допустим только как производный кеш. Корректировки — отрицательные записи в журнале, не ручная перезапись очков. Правила требуют продуктового подтверждения.

## Детальная техническая спецификация

Personal XP: current practice/quest mechanics, self-reported/manual/offline/legacy, never public ranking. Ranked Points: server-observed eligible intervals, UTC day cap, immutable ledger. No extra Verified/Team/Seasonal XP balance. Verification is metadata; team and seasonal views aggregate same ranked ledger when introduced. Avoid calling points proof of productivity. Opt-in pseudonym, privacy toggle, hide users who opt out or are suspended from public leaderboard immediately; allow personal-only account. No prizes or high-stakes claims at MVP.

## Proposed rules v1 (product calibration required)

Online 5–120 minute session duration; no points until ≥300 confirmed seconds total, 1 point/confirmed minute up to 120 per UTC day (milli-points for integer calculation). Same global daily quota across skills/devices/rooms; no user difficulty multiplier, custom quest bonus, habit check, AI plan, legacy XP. Server intervals split at UTC midnight; daily counters in chronological finish order under user lock, cap across simultaneous retries; session finish eligibility threshold evaluated total. Define cumulative daily award `floor(min(total_confirmed_seconds,7200)*1000/60)`; delta after update minus before, invariant ≤120000/day, integer division avoids split rounding advantage. Threshold prevents tiny sessions, but user can still leave device unattended; no claim to evaluate quality. Quota and thresholds versioned, transparent UI, version frozen at session start; quota policy changes only at period boundary, not mid-UTC-day. Daily cap under server UTC timezone may feel unfair in some regions; explain UTC in UI. Reversals reduce displayed score but do not refund consumed daily quota to prevent repeated farming. Suspicious activity flagged, not automatic permanent ban on single signal.

Start with global and room weekly board, same points from eligible sessions; room score is subset of global ledger where session belonged to room at award time. Friends/teams/categories and season archives P3; category can be user-controlled so do not award multipliers. Period UTC ISO Monday, no destructive resets; separate scope/period keys. Equal scores share rank (`1 + number of strictly greater scores`), deterministic list order score DESC, user_id ASC for ties; rank number distinct from ordinal. Historical snapshots frozen at cutoff but corrections produce versioned amendments. Personal level not used as public tie-breaker.

## Storage / queries

PostgreSQL ledger truth, `rank_daily` cap counter + `leaderboard_entries` projection (same transaction for weekly global/room MVP), worker for additional scopes. Indexed `(scope_type,scope_id,period_start,points_milli DESC,user_id)`. Top via keyset pagination (score,user_id); self query by PK, rank count higher via index (may still scan many entries), neighbors around tuple with reverse/forward keyset; room membership ACL check. Friends list join once introduced; not separate leaderboard per user until usage warrants. Redis ZSET excellent O(log N) updates/rank but tie policy needs care (ZREVRANK is ordinal, not competition rank), cache only, project idempotently absolute score with version, never increment blindly on duplicate outbox event. Materialized views good for periodic reports but full refresh and lag; use incremental table for MVP. At millions of users, exact rank count may be costly: periodic snapshot ranks or histogram buckets + indexed within bucket, Redis ordinal if UI explicitly uses ordinal; expose as-of timestamp and choose after benchmarks. No misleading exact near-realtime claim if cached. At season end build snapshots from ledger, reconcile sums, compare projection versions, repair rebuild into shadow table and atomic switch. Suspensions remove eligibility projection without deleting source; reinstatement recomputes; corrections negative ledger delta references original award, unique correction per original + action_id, ensure sum reversed ≤ original. Legal deletion handled separately, no ordinary client delete.

```mermaid
flowchart TD
 A[Finish online session] --> B[Lock user and session]
 B --> C{Eligible intervals >= 5 min?}
 C -->|no| D[Close without score]
 C -->|yes| E[Split by UTC day; update cap counter]
 E --> F[Insert unique ledger award + version]
 F --> G[Update global/room weekly projection]
 G --> H[Commit receipt + outbox]
 H --> I[Public read with opt-in/moderation filter]
```

No leaderboard row updates from sync API. API response contains breakdown, rule version, observed vs personal minutes, points and reason; denial may still allow save personal session. Display on/offline cached rank marked time, privacy settings and appeal flow.
