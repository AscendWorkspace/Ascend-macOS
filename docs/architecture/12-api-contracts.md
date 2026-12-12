# Внешние контракты v1

HTTPS JSON для коротких явно разрешённых команд. REST легко проверять через fixtures и URLSession, хорошо поддерживает cache validators и контролируемые повторы. gRPC дал бы кодогенерацию, но усложнил бы отладку и web-клиенты. GraphQL полезен для произвольных выборок, добавляет контроль стоимости и field ACL. Приватный stdio Command никогда не десериализуется сервером.

Все пути ниже относительно /v1. Bearer с bound device после входа. В таблице U, D, Q, O, S, R, I, H — сокращённые примеры opaque ID; в JSON schema проверять UUID, timestamp RFC3339 UTC, ограниченные enum и длины. Для всех изменяющих команд Idempotency-Key UUID, в sync операция имеет собственный op_id. Для конфликтующих обновлений If-Match с ревизией ресурса или base_rev внутри операции. Ответ ошибки {"code":"revision_conflict","request_id":"…","current_rev":12}. Скрывать тела чужих объектов. Результат с тем же ключом и hash после повторной ACL-проверки возвращает тот же outcome. Смена тела — 409 key_reused.

| Метод и путь | Пример входа | Успех |
|---|---|---|
| POST /auth/challenges | {} | 201 {challenge_id,nonce,state,expires_at} |
| POST /auth/apple | {challenge_id,code,identity_token,label:"iPhone"} | 201 {user_id,device_id,access_token,refresh_token,expires_in:600}; новая установка зарегистрирована |
| POST /auth/refresh | {refresh_token,refresh_request_id} | 200 новая пара; без bearer |
| GET /devices; DELETE /devices/D | текущий principal, при отзыве свежий вход | список собственных устройств; 204, прекратить подписки |
| POST /sync/snapshots | {schema:1} | 201 {snapshot_id:H,head:120,pages:3,digest,expires_at} |
| GET /sync/snapshots/H/pages/1 | тот же scope | 200 {items,next_page}, неизменяемая страница |
| POST /sync/operations | {ops:[{op_id:O,kind:"quest.rename",id:Q,base_rev:8,title:"Практика"}]} | 200 {results:[{op_id:O,status:"confirmed",rev:121}]} |
| GET /sync/changes?after=cursor&limit=100 | курсор из snapshot или pull | 200 {changes:[{rev:121,op_id:O,kind:"quest.updated",entity:{…}}],next,has_more,watermark} |
| POST /focus-sessions | {mode:"ranked",room_session_id:null} | 201 {id:S,status:"active",started_at,due_at,expires_at,rule_version} |
| GET /focus-sessions/current | principal | 200 {session:null} либо открытая серверная сессия |
| POST /focus-sessions/S/finish | {} | 200 {session_id:S,status:"finished",ranked_points:1,ledger_id,rule_version}; получение очков в receipt |
| POST /focus-sessions/S/cancel | {} | 200 {status:"cancelled"} |
| POST /rooms | {title:"Чтение",visibility:"invite",capacity:12} | 201 {id:R,seq:1,owner_id:U} |
| GET /rooms; GET /rooms/R | keyset cursor или membership | 200 {items,next} для публичных карточек; разрешённый snapshot содержит seq |
| POST /rooms/R/invitations | {uses:1,ttl_seconds:3600} | 201 {id:I,invite_url,expires_at}; секрет только адресату |
| POST /rooms/R/join | {invite_token:"…"} или {} для public | 200 {role:"member",seq:3} |
| POST /rooms/R/leave | {successor_id:null} | 200 {membership:"left",seq:4} |
| POST /rooms/R/sessions | {duration_seconds:1500}, If-Match | 201 {room_session_id,starts_at,ends_at,seq} |
| POST /rooms/R/kicks; POST /rooms/R/transfer | {target_user_id}, If-Match | 200 {seq}; модерация и смена Owner |
| DELETE /rooms/R | If-Match | 202 {state:"archived",seq}, приватный доступ закрывается сразу |
| GET /leaderboards/global?season=current&limit=50 | opt-in выдача | 200 {generation,as_of,entries:[{alias,points,rank}],next} |
| GET /leaderboards/global/me?around=3 | bearer | 200 {rank:6,points:4,neighbors:[…],generation}; null если вне участия |
| POST /reports; POST /appeals | {target_id,reason_code} / {case_id,text} | 202 {case_id} |
| POST /account/export; DELETE /account | свежая авторизация | 202 {job_id}; скачать свой готовый экспорт через короткий URL |

При регистрации identity связывает device атомарно, второй endpoint саморегистрации без proof не требуется. Bad JSON 400, invalid/expired credential 401, запрет 403 либо скрытый 404, завершённый конфликт 409, stale If-Match 412, snapshot expired 410, превышение тела 413, нарушение доменного правила 422, лимит 429, деградация 503. Пачка до 100 операций и 256 KiB; ошибку каждой валидной по форме операции вернуть отдельно, зависимым — dependency_failed. Чтения до 100 строк, top до 100, around до 10. Устаревший write при неподдерживаемой версии — 426 с min_supported и ссылкой обновления; локальная работа и экспорт доступны. Добавлять поля ответа опционально. Клиент пропускает неизвестные необязательные поля, при неизвестном обязательном типе события останавливает cursor и предлагает обновление.

**WS /v1/realtime.** Bearer в заголовке handshake, browser при появлении получает краткоживущий одноразовый ticket. Пример подписки {"type":"subscribe","room_id":"R","after_seq":41}; ответ {"type":"event","room_id":"R","seq":42,"kind":"session.started","server_now":"2026-12-10T12:00:00Z","data":{"ends_at":"2026-12-10T12:25:00Z"}}. Клиент отвечает {"type":"ack","room_id":"R","seq":42}. ping/pong и presence не расходуют долговременный seq. Служебные сообщения snapshot_required, forbidden, token_expiring, resync_required. Зафиксировать JSON Schema и два поколения контрактных fixtures до подключения клиентов.
