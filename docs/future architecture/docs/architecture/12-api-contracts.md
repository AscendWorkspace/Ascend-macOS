# 12. API и сетевой протокол

## Решение и требования

REST/JSON с версией `/v1` используется для команд и запросов. WebSocket предназначен для подписок, доставки событий и подтверждений, но не произвольных изменений серверного состояния. Для каждого изменения необходим идентификатор идемпотентности; конфликт версии сущности выявляется по expected_rev. Сервер сам определяет пользователя и права доступа из токена. Строгие схемы запросов отклоняют лишние поля: нельзя передать готовое количество XP или серверную длительность.

Ниже — каталог маршрутов и конкретные примеры взаимодействий. Машиночитаемый OpenAPI в `contracts/openapi.yaml` охватывает пять критических операций и требует расширения до полного контракта при реализации. Ошибки содержат стабильный код, признак повторяемости и request_id; сообщения локализуются клиентом.

## Детальная техническая спецификация

REST JSON `/v1` + WebSocket subscriptions. gRPC useful internal strongly typed services but not needed MVP, GraphQL flexible queries adds authorization/cost complexity. OpenAPI generation + contract fixtures, additive response fields ignored by old clients, strict write schemas; version major for breaking semantics, minimum supported client protocol advertised; stale ranked rule versions rejected with upgrade reason, personal data export remains possible. HTTPS only, Authorization Bearer, `Idempotency-Key` UUID for every write, `If-Match`/expected_rev for mutable entities. No generic `/execute` or client owner/score fields. Request limits 1 MiB JSON, 100 sync ops, 200 rows page, room name 80 chars, profile display 40, avatar 2 MiB separately; limits configurable. Error JSON `{"error":{"code":"revision_conflict","message":"...","retryable":false,"request_id":"...","details":{}}}`. 400 malformed, 401 auth, 403 forbidden (404 conceal private resource), 404 missing, 409 conflict/idempotency mismatch/active session, 410 expired cursor, 413 too large, 422 invalid command, 429 retry-after, 503 temporary; 426 unsupported protocol where appropriate. Log redacted request id, no payload secrets. Use opaque cursor + keyset, no offset for large ranked lists.

| Method and route | Input → output | Authority |
|---|---|---|
| POST /v1/auth/exchange | provider, proof, nonce, device → tokens/user | verified IdP |
| POST /v1/auth/refresh | refresh, request_id → rotated tokens | device/family |
| POST /v1/devices | platform, installation_id → device_id | own user; auth exchange may create first device |
| DELETE /v1/devices/{id} | → revoked | own user reauth |
| GET /v1/me | → profile and server capabilities | own user |
| PATCH /v1/me | allowed fields, rev → profile | owner CAS |
| POST /v1/me/delete | reauth → deletion status | owner |
| POST /v1/imports | batch id, manifest → import_id | personal only |
| POST /v1/imports/{id}/chunks | bounded personal records → receipt | owner |
| POST /v1/imports/{id}/commit | digest → counts, cursor | owner |
| POST /v1/sync/snapshots | → snapshot_id, watermark | owner |
| GET /v1/sync/snapshots/{id}?cursor= | → entities, next | owner |
| POST /v1/sync/push | ops[] → per-op results | typed personal allowlist |
| GET /v1/sync/changes?cursor= | → changes, next, has_more | owner |
| POST /v1/ranked/sessions | planned_seconds, optional room_session_id → session, nonce, lease | server start |
| POST /v1/ranked/sessions/{id}/renew | seq, nonce, expected_rev → lease, rev | controlling device |
| POST /v1/ranked/sessions/{id}/pause | nonce, expected_rev → status | owner device |
| POST /v1/ranked/sessions/{id}/resume | expected_rev → lease | owner device |
| POST /v1/ranked/sessions/{id}/takeover | expected_rev → new lease | owner another device |
| POST /v1/ranked/sessions/{id}/finish | expected_rev, optional fresh nonce → result, ledger | server computes |
| POST /v1/ranked/sessions/{id}/cancel | expected_rev → status | owner |
| GET /v1/ranked/sessions/{id} | → status, confirmed_seconds | owner |
| GET /v1/me/ranked/ledger?cursor= | → entries | owner |
| POST /v1/rooms | name, visibility, temporary_until → room | account |
| GET /v1/rooms?cursor= | → public discovery | public projection |
| GET /v1/rooms/{id} | → authorized snapshot | member/public summary |
| POST /v1/rooms/{id}/join | invitation optional → membership | ACL |
| POST /v1/rooms/{id}/invitations | ttl, uses → invite token | owner/moderator |
| POST /v1/rooms/{id}/leave | expected_rev → result | own member |
| POST /v1/rooms/{id}/transfer | target member, expected_rev → owner | owner |
| POST /v1/rooms/{id}/members/{user}/kick | expected_rev, reason → action | moderator/owner |
| POST /v1/rooms/{id}/archive | expected_rev → room | owner |
| DELETE /v1/rooms/{id} | expected_rev → status | owner |
| POST /v1/rooms/{id}/sessions | duration, expected_rev → common deadline | owner/moderator |
| POST /v1/room-sessions/{id}/join | → participant | active member |
| POST /v1/room-sessions/{id}/cancel | expected_rev → status | owner/moderator |
| GET /v1/leaderboards/{scope}/{scope_id}?period=... | → page, as_of | opt-in projection, room ACL |
| GET /v1/leaderboards/{scope}/{scope_id}/me?period=... | → rank, points, neighbors | owner |
| POST /v1/realtime/ticket | → one-time token | auth |
| POST /v1/reports | target type/id, category → receipt | account |
| POST /v1/blocks | target user → result | account |
| POST /v1/admin/awards/{id}/reverse | reason, amount, action id → receipt | separate admin scoped MFA |

Examples (illustrative IDs shortened; actual UUID format):

```json
{"ops":[{"op_id":"uuid-1","kind":"skill.update","entity_id":"uuid-2","base_rev":12,"body":{"title":"Rust"},"schema":1}]}
```

```json
{"results":[{"op_id":"uuid-1","status":"accepted","entity_rev":13,"change_cursor":"opaque"}]}
```

```json
{"changes":[{"rev":13,"ordinal":0,"kind":"skill","id":"uuid-2","deleted":false,"body":{"title":"Rust","domain":"mind"}}],"next_cursor":"opaque","has_more":false}
```

```json
{"planned_seconds":1500,"room_session_id":null}
```

```json
{"session_id":"uuid-s","state":"running","server_now":"2026-12-11T09:00:00Z","deadline":"2026-12-11T09:25:00Z","lease_until":"2026-12-11T09:01:15Z","revision":1,"nonce":"opaque","rule_version":1,"confirmed_seconds":0}
```

`renew` body `{"seq":1,"nonce":"opaque","expected_rev":1}`; response new nonce/revision, confirmed_seconds. `finish` body `{"expected_rev":15,"nonce":"opaque"}`; output `{"state":"completed","confirmed_seconds":900,"points_milli":15000,"rule_version":1,"receipt_id":"uuid-r"}` if quota remaining. No `seconds` or `xp` in ranked write schema. Personal complete is separate sync op, provenance self_reported.

Room create `{name:"Study",visibility:"invite",temporary_until:null}` → room id, owner actor, revision; invite `{ttl_seconds:3600,max_uses:1}` → one-time token and expiry; join `{invite_token:"..."}` → role=member + room rev; leave `{expected_rev:7}` → membership left. Ranking `{entries:[{user_id:"public-pseudonym",display_name:"A",points_milli:15000,rank:1}],next_cursor:null,as_of:"..."}`; own `{rank:12,points_milli:10000,neighbors:[...]}`. Public user id can be separate pseudonymous ID, never device/email.

WS envelope `{"type":"event","room_id":"uuid","seq":42,"occurred_at":"...","payload":{"kind":"session_started","deadline":"..."}}`; subscribe `{type:"subscribe",room_id,last_seq:41}`, ack last_seq after local apply, ping/pong ephemeral, snapshot_required on gap. Validate all schemas, sequence and authorization; no remote command arbitrary mutation over WS. See 08. OpenAPI prototype in contracts (not complete generated production spec); SQL/API examples need integration validation.
