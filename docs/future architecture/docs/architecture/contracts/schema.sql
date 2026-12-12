-- DRAFT PostgreSQL schema, not executed. Application transactions described in 06/07/10.
BEGIN;
CREATE TABLE users (
 id uuid PRIMARY KEY, status text NOT NULL CHECK(status IN ('active','disabled','deleting')),
 created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE identities (
 issuer text NOT NULL, subject text NOT NULL, user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE,
 PRIMARY KEY(issuer,subject)
);
CREATE INDEX identities_user ON identities(user_id);
CREATE TABLE profiles (
 user_id uuid PRIMARY KEY REFERENCES users ON DELETE CASCADE,
 public_id uuid NOT NULL UNIQUE, display_name text NOT NULL CHECK(char_length(display_name) BETWEEN 1 AND 40),
 avatar_key text, ranked_opt_in boolean NOT NULL DEFAULT false, revision bigint NOT NULL DEFAULT 0 CHECK(revision>=0),
 updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE devices (
 user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE, id uuid NOT NULL,
 platform text NOT NULL CHECK(platform IN ('ios','macos','other')), installation_id uuid NOT NULL,
 last_seen_at timestamptz, revoked_at timestamptz,
 PRIMARY KEY(user_id,id), UNIQUE(user_id,installation_id)
);
CREATE TABLE auth_sessions (
 id uuid PRIMARY KEY, user_id uuid NOT NULL, device_id uuid NOT NULL, family_id uuid NOT NULL,
 refresh_hash bytea NOT NULL UNIQUE CHECK(octet_length(refresh_hash)=32),
 created_at timestamptz NOT NULL DEFAULT now(), expires_at timestamptz NOT NULL,
 absolute_expires_at timestamptz NOT NULL, consumed_at timestamptz, revoked_at timestamptz,
 FOREIGN KEY(user_id,device_id) REFERENCES devices ON DELETE CASCADE,
 CHECK(expires_at<=absolute_expires_at)
);
CREATE INDEX auth_family ON auth_sessions(family_id);
CREATE TABLE user_guards (user_id uuid PRIMARY KEY REFERENCES users ON DELETE CASCADE, sync_rev bigint NOT NULL DEFAULT 0 CHECK(sync_rev>=0));
CREATE TABLE skills (
 user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE, id uuid NOT NULL,
 title text NOT NULL CHECK(char_length(title) BETWEEN 1 AND 256), domain text NOT NULL CHECK(domain IN ('mind','body','organization','social','recovery')),
 revision bigint NOT NULL CHECK(revision>=0), deleted_at timestamptz, data jsonb NOT NULL DEFAULT '{}',
 PRIMARY KEY(user_id,id)
);
CREATE TABLE skill_edges (
 user_id uuid NOT NULL, skill_id uuid NOT NULL, prerequisite_id uuid NOT NULL,
 PRIMARY KEY(user_id,skill_id,prerequisite_id), CHECK(skill_id<>prerequisite_id),
 FOREIGN KEY(user_id,skill_id) REFERENCES skills ON DELETE CASCADE,
 FOREIGN KEY(user_id,prerequisite_id) REFERENCES skills ON DELETE CASCADE
);
CREATE INDEX skill_edge_reverse ON skill_edges(user_id,prerequisite_id);
CREATE TABLE quests (
 user_id uuid NOT NULL, id uuid NOT NULL, skill_id uuid NOT NULL,
 title text NOT NULL CHECK(char_length(title) BETWEEN 1 AND 256),
 kind text NOT NULL CHECK(kind IN ('task','project','habit')), status text NOT NULL,
 revision bigint NOT NULL CHECK(revision>=0), deleted_at timestamptz, data jsonb NOT NULL DEFAULT '{}',
 PRIMARY KEY(user_id,id), FOREIGN KEY(user_id,skill_id) REFERENCES skills ON DELETE RESTRICT,
 UNIQUE(user_id,id,skill_id)
);
CREATE INDEX quests_skill ON quests(user_id,skill_id);
CREATE TABLE quest_dependencies (
 user_id uuid NOT NULL, quest_id uuid NOT NULL, prerequisite_id uuid NOT NULL,
 PRIMARY KEY(user_id,quest_id,prerequisite_id), CHECK(quest_id<>prerequisite_id),
 FOREIGN KEY(user_id,quest_id) REFERENCES quests ON DELETE CASCADE,
 FOREIGN KEY(user_id,prerequisite_id) REFERENCES quests ON DELETE CASCADE
);
CREATE INDEX quest_dep_reverse ON quest_dependencies(user_id,prerequisite_id);
CREATE TABLE personal_sessions (
 user_id uuid NOT NULL, id uuid NOT NULL, quest_id uuid NOT NULL, skill_id uuid NOT NULL,
 local_day date NOT NULL, completed_at timestamptz NOT NULL, utc_offset_seconds int NOT NULL CHECK(utc_offset_seconds BETWEEN -86399 AND 86399),
 seconds int NOT NULL CHECK(seconds BETWEEN 1 AND 86400), credited_seconds int NOT NULL CHECK(credited_seconds BETWEEN 0 AND seconds),
 reward_milli bigint NOT NULL CHECK(reward_milli>=0), provenance text NOT NULL CHECK(provenance IN ('legacy_personal','self_reported','local_timer')),
 is_habit boolean NOT NULL DEFAULT false, data jsonb NOT NULL DEFAULT '{}',
 PRIMARY KEY(user_id,id), FOREIGN KEY(user_id,quest_id,skill_id) REFERENCES quests(user_id,id,skill_id) ON DELETE RESTRICT
);
CREATE INDEX personal_history ON personal_sessions(user_id,completed_at,id);
CREATE UNIQUE INDEX personal_habit_day ON personal_sessions(user_id,quest_id,local_day) WHERE is_habit;
CREATE TABLE personal_docs (
 user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE, id uuid NOT NULL,
 kind text NOT NULL CHECK(kind IN ('daily_plan','weekly_target','checkin','shared_settings','journal_ciphertext')),
 logical_key text NOT NULL, schema_version int NOT NULL CHECK(schema_version>0), revision bigint NOT NULL CHECK(revision>=0),
 deleted_at timestamptz, body jsonb NOT NULL,
 PRIMARY KEY(user_id,id), UNIQUE(user_id,kind,logical_key)
);
CREATE TABLE sync_receipts (
 user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE, op_id uuid NOT NULL,
 device_id uuid NOT NULL, request_hash bytea NOT NULL CHECK(octet_length(request_hash)=32),
 result jsonb NOT NULL, created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(user_id,op_id), FOREIGN KEY(user_id,device_id) REFERENCES devices
);
CREATE INDEX sync_receipts_age ON sync_receipts(created_at);
CREATE TABLE sync_changes (
 user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE, rev bigint NOT NULL CHECK(rev>0), ordinal int NOT NULL CHECK(ordinal>=0),
 kind text NOT NULL, entity_id uuid NOT NULL, deleted boolean NOT NULL, body jsonb,
 created_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(user_id,rev,ordinal)
);
CREATE INDEX sync_changes_age ON sync_changes(created_at);
CREATE TABLE ranked_sessions (
 id uuid PRIMARY KEY, user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE, device_id uuid NOT NULL,
 state text NOT NULL CHECK(state IN ('running','paused','completed','cancelled','expired')),
 started_at timestamptz NOT NULL, deadline timestamptz NOT NULL, last_observed_at timestamptz NOT NULL,
 lease_until timestamptz, lease_generation bigint NOT NULL DEFAULT 1 CHECK(lease_generation>0),
 seq bigint NOT NULL DEFAULT 0 CHECK(seq>=0), nonce_hash bytea CHECK(nonce_hash IS NULL OR octet_length(nonce_hash)=32),
 rule_version int NOT NULL CHECK(rule_version>0), revision bigint NOT NULL CHECK(revision>0), terminal_result jsonb,
 FOREIGN KEY(user_id,device_id) REFERENCES devices, UNIQUE(user_id,id),
 CHECK(deadline>started_at AND deadline<=started_at+interval '2 hours'),
 CHECK(last_observed_at BETWEEN started_at AND deadline),
 CHECK(lease_until IS NULL OR lease_until BETWEEN started_at AND deadline),
 CHECK(state<>'running' OR (lease_until IS NOT NULL AND nonce_hash IS NOT NULL))
);
CREATE UNIQUE INDEX one_active_ranked_session ON ranked_sessions(user_id) WHERE state IN ('running','paused');
CREATE INDEX ranked_expiry ON ranked_sessions(deadline) WHERE state IN ('running','paused');
CREATE TABLE ranked_segments (
 session_id uuid NOT NULL REFERENCES ranked_sessions ON DELETE CASCADE, segment_no bigint NOT NULL CHECK(segment_no>=0),
 observed_from timestamptz NOT NULL, observed_to timestamptz NOT NULL CHECK(observed_to>observed_from),
 PRIMARY KEY(session_id,segment_no), UNIQUE(session_id,observed_from)
);
-- Invariant: intervals within deadline and non-overlapping enforced under session lock;
-- optional btree_gist EXCLUDE constraint after managed extension verification.
CREATE TABLE rank_daily (
 user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE, utc_day date NOT NULL,
 confirmed_seconds int NOT NULL CHECK(confirmed_seconds BETWEEN 0 AND 7200),
 awarded_milli bigint NOT NULL CHECK(awarded_milli BETWEEN 0 AND 120000), PRIMARY KEY(user_id,utc_day),
 CHECK(awarded_milli=(confirmed_seconds::bigint*1000)/60)
);
CREATE TABLE rooms (
 id uuid PRIMARY KEY, owner_id uuid REFERENCES users ON DELETE RESTRICT,
 name text NOT NULL CHECK(char_length(name) BETWEEN 1 AND 80), visibility text NOT NULL CHECK(visibility IN ('public','invite','private')),
 state text NOT NULL CHECK(state IN ('active','archived','deleting','deleted')), revision bigint NOT NULL CHECK(revision>=0),
 event_seq bigint NOT NULL DEFAULT 0 CHECK(event_seq>=0), temporary_until timestamptz, created_at timestamptz NOT NULL DEFAULT now(),
 CHECK(state<>'active' OR owner_id IS NOT NULL)
);
CREATE INDEX rooms_public ON rooms(created_at,id) WHERE visibility='public' AND state='active';
CREATE TABLE room_members (
 room_id uuid NOT NULL REFERENCES rooms ON DELETE CASCADE, user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE,
 role text NOT NULL CHECK(role IN ('owner','moderator','member')), state text NOT NULL CHECK(state IN ('active','left','banned')),
 joined_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(room_id,user_id)
);
CREATE UNIQUE INDEX one_room_owner ON room_members(room_id) WHERE role='owner' AND state='active';
CREATE INDEX memberships_user ON room_members(user_id,room_id) WHERE state='active';
-- owner_id must match exactly one active owner unless archived/deleting; enforce transaction and deferred trigger in production.
CREATE TABLE room_invitations (
 id uuid PRIMARY KEY, room_id uuid NOT NULL REFERENCES rooms ON DELETE CASCADE, created_by uuid NOT NULL REFERENCES users ON DELETE CASCADE,
 token_hash bytea NOT NULL UNIQUE CHECK(octet_length(token_hash)=32), expires_at timestamptz NOT NULL,
 max_uses int NOT NULL CHECK(max_uses BETWEEN 1 AND 50), used int NOT NULL DEFAULT 0 CHECK(used>=0 AND used<=max_uses), revoked_at timestamptz
);
CREATE TABLE room_sessions (
 id uuid PRIMARY KEY, room_id uuid NOT NULL REFERENCES rooms ON DELETE CASCADE,
 state text NOT NULL CHECK(state IN ('scheduled','running','completed','cancelled')),
 start_at timestamptz NOT NULL, deadline timestamptz NOT NULL CHECK(deadline>start_at), revision bigint NOT NULL CHECK(revision>0),
 UNIQUE(room_id,id)
);
CREATE UNIQUE INDEX room_one_shared ON room_sessions(room_id) WHERE state IN ('scheduled','running');
CREATE TABLE room_participants (
 room_id uuid NOT NULL, room_session_id uuid NOT NULL, user_id uuid NOT NULL,
 ranked_session_id uuid UNIQUE, joined_at timestamptz NOT NULL, left_at timestamptz,
 PRIMARY KEY(room_session_id,user_id),
 FOREIGN KEY(room_id,room_session_id) REFERENCES room_sessions(room_id,id) ON DELETE CASCADE,
 FOREIGN KEY(room_id,user_id) REFERENCES room_members(room_id,user_id) ON DELETE CASCADE,
 FOREIGN KEY(user_id,ranked_session_id) REFERENCES ranked_sessions(user_id,id) ON DELETE RESTRICT,
 CHECK(left_at IS NULL OR left_at>=joined_at)
);
CREATE TABLE xp_ledger (
 id uuid PRIMARY KEY, user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE, session_id uuid NOT NULL,
 utc_day date NOT NULL, award_kind text NOT NULL CHECK(award_kind IN ('award','reversal')),
 delta_milli bigint NOT NULL CHECK(delta_milli<>0), rule_version int NOT NULL CHECK(rule_version>0),
 original_award_id uuid REFERENCES xp_ledger ON DELETE RESTRICT, action_id uuid, room_id uuid REFERENCES rooms ON DELETE RESTRICT,
 created_at timestamptz NOT NULL DEFAULT now(),
 FOREIGN KEY(user_id,session_id) REFERENCES ranked_sessions(user_id,id) ON DELETE RESTRICT,
 CHECK((award_kind='award' AND delta_milli>0 AND original_award_id IS NULL AND action_id IS NULL) OR
       (award_kind='reversal' AND delta_milli<0 AND original_award_id IS NOT NULL AND action_id IS NOT NULL))
);
CREATE UNIQUE INDEX ranked_award_unique ON xp_ledger(session_id,utc_day) WHERE award_kind='award';
CREATE UNIQUE INDEX reversal_unique ON xp_ledger(original_award_id,action_id) WHERE award_kind='reversal';
CREATE INDEX ledger_user_period ON xp_ledger(user_id,utc_day);
CREATE INDEX ledger_room_period ON xp_ledger(room_id,utc_day) WHERE room_id IS NOT NULL;
CREATE TABLE leaderboard_entries (
 scope_type text NOT NULL CHECK(scope_type IN ('global','room')), scope_id uuid NOT NULL,
 period_start date NOT NULL, user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE,
 points_milli bigint NOT NULL CHECK(points_milli>=0), revision bigint NOT NULL DEFAULT 0,
 updated_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(scope_type,scope_id,period_start,user_id),
 CHECK((scope_type='global' AND scope_id='00000000-0000-0000-0000-000000000000') OR scope_type='room')
);
CREATE INDEX leaderboard_order ON leaderboard_entries(scope_type,scope_id,period_start,points_milli DESC,user_id);
CREATE TABLE room_events (
 room_id uuid NOT NULL REFERENCES rooms ON DELETE CASCADE, seq bigint NOT NULL CHECK(seq>0), kind text NOT NULL,
 body jsonb NOT NULL, occurred_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(room_id,seq)
);
CREATE TABLE blocks (
 user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE, blocked_id uuid NOT NULL REFERENCES users ON DELETE CASCADE,
 PRIMARY KEY(user_id,blocked_id), CHECK(user_id<>blocked_id)
);
CREATE TABLE reports (
 id uuid PRIMARY KEY, reporter_id uuid REFERENCES users ON DELETE SET NULL, target_type text NOT NULL, target_id uuid NOT NULL,
 category text NOT NULL, state text NOT NULL CHECK(state IN ('open','reviewed','closed')), created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE moderation_actions (
 id uuid PRIMARY KEY, subject_user_id uuid REFERENCES users ON DELETE SET NULL, room_id uuid REFERENCES rooms ON DELETE SET NULL,
 actor_id uuid REFERENCES users ON DELETE SET NULL, kind text NOT NULL, reason text NOT NULL, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE audit_logs (
 id uuid PRIMARY KEY, actor_id uuid REFERENCES users ON DELETE SET NULL, action text NOT NULL,
 target_type text NOT NULL, target_id uuid, request_id uuid NOT NULL, metadata jsonb NOT NULL DEFAULT '{}', occurred_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX audit_time ON audit_logs(occurred_at);
CREATE TABLE outbox (
 id uuid PRIMARY KEY, topic text NOT NULL, body jsonb NOT NULL, created_at timestamptz NOT NULL DEFAULT now(),
 attempts int NOT NULL DEFAULT 0 CHECK(attempts>=0), next_at timestamptz NOT NULL DEFAULT now(), delivered_at timestamptz
);
CREATE INDEX outbox_pending ON outbox(next_at,id) WHERE delivered_at IS NULL;
CREATE TABLE ranked_command_receipts (
 user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE, op_id uuid NOT NULL, device_id uuid NOT NULL,
 request_hash bytea NOT NULL CHECK(octet_length(request_hash)=32), result jsonb NOT NULL,
 created_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(user_id,op_id),
 FOREIGN KEY(user_id,device_id) REFERENCES devices
);
CREATE TABLE device_attestations (
 user_id uuid NOT NULL, device_id uuid NOT NULL, key_id text NOT NULL, public_key bytea NOT NULL,
 last_counter bigint NOT NULL DEFAULT 0 CHECK(last_counter>=0), revoked_at timestamptz,
 PRIMARY KEY(user_id,device_id,key_id), UNIQUE(key_id), FOREIGN KEY(user_id,device_id) REFERENCES devices ON DELETE CASCADE
);
CREATE TABLE device_push_tokens (
 user_id uuid NOT NULL, device_id uuid NOT NULL, token_id uuid NOT NULL,
 token_ciphertext bytea NOT NULL, kind text NOT NULL CHECK(kind IN ('notification','activity','push_to_start')),
 activity_session_id uuid, updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(user_id,device_id,token_id), FOREIGN KEY(user_id,device_id) REFERENCES devices ON DELETE CASCADE
);
CREATE TABLE snapshot_manifests (
 id uuid PRIMARY KEY, user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE, watermark bigint NOT NULL CHECK(watermark>=0),
 object_key text NOT NULL, digest bytea NOT NULL CHECK(octet_length(digest)=32), expires_at timestamptz NOT NULL
);
CREATE TABLE imports (
 id uuid PRIMARY KEY, user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE, batch_id uuid NOT NULL,
 manifest_hash bytea NOT NULL CHECK(octet_length(manifest_hash)=32), state text NOT NULL CHECK(state IN ('staging','committed','cancelled')),
 receipt jsonb, created_at timestamptz NOT NULL DEFAULT now(), UNIQUE(user_id,batch_id)
);
CREATE TABLE import_chunks (
 import_id uuid NOT NULL REFERENCES imports ON DELETE CASCADE, chunk_no int NOT NULL CHECK(chunk_no>=0),
 digest bytea NOT NULL CHECK(octet_length(digest)=32), body jsonb NOT NULL, PRIMARY KEY(import_id,chunk_no)
);
COMMIT;
-- Production deletion workflow must remove/reassign rooms before users and erase child ledger/participant/history rows in FK-safe order.
-- Keep devices revoked (not hard delete) while receipts/history reference them. Room archived/deleted is logical until ledger retention expires.
-- Production adds explicit roles/grants, policy tests, deferred ownership trigger, and tested retention jobs.
