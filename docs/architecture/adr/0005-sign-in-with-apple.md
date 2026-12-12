# ADR-0005. Sign in with Apple и device sessions

## Контекст

Нужен account link между Mac и iPhone без собственной password reset системы.

## Варианты

Собственные пароли, email magic links, внешний managed auth, Sign in with Apple с прикладной session системой.

## Решение

Первой сделать Sign in with Apple, внутренние User/Identity/Device/AuthSession, короткий access и ротируемый refresh family. Локальный профиль связывается через preview.

## Последствия

Меньше credentials и поддерживаемых flow. Apple identity не решает web/non-Apple. Официальное удаление аккаунта, private relay и key rotation обязательны.

## Пересмотр

Добавить passkey/OIDC при появлении устойчивого спроса на не-Apple клиентов.
