# 07. Облачная синхронизация

## Решение и требования

Локальные изменения сначала надёжно записываются вместе с очередью отправки в SQLite. При подключении клиент передаёт типизированные операции с op_id и базовой ревизией; сервер атомарно проверяет права, конфликт и инварианты, затем пишет результат, квитанцию и журнал изменений. Клиенты получают дельты по курсору и применяют их вместе с новым курсором в одной локальной транзакции.

Не используется пересылка всей SQLite и автоматический last-write-wins. При конфликте изменения сохраняются для ручного выбора; устаревшие правки после удаления не воскрешают сущность. По истечении срока хранения tombstones клиент получает снимок и повторно согласует ожидающие изменения. Неподтверждённое облаком личное состояние доступно офлайн, но не является рейтинговым.

## Детальная техническая спецификация

State-based upload simpler but lost updates and no provenance; full event sourcing costly migration/replay; CRDT good for simultaneous text editing but complex DAG/delete/semantic validation and no live collaboration requirement. Choose typed ops with CAS, server change log + snapshot, transactional outbox. State payloads allowed for personal bounded entity writes, never ranked. Personal server is authority for accepted revisions, client optimistic overlay not a trusted score. Device authenticated, per-user scope and per-op UUID; no user_id accepted as authority.

```mermaid
sequenceDiagram
 participant M as Mac local SQLite
 participant S as API / PostgreSQL
 participant I as iPhone SQLite
 M->>M: mutation + outbox transaction
 M->>S: push op_id, base_rev, payload
 S->>S: lock user; validate; write entity + receipt + change
 S-->>M: accepted rev + canonical state
 I->>S: pull(cursor)
 S-->>I: ordered changes + next cursor
 I->>I: apply changes + cursor atomically; rebase pending
```

1. Initial auth registers device; if existing local profile, explicit import or separate fresh account. Download consistent snapshot with snapshot_id, high-watermark, schema, pagination; stage in temp DB, verify manifest/hash/counts, then atomically switch; keep pending/unsynced local data and old DB until verified. Snapshot expiry restarts transfer. Cloud has stable server profile namespace. Never merge by display name/email alone.
2. Local transaction saves entity and outbox `{op_id,kind,id,base_rev,body,dependencies,created_at_local,schema}`. Use confirmed base + overlay. Collapse drafts only before transmission; once sent body immutable. Dependencies sorted, batch ≤100 ops/1 MiB, max 20 request/s/account initially. Each op atomic, batch can partially succeed; graph edits involving multiple nodes/edges use a bounded single domain command and validate whole DAG. Server returns per-op receipt. Lock user guard, check identical hash, CAS, authorization and schema; increment rev only for applied mutation, store canonical changes in same tx. Same op/hash returns original result; changed body → 409; no ambiguous retry.
3. Pull cursor ordered `(rev,ordinal)`, opaque scoped cursor and high watermark. Apply rows + cursor in same SQLite transaction; if local pending touches same entity preserve overlay and mark conflict. Outbox ack may arrive before pull; acknowledge only after canonical state installed or corresponding change confirmed. Backoff with jitter, foreground sync on resume and network regain, push notification hint only; no guaranteed background scheduling.
4. Tombstones prevent resurrection; delete-wins for stale updates, recover as new ID with user consent. Keep 90 days initially; device offline longer than retention returns `cursor_expired`, new snapshot + rebase. Permanent receipts for business-critical create/finish ids or compact dedup registry; ordinary receipt TTL aligned with accepted offline replay window and reject operations from expired device epoch unless reconciled. Never expire ranked uniqueness.
5. Revoked device receives 401/403; local pending kept encrypted, no silent upload to new account. Logout explicit sync/export/retain local-only choices, wipe tokens/account cache if requested; independent per-user DB and Keychain namespaced. Corrupt local DB: integrity check, restore backup or rehydrate cloud, preserve outbox/export if readable. No sync of raw SQLite, WAL or secrets.

```mermaid
stateDiagram-v2
 [*] --> Pending: local commit
 Pending --> Sending: network
 Sending --> Pending: retryable / lost response
 Sending --> Confirmed: receipt + canonical
 Sending --> Conflict: stale revision
 Sending --> Rejected: invalid / forbidden
 Conflict --> Pending: explicit rebase new op ID
 Rejected --> Pending: corrected new op ID
 Confirmed --> [*]
```

## Entity policies

| Entity | Policy / conflict |
|---|---|
| Profile | field patch CAS; public avatar/display separate; preserve both versions on overlap |
| Skills/edges | stable IDs, graph command atomic, CAS; server cycle/reference checks, delete tombstone |
| Quests/dependencies/steps | CAS patch with graph; concurrent disjoint changes can rebase, same field conflict; no hard-delete history parent |
| Daily quests | completion recorded as a personal session, unique by quest and local day; idempotent receipt, no duplicate XP; conflicting quest edits use explicit revision checks |
| Daily plans/weekly targets/checkins | logical key user+day/week+skill; CAS; preserve local drafts; timezone declared |
| Personal sessions/XP | append immutable IDs + historical rewards; per-user consistency; corrections typed; provenance personal/local/legacy only, no ranked |
| Ranked sessions/ledger/achievements | read-only server projection; never push personal amount; achievements derived by scope |
| Analytics | derive from accepted/pending history, no sync aggregate |
| Journal | local default; optional E2EE ciphertext with per-entry revision, conflict preserve both; P3 key recovery design |
| Settings | allowlisted shared preferences CAS; camera, focus tokens, notifications, secrets device-local |
| AI history | local-only default; opt-in export; not necessary cloud feature |
| Avatar | optional object storage direct signed upload, validated size/MIME, profile rev; moderation |
| Rooms/members | online server API only, cache snapshots; no offline write |
| Leaderboards | server read-only, cached timestamp, no personal data unless opt-in |

## Scenarios

Mac edits skill at rev 10, iPhone edits same at 10: first accepted at 11, second conflict canonical + proposed; user chooses merge/new op base 11. If title vs domain disjoint client can propose rebase but server still validates. Mac deletes quest while iPhone offline completes it: personal record remains local, server tombstone rejects mutation; UI offers restore/copy as new entity or export, never resurrect or grant points. Concurrent personal session completion from two devices uses UUID receipts and habit natural key, ambiguous manual overlapping practice remains personal with warning; ranked single active enforced independently. Offline months: snapshot rebase; no replay old ranked operations. Lost response after commit: same op receipt, no second grant. Timezone: personal day is explicit IANA zone + captured date, historical immutable; changing zone applies future personal day only. Ranked always UTC server segments, no timezone exploit.

## Private data

TLS + encrypted volume/backups, private scoped access. E2EE later: per-account random key, authenticated encryption per entry with AAD user/entity/version, wrapped key for authorized devices and recovery secret, key rotation/revocation, loss recovery disclosure. Server cannot search/decrypt or use diary for AI unless explicitly shared by client. No homemade cryptography; design review before release. Default never sync camera frames, raw mic, app/site activity, Screen Time tokens, AI credentials, journal, health-like check-ins unless separate opt-in (default local). Sensitive notes excluded from logs and push payloads.

## Поведение функций офлайн

| Функция | Без сети | При подключении |
|---|---|---|
| Навыки, дерево, создание/редактирование квестов | полностью доступны | локальные операции отправляются по очереди |
| Завершение квеста, привычки, личная сессия | доступны, личный XP начисляется локально | синхронизируется личная история, не рейтинг |
| Дневник | доступен локально | по умолчанию не отправляется |
| Аналитика | локальные данные и pending overlay | пересчитывается после canonical changes |
| Ranked-сессия | старт запрещён; существующая lease истекает | возобновление с новой lease, без начисления за пропуск |
| Рейтинг | последний кеш с датой обновления | обновляется серверной проекцией |
| Комнаты | кеш карточки и ранее доступных данных, без новых действий | новая проверка ACL и подписка/снимок |
| AI | недоступен для online provider; локальные черновики доступны | запрос только после явного действия |
| Резервное копирование | локальная копия доступна | облачная копия личных данных через sync, не сырая SQLite |

Интерфейс: offline — ненавязчивый индикатор «Сохранено на устройстве»; connecting/syncing — статус без блокировки; pending — запись ещё не подтверждена сервером; confirmed — принятая ревизия; conflict — сравнение локального и серверного вариантов; rejected — причина и сохранённый локальный черновик; error — повторить или экспортировать. В рейтинге неподтверждённые очки не показывать как начисленные.
