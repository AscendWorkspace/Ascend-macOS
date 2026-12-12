# 11. Аккаунты и авторизация

## Решение и требования

Локальный профиль остаётся доступен без регистрации. Для облака, комнат и рейтингов нужен аккаунт Ascend со стабильным UUID. Предпочтителен управляемый OIDC-провайдер с Sign in with Apple и входом по электронной почте, поскольку самостоятельная реализация паролей и восстановления повышает риск. Identity связывается по issuer/subject, а не по email.

Сервер выдаёт короткоживущий access token и ротируемый refresh token, хранящийся в Keychain на клиенте и только в хешированном виде на сервере. Повторное использование refresh token отслеживается на уровне семейства. Отзыв устройства блокирует его операции, а удаление аккаунта инициируется из приложения и включает прекращение публичной видимости, отзыв токенов, удаление данных и корректную обработку резервных копий. Существующий локальный профиль импортируется отдельно с сохранением личного XP.

## Детальная техническая спецификация

Anonymous local profile remains first-class. Account needed for cloud/rooms/ranked. User canonical UUID; identity `(issuer,subject)` independent email; profile display/visibility; device installation UUID and revoked_at; auth_session refresh-token family bound device. No separate Account table absent business distinction. Email can change/Apple private relay; never merge by email only. Managed OIDC provider (evaluate Supabase Auth or other supported EU region) for Apple and email magic link; avoid maintaining passwords, MFA/recovery from scratch. Sign in with Apple native AuthenticationServices; email magic link with Universal Link and anti-phishing, short one-time challenge; passkeys later when IdP supports recovery. OAuth2/OIDC authorization code + PKCE, state and nonce; verify issuer/aud/signature/expiry/nonce/JWKS rotation at backend; do not use AI OAuth as Ascend identity. Evaluate IdP DPA/export/availability before contract. Own API session after verified IdP exchange; no direct Postgres privileges. Identity linking requires current authenticated session + fresh verification of both identities; prevent account takeover and conflict if already linked.

Access token 10 min (signed JWT with iss/aud/sub/device/session or opaque token), refresh random ≥256 bits stored only hash, 30 days idle/90 absolute (proposal), rotate atomically under row lock. Client actor single-flight refresh; retry only after network error using same refresh request id. To avoid refresh race and stolen replay, server may store short encrypted retry response bound same device/session/request id ≤30s; other reuse revokes family, audit and reauth. If retry cache unavailable, force reauth (never accept old token generally). Server checks active user/device/session on sensitive writes and WS reconnect, revoke promptly on logout or stolen device. Access token not put in logs, URL, defaults; Keychain ThisDeviceOnly for refresh, memory access; user-initiated biometric optional. Backend HMAC/hash high-entropy token, key rotation, separate signing keys, least privilege.

```mermaid
sequenceDiagram
 participant A as App
 participant I as Apple / IdP
 participant B as Ascend API
 participant D as DB
 A->>I: auth code + PKCE / nonce
 I-->>A: verified provider proof
 A->>B: exchange + device id
 B->>I: validate proof / JWKS
 B->>D: link identity and issue session
 B-->>A: access + refresh
 A->>B: refresh token + request_id
 B->>D: lock family; rotate or detect replay
 B-->>A: new access + refresh
 A->>A: persist Keychain atomically as available
```

Register local user to cloud: preserve original SQLite backup; show preview counts/legacy XP; new account import batch id, stable IDs, canonical namespace, resumable receipt; if account has data user chooses import merge with explicit conflicts or keep separate. Do not overwrite server profile. Local historical XP never ranked. Logout prompts pending sync/export, removes cloud credentials/WS/Live Activity tokens; local data retained only explicitly on device. Account deletion in app: reauth, revoke identities/tokens including Apple provider revoke, mark disabled immediately, remove public data, transfer/archive owned rooms, erase private data and delete object assets, track backup expiry and legal exceptions, notify completion; no recovery after completed erasure. Data export in portable JSON/CSV + metadata, exclude other users' private data. Device list revoke other sessions. Accessibility and recovery for users without Apple ID. Apple guideline 4.8 and account deletion requirements: https://developer.apple.com/app-store/review/guidelines/; https://developer.apple.com/design/human-interface-guidelines/managing-accounts.
