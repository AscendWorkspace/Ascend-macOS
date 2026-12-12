# PostgreSQL и SQLite

В PostgreSQL различать auth principal, личную реплику и серверную игру. UUID пользователя создаёт сервер, UUID личных сущностей создаёт устройство; адрес личного объекта всегда включает owner. Денежных или дробных floating-point счётчиков в рейтинге нет. Все instant — timestamptz, гражданские дни — date, отображаемый регион — IANA zone. Ниже проект схемы для первой версии.

```mermaid
erDiagram
 USERS ||--o{ IDENTITIES : links
 USERS ||--o{ DEVICES : owns
 DEVICES ||--o{ AUTH_SESSIONS : authenticates
 USERS ||--|| SYNC_HEADS : serializes
 USERS ||--o{ PERSONAL_ENTITIES : owns
 USERS ||--o{ RECEIPTS : issues
 SYNC_HEADS ||--o{ CHANGES : orders
 USERS ||--o{ ROOM_MEMBERS : joins
 ROOMS ||--o{ ROOM_MEMBERS : admits
 ROOMS ||--o{ ROOM_SESSIONS : schedules
 ROOMS ||--o{ ROOM_EVENTS : orders
 USERS ||--o{ FOCUS_SESSIONS : starts
 ROOM_SESSIONS o|--o{ FOCUS_SESSIONS : groups
 SEASONS ||--o{ FOCUS_SESSIONS : bounds
 FOCUS_SESSIONS ||--o{ XP_LEDGER : grounds
 SEASONS ||--o{ LEADERBOARD_ENTRIES : projects
```

**Словарь.** PK указаны первыми. FK к users означают владельца или субъекта; составные FK сохраняют tenant. Для дочерних пользовательских таблиц использовать каскад при контролируемом удалении, для ссылок на активные общие объекты — RESTRICT до доменного перехода. Индексировать FK со стороны поиска. Изменения схемы — additive + backfill с checkpoints; каждое изменение личного объекта пишет change и receipt в той же транзакции.

| Таблица | Поля и ограничения | Кто пишет, доступ и миграция |
|---|---|---|
| users / profiles | users(id uuid PK,status text,created_at ts); profiles(user_id PK/FK,alias text,rank_opt_in bool,rev bigint). Ограничить длину alias, список статусов, rev ≥0 | Identity и Profiles; публичное представление только для opt-in. Своя строка users сериализует соревновательные команды |
| identities | (issuer text,sub text) PK,user_id FK. Индекс user_id | Identity связывает после повторного входа. Email не unique идентичность |
| devices / auth_sessions | devices(id uuid PK,user_id FK,revoked_at ts?,label text); auth_sessions(id uuid PK,device_id FK,family uuid,token_hash bytea UNIQUE,parent_id FK?,used_at ts?,expires_at ts,revoked_at ts?). Индекс family, UNIQUE(parent_id) | Identity блокирует family при ротации; потомок ровно один. Каскад device, ограниченное хранение истёкших хешей на период детекции |
| sync_heads / changes | user_id PK/FK,head bigint,epoch uuid; changes(user_id,rev bigint) PK,op_id uuid,delta jsonb,at ts. rev>0, индекс at для compaction | Sync держит head lock до commit; delta может содержать несколько сущностей одной атомарной операции. Один поток на аккаунт |
| receipts | (user_id,id uuid) PK,kind text,request_hash bytea,result jsonb,created_at ts. CHECK длины digest=32 | Квитанция в той же транзакции, что и запись; короткий результат без приватных текстов. Проверять актуальное право чтения при повторе |
| personal_entities | (user_id,id uuid) PK,kind text,rev bigint,payload jsonb,deleted_at ts?,origin text. Индекс (user_id,kind,id). CHECK version>0, фиксированный набор kind, type-specific schema в приложении | Владелец через Sync. Skill, quest (including recurring), plan, target, checkin, personal_session и приватные настройки. UUID детерминирован для date-keyed v1 данных в namespace профиля. Архив/удаление сохраняет резервирование id |
| personal_edges | (user_id,kind,child,parent) PK, составные FK (user_id,child/parent) → personal_entities, CHECK child<>parent. Индекс в обратном направлении | Валидатор типа и обход DAG под head lock, включая skill_id квеста и ссылки сессии. Отделить рёбра от вложенных массивов при импорте. История сохраняет архивированные цели |
| rooms | id uuid PK,owner_id FK,visibility text,state text,title text,seq bigint,expires_at ts?,capacity int. Индекс (visibility,state,id), CHECK capacity 1..50, seq≥0 | Room lock на любые переходы. Для действующей комнаты владелец ровно один, его членство обязательно. Owner определяется только owner_id |
| room_members / room_invitations | (room_id,user_id) PK,role text,status text,joined_seq bigint,left_seq bigint?; invites(id uuid PK,room_id FK,digest bytea UNIQUE,expires_at ts,remaining int≥0,target_user FK?). Индексы по user/status и digest | Owner/модератор под блокировкой комнаты. Ban сохраняется. Каскад при финальном purge комнаты |
| room_sessions / room_events | id uuid PK,room_id FK,starts_at ts,ends_at ts,state text, CHECK ends_at>starts_at; events(room_id,seq) PK,kind text,payload jsonb,at ts. UNIQUE открытый общий интервал на комнату | Членство и переход пишут событие атомарно. Удалять приватный payload по сроку хранения; seq монотонен |
| seasons / focus_sessions / xp_ledger | См. DDL ниже; добавить room_session_id nullable FK для совместной практики. Индексы (user_id,started_at), (season_id,user_id), (day,user_id) | Sessions/Progression. Ledger зафиксирован; reversal содержит причину в moderation action. Исторический локальный импорт идёт только в private namespace |
| leaderboard_entries | (generation,season_id,scope_id,user_id) PK,points bigint,rank bigint,as_of ts. Индексы по (generation,season_id,scope_id,rank,user_id) и user. Scope UUID глобального списка фиксирован | Read model. Построить следующее поколение и переключить указатель в одной транзакции. При удалении пользователя немедленно исключить из выдачи |
| moderation_actions / audit_logs | id uuid PK,actor FK?,subject FK?,kind text,reason_code text,case_id uuid,at ts; audit_logs(id uuid PK,actor FK?,action text,target uuid?,request_id uuid,at ts). Индекс case_id/at, request_id | Scoped moderator/admin. Свободные доказательства отдельно с TTL и ограниченным доступом; при удалении минимизировать идентификаторы по политике |
| jobs | id uuid PK,kind,key text UNIQUE,payload jsonb,available_at ts,lease_until ts?,attempt int≥0,state text. Индекс доступных заданий | Вставка в доменной транзакции. Исключить секреты и пользовательские тексты из payload |

Курсор клиента хранится в SQLite на профиль/поток; таблица серверных sync_cursors не нужна для корректности при фиксированной retention. Ачивки и аналитика выводятся из истории. Отдельная таблица нужна при появлении вручную присуждаемых наград.

### Исполнимый фрагмент схемы

Фрагмент рассчитан на пустую PostgreSQL; служит основой migration test. Идентификатор сезона выдаёт сервер, приложение закрывает старт, если окно закончится после границы сезона. Для привязки отмены к той же сессии используется составной FK.

```sql
CREATE TABLE users (
  id uuid PRIMARY KEY,
  status text NOT NULL CHECK (status IN ('active','suspended','deleting')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE seasons (
  id uuid PRIMARY KEY,
  season_window tstzrange NOT NULL CHECK (NOT isempty(season_window) AND lower_inc(season_window)
    AND NOT upper_inc(season_window) AND NOT lower_inf(season_window) AND NOT upper_inf(season_window)),
  rule_version integer NOT NULL CHECK (rule_version > 0),
  EXCLUDE USING gist (season_window WITH &&)
);
CREATE TABLE focus_sessions (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES users,
  season_id uuid NOT NULL REFERENCES seasons,
  started_at timestamptz NOT NULL,
  due_at timestamptz NOT NULL,
  expires_at timestamptz NOT NULL,
  status text NOT NULL CHECK (status IN ('active','finished','expired','cancelled')),
  CHECK (started_at < due_at AND due_at < expires_at)
);
CREATE UNIQUE INDEX one_active_focus ON focus_sessions(user_id) WHERE status='active';
CREATE TABLE xp_ledger (
  id uuid PRIMARY KEY,
  session_id uuid NOT NULL REFERENCES focus_sessions,
  delta integer NOT NULL,
  reverses uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (session_id,id),
  UNIQUE (reverses),
  FOREIGN KEY (session_id,reverses) REFERENCES xp_ledger(session_id,id),
  CHECK ((reverses IS NULL AND delta=1) OR (reverses IS NOT NULL AND delta=-1))
);
CREATE UNIQUE INDEX one_award ON xp_ledger(session_id) WHERE reverses IS NULL;
```

Под READ COMMITTED брать замки в порядке room (если есть), user, session; после получения заново читать состояние и серверное время. Сначала закрыть просроченную active, затем применить переход. Рабочая роль sync не имеет INSERT на ledger. Выдача/отмена через ограниченный интерфейс с проверкой исходного положительного гранта и предмета дела. Проверять, что reversal ссылается на грант, а не на другую отмену. Вариант апелляции без изменения ledger — снять временное скрытие; для отмены окончательной ошибочной компенсации нужна отдельная контролируемая корректировка с собственным уникальным case_id и аудитом.

**Локальная v2.** Одна SQLite на личный профиль, сохранить существующие таблицы, добавить cloud_base(kind,id,rev,payload), outbox(op_id PK,account_scope,seq UNIQUE,base_rev,kind,body,state), sync_state(stream PK,cursor,epoch), conflicts(op_id PK,local,remote). Проектируемая транзакция Repository сохраняет локальную мутацию и outbox одним соединением; запись checkpoint таймера не создаёт облачного события. Резервную копию v1 держать отдельно до сверки и согласия на очистку.
