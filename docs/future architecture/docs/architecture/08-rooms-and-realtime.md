# 08. Комнаты и realtime

## Решение и требования

В MVP комнаты бывают публичными и по приглашению, постоянными или временными. Владелец управляет ролями, модератор отвечает за порядок, участник может присоединиться к общей сессии. Отдельная роль Guest не нужна: публичная карточка может быть доступна без членства, приватные данные — только членам. Состояние членства долговременно; присутствие определяется краткоживущим TTL и не подтверждает работу человека.

REST выполняет команды, WebSocket доставляет события и presence. Таймер отображается по общей серверной конечной отметке, а не сообщениями каждую секунду. При переподключении клиент воспроизводит пропущенные durable events или получает новый снимок. Выход владельца требует передачи прав или архивирования. Блокировки, исключение участника и отмена общей сессии проверяются сервером в транзакции.

## Детальная техническая спецификация

MVP: public or invite-only persistent room, optional temporary room expiry, owner/moderator/member. No Guest role needed: unauthenticated can view only public discovery summary if enabled, membership requires account. Private/invite rooms never listed publicly. Owner controls settings, appoints moderator, transfer owner and archive/delete; moderator may kick/ban/report but not owner, change ownership or grant higher role; member may join/leave/start own focus and join shared session, view allowed participants; owner/moderator starts/cancels shared session. Invitations hashed 256-bit token, expiry, usage cap, bound room and role=member, atomic consume. Public join rate limits, room max 50 active members initial, max 3 simultaneous memberships active in UI (product defaults). One active ranked session per user globally, not per device/room. Shared room supports individual timers or a common deadline; no chat/audio/video in MVP.

```mermaid
stateDiagram-v2
 [*] --> Active: create + owner member
 Active --> Archived: owner archive / temporary expiry
 Active --> Deleting: authorized delete
 Archived --> Active: restore
 Archived --> Deleting: authorized delete
 Deleting --> Deleted: close sessions / cleanup
 Deleted --> [*]
```

Durable `rooms`, `room_members`, `room_invitations`, `room_sessions`, participants and ordered events; presence is ephemeral `room/user/device/connection → last heartbeat` TTL 75s, heartbeat 25s only in foreground, coalesce to user status online/away/unknown. Presence is not membership or evidence for rank. A participant may be offline with active room membership; no public indication of camera or app usage. Owner disconnect does not transfer role. Owner leave requires atomic transfer to consenting active member or archive; never orphan. Moderator kick/ban marks membership and cancels future ranked interval, retains already confirmed segment under documented rule; participant cannot rejoin while banned. Room delete atomically close shared session, disable membership, emit terminal event, async cleanup after retention. Block/report and content moderation even without chat because names/avatars/room descriptions UGC.

## Shared focus session

Server sets start_at/end_at, phase and revision; room may schedule countdown 25/50 min, late join until end - 5 min, member interval starts at actual join. No per-second events. Each user independently starts ranked session linked to room participant or stays personal-only; joining room alone gives no score. Server session cap, quota and no overlap enforced in Sessions. Shared session deadline does not require owner connected. Lock-screen clients display deadline; heartbeat expiry marks unknown, ranked gap no credit. After force quit/reconnect server snapshot defines status; no retroactive fill. Multi-device: one active controlling device for ranked; other read-only, explicit takeover ends old lease and starts new segment, version CAS. Owner starts/cancels simultaneously with join: room row lock + expected revision; deterministic order; events emitted after transaction commit. Server restart: state from Postgres, presence expires; ranked lease expires, no elapsed offline fill.

## Protocol choice

WebSocket for foreground room subscriptions and acknowledgments; REST commands keep idempotency and authorization simple. SSE adequate server→client but separate control path, less convenient persistent bidirectional heartbeat; polling fallback for snapshot, not per-second; APNs for background state hints/Live Activities, best effort. A connection has short-lived ticket minted via authenticated HTTP, single use ≤60s, no access tokens in query logs; renew auth or disconnect on expiry/revocation. Validate membership on subscribe and fanout, revoke connection subscriptions after membership changes; per-room max subscriptions, payload 32 KiB, message queue 128 or 512 KiB, drop/coalesce presence, disconnect slow consumers with `resync_required` instead of dropping durable events.

```mermaid
sequenceDiagram
 participant C as Client
 participant H as HTTP API
 participant W as WS
 participant D as Postgres
 C->>H: POST /realtime/ticket
 H-->>C: single-use ticket
 C->>W: connect + hello(ticket)
 C->>W: subscribe(room_id,last_seq)
 W->>D: authorize and read events/snapshot
 W-->>C: snapshot or ordered events
 C->>W: ack(seq)
 Note over C,W: disconnect / foreground resume
 C->>H: mint new ticket
 C->>W: subscribe(last_seq)
 W-->>C: replay or snapshot_required
```

Events `{type,room_id,seq,occurred_at,payload}` durable seq monotonic under room lock; presence events unsequenced or own epoch, may be lost. `hello`, `subscribe`, `unsubscribe`, `ack`, `ping`, `pong`, `event`, `presence_snapshot`, `resync_required`, `error`; reconnect exponential jitter 1–30s, bounded retry, resume token opaque scoped optional; last durable seq persisted, snapshot contains watermark, buffer concurrent events then apply >watermark. At-least-once not exactly-once; clients dedup seq. Server may coalesce event notifications, workers query durable log, LISTEN/NOTIFY wakeup not source of truth. No durable write on ordinary room heartbeat; ranked renewals go via separately validated HTTPS command with server receipt (see 10). At scale multi-node WS via Redis ephemeral TTL/pubsub or partitioned fanout; DB durable replay remains authoritative. Avoid broadcasting to every socket on every heartbeat: only changed aggregate status, batching, bounded room size. Metrics active sockets, queue depth, replay gap, event latency, egress, stale membership delivery attempts.
