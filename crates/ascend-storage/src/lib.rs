use ascend_core::*;
use chrono::Local;
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Serialize, de::DeserializeOwned};
use sha2::{Digest, Sha256};
use std::{
    fs,
    path::{Path, PathBuf},
    time::Duration,
};

#[derive(Debug, thiserror::Error)]
pub enum StorageError {
    #[error("SQLite: {0}")]
    Sql(#[from] rusqlite::Error),
    #[error("Файл: {0}")]
    Io(#[from] std::io::Error),
    #[error("JSON: {0}")]
    Json(#[from] serde_json::Error),
    #[error("CSV: {0}")]
    Csv(#[from] csv::Error),
    #[error("{0}")]
    Invalid(#[from] EngineError),
    #[error("Данные изменены другим экземпляром ASCEND. Перезапустите приложение.")]
    Conflict,
    #[error("Неподдерживаемая версия базы данных")]
    Version,
}
pub type Result<T> = std::result::Result<T, StorageError>;
pub struct Repository {
    conn: Connection,
    pub directory: PathBuf,
    revision: i64,
    ai_scope: Id,
    ai_revision: i64,
    history_day: Option<chrono::NaiveDate>,
    pub backup_warning: Option<String>,
}

struct AiReceipt<'a> {
    id: Id,
    request_hash: &'a [u8],
    result: &'a serde_json::Value,
}
// Compatibility with old profiles only; no retired feature state or commands remain.
const RETIRED_EVENT_KIND: &str = "routine_updated";
fn discard_retired_events(state: &mut GameState) {
    state.events.retain(|event| event.kind != RETIRED_EVENT_KIND);
}

impl Repository {
    pub fn open(directory: impl AsRef<Path>) -> Result<(Self, GameState)> {
        let directory = directory.as_ref().to_path_buf();
        fs::create_dir_all(&directory)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&directory, fs::Permissions::from_mode(0o700))?;
        }
        let conn = Connection::open(directory.join("ascend.sqlite3"))?;
        conn.busy_timeout(Duration::from_secs(5))?;
        conn.execute_batch(
            "PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;",
        )?;
        let version: i64 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        if version > 1 {
            return Err(StorageError::Version);
        }
        conn.execute_batch(include_str!("schema.sql"))?;
        let exists: i64 = conn.query_row("SELECT count(*) FROM profiles", [], |r| r.get(0))?;
        if exists == 0 {
            conn.execute(
                "INSERT INTO profiles(id,revision,data) VALUES(1,0,?1) ON CONFLICT(id) DO NOTHING",
                [serde_json::to_string(&GameState::default())?],
            )?;
        }
        conn.execute(
            "INSERT INTO ai_workspace(id,scope,revision) VALUES(1,?1,0) ON CONFLICT(id) DO NOTHING",
            [Id::new_v4().to_string()],
        )?;
        let mut repo = Self {
            conn,
            directory,
            revision: 0,
            ai_scope: Id::nil(),
            ai_revision: 0,
            history_day: None,
            backup_warning: None,
        };
        let mut state = repo.load()?;
        // A crash or shutdown never silently counts time spent away.
        if let Some(active) = &mut state.active {
            active.running = false;
            active.presence_confirmed = false;
        }
        repo.maintain_backup();
        Ok((repo, state))
    }
    fn rows<T: DeserializeOwned>(&self, table: &str) -> Result<Vec<T>> {
        let mut stmt = self
            .conn
            .prepare(&format!("SELECT data FROM {table} ORDER BY rowid"))?;
        let mut rows = stmt.query([])?;
        let mut values = Vec::new();
        while let Some(row) = rows.next()? {
            let json: String = row.get(0)?;
            values.push(serde_json::from_str(&json)?);
        }
        Ok(values)
    }
    pub fn load(&mut self) -> Result<GameState> {
        // All tables must belong to the same revision, even while another app writes.
        let tx = self.conn.unchecked_transaction()?;
        let (mut rev, json): (i64, String) =
            self.conn
                .query_row("SELECT revision,data FROM profiles WHERE id=1", [], |r| {
                    Ok((r.get(0)?, r.get(1)?))
                })?;
        let (scope, ai_revision): (String, i64) = self.conn.query_row(
            "SELECT scope,revision FROM ai_workspace WHERE id=1",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )?;
        let ai_scope = Id::parse_str(&scope).map_err(|_| StorageError::Version)?;
        let mut s: GameState = serde_json::from_str(&json)?;
        s.skills = self.rows("skills")?;
        s.quests = self.rows("quests")?;
        s.sessions = self.rows("sessions")?;
        s.plans = self.rows("daily_plans")?;
        s.targets = self.rows("weekly_targets")?;
        s.checkins = self.rows("checkins")?;
        s.journal = self.rows("journal_entries")?;
        s.events = self.rows("game_events")?;
        let event_count = s.events.len();
        discard_retired_events(&mut s);
        s.validate()?;
        // One-way cleanup of retired v1 profile data. Unknown JSON fields are
        // ignored by GameState; remove them from the stored metadata as well.
        let retired_fields: bool = tx.query_row(
            "SELECT json_type(data,'$.routine_versions') IS NOT NULL
                 OR json_type(data,'$.routine_days') IS NOT NULL FROM profiles WHERE id=1",
            [],
            |row| row.get(0),
        )?;
        if retired_fields || s.events.len() != event_count {
            let changed = tx.execute(
                "UPDATE profiles SET revision=revision+1,
                 data=json_remove(data,'$.routine_versions','$.routine_days')
                 WHERE id=1 AND revision=?1",
                [rev],
            )?;
            if changed != 1 {
                return Err(StorageError::Conflict);
            }
            tx.execute(
                "DELETE FROM game_events WHERE json_extract(data,'$.kind')=?1",
                [RETIRED_EVENT_KIND],
            )?;
            rev += 1;
        }
        tx.commit()?;
        self.revision = rev;
        self.ai_scope = ai_scope;
        self.ai_revision = ai_revision;
        Ok(s)
    }
    pub fn save(&mut self, state: &GameState) -> Result<()> {
        self.save_changes(None, state, false, None)
    }
    /// Runtime provides its local calendar day (including fake clocks in tests).
    pub fn set_history_day(&mut self, day: chrono::NaiveDate) {
        self.history_day = Some(day);
    }
    fn record_history(&self, previous: &GameState, next: &mut GameState) {
        if previous.habit_history.is_some() && previous.quests == next.quests && previous.sessions == next.sessions {
            return;
        }
        habit_history::HabitHistory::reconcile(previous, next,
            self.history_day.unwrap_or_else(|| Local::now().date_naive()));
    }
    pub fn ai_workspace(&self) -> (Id, i64) {
        (self.ai_scope, self.ai_revision)
    }
    pub fn ai_operation(&self, id: Id) -> Result<Option<serde_json::Value>> {
        self.ai_receipt(id).map(|row| row.map(|(_, result)| result))
    }
    fn ai_receipt(&self, id: Id) -> Result<Option<(Vec<u8>, serde_json::Value)>> {
        let row: Option<(Vec<u8>, String)> = self
            .conn
            .query_row(
                "SELECT a.request_hash,a.result FROM ai_operations a JOIN ai_workspace w ON a.scope=w.scope
                 WHERE a.scope=?1 AND a.id=?2",
                params![self.ai_scope.to_string(), id.to_string()],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()?;
        row.map(|(hash, result)| Ok((hash, serde_json::from_str(&result)?)))
            .transpose()
    }
    pub fn apply_ai_operation(
        &mut self,
        state: &mut GameState,
        scope: Id,
        revision: i64,
        id: Id,
        request: &serde_json::Value,
        f: impl FnOnce(&mut GameState) -> std::result::Result<serde_json::Value, EngineError>,
    ) -> Result<serde_json::Value> {
        if scope != self.ai_scope || id.is_nil() {
            return Err(StorageError::Invalid(EngineError::Invalid(
                "Quest plan belongs to a different profile".into(),
            )));
        }
        let hash = Sha256::digest(serde_json::to_vec(request)?);
        if let Some((original, result)) = self.ai_receipt(id)? {
            if original.as_slice() == &hash[..] {
                return Ok(result);
            }
            return Err(StorageError::Invalid(EngineError::Invalid(
                "Quest plan ID already used".into(),
            )));
        }
        if revision != self.ai_revision {
            return Err(StorageError::Invalid(EngineError::Invalid(
                "Quests changed. Request a new proposal.".into(),
            )));
        }
        let mut next = state.clone();
        let result = f(&mut next)?;
        self.record_history(state, &mut next);
        self.save_changes(
            Some(state),
            &next,
            false,
            Some(AiReceipt {
                id,
                request_hash: &hash,
                result: &result,
            }),
        )?;
        *state = next;
        Ok(result)
    }
    fn save_changes(
        &mut self,
        previous: Option<&GameState>,
        state: &GameState,
        replace_scope: bool,
        receipt: Option<AiReceipt<'_>>,
    ) -> Result<()> {
        state.validate()?;
        #[derive(Serialize)]
        struct Metadata<'a> {
            schema_version: u32,
            created_at: &'a chrono::DateTime<chrono::Utc>,
            character_xp_milli: u64,
            settings: &'a Settings,
            active: &'a Option<ActiveSession>,
            habit_history: &'a Option<habit_history::HabitHistory>,
            skills: [(); 0],
            quests: [(); 0],
            sessions: [(); 0],
            plans: [(); 0],
            targets: [(); 0],
            checkins: [(); 0],
            journal: [(); 0],
            events: [(); 0],
        }
        let meta = Metadata {
            schema_version: state.schema_version,
            created_at: &state.created_at,
            character_xp_milli: state.character_xp_milli,
            settings: &state.settings,
            active: &state.active,
            habit_history: &state.habit_history,
            skills: [],
            quests: [],
            sessions: [],
            plans: [],
            targets: [],
            checkins: [],
            journal: [],
            events: [],
        };
        let tx = self.conn.transaction()?;
        let changed = tx.execute(
            "UPDATE profiles SET revision=revision+1,data=?1 WHERE id=1 AND revision=?2",
            params![serde_json::to_string(&meta)?, self.revision],
        )?;
        if changed != 1 {
            return Err(StorageError::Conflict);
        }
        // A parent table can change while its referencing tables stay untouched.
        tx.execute_batch("PRAGMA defer_foreign_keys = ON;")?;
        write_json_rows(
            &tx,
            "skills",
            previous.map(|s| s.skills.as_slice()),
            &state.skills,
            |s| s.id.to_string(),
        )?;
        let quests = rows_to_write(
            &tx,
            "quests",
            previous.map(|s| s.quests.as_slice()),
            &state.quests,
        )?;
        if !quests.is_empty() {
            let mut insert =
                tx.prepare_cached("INSERT INTO quests(id,skill_id,data) VALUES(?1,?2,?3)")?;
            for q in quests {
                insert.execute(params![
                    q.id.to_string(),
                    q.skill_id.to_string(),
                    serde_json::to_string(q)?
                ])?;
            }
        }
        let sessions = rows_to_write(
            &tx,
            "sessions",
            previous.map(|s| s.sessions.as_slice()),
            &state.sessions,
        )?;
        if !sessions.is_empty() {
            let mut insert = tx.prepare_cached(
                "INSERT INTO sessions(id,quest_id,skill_id,reward_milli,data) VALUES(?1,?2,?3,?4,?5)",
            )?;
            for s in sessions {
                insert.execute(params![
                    s.id.to_string(),
                    s.quest_id.to_string(),
                    s.skill_id.to_string(),
                    s.reward_milli as i64,
                    serde_json::to_string(s)?
                ])?;
            }
        }
        write_json_rows(
            &tx,
            "daily_plans",
            previous.map(|s| s.plans.as_slice()),
            &state.plans,
            |p| p.day.to_string(),
        )?;
        write_json_rows(
            &tx,
            "weekly_targets",
            previous.map(|s| s.targets.as_slice()),
            &state.targets,
            |t| t.id.to_string(),
        )?;
        write_json_rows(
            &tx,
            "checkins",
            previous.map(|s| s.checkins.as_slice()),
            &state.checkins,
            |c| c.day.to_string(),
        )?;
        write_json_rows(
            &tx,
            "journal_entries",
            previous.map(|s| s.journal.as_slice()),
            &state.journal,
            |j| j.id.to_string(),
        )?;
        write_json_rows(
            &tx,
            "game_events",
            previous.map(|s| s.events.as_slice()),
            &state.events,
            |e| e.id.to_string(),
        )?;
        let scope = if replace_scope {
            Id::new_v4()
        } else {
            self.ai_scope
        };
        let ai_changed = replace_scope
            || previous.is_none_or(|old| {
                old.skills != state.skills
                    || old.quests != state.quests
                    || old.sessions != state.sessions
                    || old.plans != state.plans
            });
        if ai_changed {
            tx.execute(
                "UPDATE ai_workspace SET scope=?1,revision=revision+1 WHERE id=1",
                [scope.to_string()],
            )?;
        }
        if let Some(receipt) = receipt {
            tx.execute(
                "INSERT INTO ai_operations(scope,id,request_hash,result) VALUES(?1,?2,?3,?4)",
                params![
                    scope.to_string(),
                    receipt.id.to_string(),
                    receipt.request_hash,
                    serde_json::to_string(receipt.result)?
                ],
            )?;
        }
        tx.commit()?;
        self.ai_scope = scope;
        self.ai_revision += i64::from(ai_changed);
        self.revision += 1;
        Ok(())
    }
    pub fn checkpoint(&mut self, state: &GameState) -> Result<()> {
        let active = serde_json::to_string(&state.active)?;
        let changed=self.conn.execute("UPDATE profiles SET data=json_set(data,'$.active',json(?1)),revision=revision+1 WHERE id=1 AND revision=?2",params![active,self.revision])?;
        if changed != 1 {
            return Err(StorageError::Conflict);
        }
        self.revision += 1;
        Ok(())
    }
    /// Apply a command to the state last read or saved by this repository.
    /// Failed validation or disk writes leave the current state intact.
    pub fn apply<T>(
        &mut self,
        state: &mut GameState,
        f: impl FnOnce(&mut GameState) -> std::result::Result<T, EngineError>,
    ) -> Result<T> {
        let mut next = state.clone();
        let result = f(&mut next)?;
        self.record_history(state, &mut next);
        self.save_changes(Some(state), &next, false, None)?;
        *state = next;
        Ok(result)
    }
    pub fn backup(&self) -> Result<PathBuf> {
        let dir = self.directory.join("backups");
        fs::create_dir_all(&dir)?;
        let path = dir.join(format!(
            "ascend-{}.sqlite3",
            Local::now().format("%Y%m%d-%H%M%S-%f")
        ));
        with_temporary_file(&path, |temp| {
            let mut dest = Connection::open(temp)?;
            rusqlite::backup::Backup::new(&self.conn, &mut dest)?.run_to_completion(
                128,
                Duration::from_millis(5),
                None,
            )?;
            Ok::<_, StorageError>(())
        })?;
        Ok(path)
    }
    pub fn revision(&self) -> i64 {
        self.revision
    }
    pub fn maintain_backup(&mut self) {
        self.backup_warning = self.daily_backup().err().map(|e| e.to_string());
    }
    pub fn daily_backup(&self) -> Result<()> {
        let dir = self.directory.join("backups");
        fs::create_dir_all(&dir)?;
        let prefix = format!("ascend-{}", Local::now().format("%Y%m%d"));
        let mut files = fs::read_dir(&dir)?
            .filter_map(|v| v.ok())
            .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_file()))
            .map(|entry| entry.path())
            .filter(|path| is_backup(path))
            .collect::<Vec<_>>();
        if !files.iter().any(|p| {
            p.file_name()
                .is_some_and(|n| n.to_string_lossy().starts_with(&prefix))
        }) {
            files.push(self.backup()?);
        }
        files.sort();
        let remove = files.len().saturating_sub(14);
        for f in files.into_iter().take(remove) {
            match fs::remove_file(f) {
                Ok(()) => {}
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                Err(error) => return Err(error.into()),
            }
        }
        Ok(())
    }
    pub fn export_json(&self, state: &GameState, path: &Path) -> Result<()> {
        if path.extension().is_none_or(|v| v != "json") {
            return Err(std::io::Error::other(
                "Для экспорта JSON выберите файл с расширением .json",
            )
            .into());
        }
        atomic_write(path, &serde_json::to_vec_pretty(state)?)?;
        Ok(())
    }
    pub fn read_import(path: &Path) -> Result<GameState> {
        use std::io::Read;
        let mut input = import_reader(path)?;
        let mut bytes = Vec::new();
        input.read_to_end(&mut bytes)?;
        check_import_limit(&input)?;
        let mut state: GameState = serde_json::from_slice(&bytes)?;
        discard_retired_events(&mut state);
        state.validate()?;
        if let Some(a) = &mut state.active {
            a.running = false;
            a.presence_confirmed = false;
        }
        Ok(state)
    }
    pub fn replace(&mut self, state: &mut GameState, mut imported: GameState) -> Result<PathBuf> {
        if let Some(active) = &mut imported.active {
            active.running = false;
            active.presence_confirmed = false;
        }
        discard_retired_events(&mut imported);
        if imported.habit_history.is_none() {
            imported.habit_history = Some(habit_history::HabitHistory::from_legacy(&imported));
        }
        imported.validate()?;
        let backup = self.backup()?;
        imported.event(
            "import",
            "Импортированы локальные данные; предыдущая база сохранена",
        );
        self.save_changes(None, &imported, true, None)?;
        *state = imported;
        Ok(backup)
    }
    pub fn export_csv(&self, state: &GameState, path: &Path) -> Result<()> {
        if path.extension().is_none_or(|v| v != "csv") {
            return Err(
                std::io::Error::other("Для экспорта CSV выберите файл с расширением .csv").into(),
            );
        }
        let mut w = csv::Writer::from_writer(Vec::new());
        w.write_record([
            "id",
            "quest_id",
            "skill_id",
            "seconds",
            "completed_quest",
            "strict",
            "day",
            "completed_utc",
            "utc_offset_seconds",
            "quest",
            "skill",
            "minutes",
            "credited_minutes",
            "xp",
            "result",
            "explanation",
        ])?;
        for s in &state.sessions {
            let title = state
                .quests
                .iter()
                .find(|q| q.id == s.quest_id)
                .map(|q| q.title.as_str())
                .unwrap_or("");
            // Spreadsheet formula injection is escaped only in CSV; original JSON remains exact.
            let safe = |v: &str| {
                if v.starts_with(['=', '+', '-', '@', '\t', '\r', '\'']) {
                    format!("'{v}")
                } else {
                    v.to_owned()
                }
            };
            w.write_record([
                s.id.to_string(),
                s.quest_id.to_string(),
                s.skill_id.to_string(),
                s.seconds.to_string(),
                s.completed_quest.to_string(),
                s.strict.to_string(),
                s.day.to_string(),
                s.completed_at.to_rfc3339(),
                s.utc_offset_seconds.to_string(),
                safe(title),
                safe(state.skill_name(s.skill_id)),
                format!("{:.2}", s.seconds as f64 / 60.0),
                format!("{:.2}", s.credited_seconds as f64 / 60.0),
                format!("{:.3}", s.reward_milli as f64 / 1000.0),
                safe(&s.result),
                safe(&s.explanation),
            ])?;
        }
        w.flush()?;
        let bytes = w
            .into_inner()
            .map_err(|e| std::io::Error::other(e.to_string()))?;
        atomic_write(path, &bytes)?;
        Ok(())
    }
    pub fn read_csv(path: &Path, base: &GameState) -> Result<GameState> {
        let mut reader = csv::Reader::from_reader(import_reader(path)?);
        let headers = reader.headers()?.clone();
        let mut next = base.clone();
        // CSV is historical replay, not a running session. Keep the preference and
        // active timer intact, but do not require today's camera lease for old rows.
        let active = next.active.take();
        let strict_mode = next.settings.strict_mode;
        next.settings.strict_mode = false;
        for row in reader.records() {
            let row = row?;
            let get = |name: &str| -> Result<&str> {
                headers
                    .iter()
                    .position(|h| h == name)
                    .and_then(|i| row.get(i))
                    .ok_or_else(|| EngineError::Invalid(format!("Нет столбца CSV: {name}")).into())
            };
            let parse_error = || EngineError::Invalid("Некорректное значение в CSV".into());
            let result = get("result")?;
            let result = if ["''", "'=", "'+", "'-", "'@", "'\t", "'\r"]
                .iter()
                .any(|prefix| result.starts_with(prefix))
            {
                &result[1..]
            } else {
                result
            };
            let quest_id: Id = get("quest_id")?.parse().map_err(|_| parse_error())?;
            let skill_id: Id = get("skill_id")?.parse().map_err(|_| parse_error())?;
            if !next
                .quests
                .iter()
                .any(|q| q.id == quest_id && q.skill_id == skill_id)
            {
                return Err(EngineError::Invalid(
                    "Для импорта CSV нужны существующие квесты и навыки с теми же ID".into(),
                )
                .into());
            }
            let session_id: Id = get("id")?.parse().map_err(|_| parse_error())?;
            let completion = Completion {
                id: session_id,
                quest_id,
                seconds: get("seconds")?.parse().map_err(|_| parse_error())?,
                result: result.into(),
                finish_quest: get("completed_quest")?.parse().map_err(|_| parse_error())?,
                day: get("day")?.parse().map_err(|_| parse_error())?,
                at: chrono::DateTime::parse_from_rfc3339(get("completed_utc")?)
                    .map_err(|_| parse_error())?
                    .with_timezone(&chrono::Utc),
                utc_offset_seconds: get("utc_offset_seconds")?
                    .parse()
                    .map_err(|_| parse_error())?,
            };
            let strict = headers
                .iter()
                .position(|h| h == "strict")
                .and_then(|i| row.get(i))
                .map(|value| value.parse::<bool>().map_err(|_| parse_error()))
                .transpose()?;
            if let Some(existing) = next.sessions.iter().find(|s| s.id == session_id) {
                if existing.quest_id != completion.quest_id
                    || existing.seconds != completion.seconds
                    || existing.result != completion.result
                    || existing.completed_quest != completion.finish_quest
                    || existing.day != completion.day
                    || existing.completed_at != completion.at
                    || existing.utc_offset_seconds != completion.utc_offset_seconds
                    || strict.is_some_and(|strict| existing.strict != strict)
                {
                    return Err(EngineError::Invalid(
                        "CSV содержит разные данные для существующего ID сессии".into(),
                    )
                    .into());
                }
                continue;
            }
            next.complete(completion)?;
            if let Some(strict) = strict
                && let Some(session) = next.sessions.iter_mut().find(|s| s.id == session_id)
            {
                session.strict = strict;
            }
        }
        check_import_limit(&reader.into_inner())?;
        next.settings.strict_mode = strict_mode;
        next.active =
            active.filter(|active| !next.sessions.iter().any(|session| session.id == active.id));
        habit_history::HabitHistory::reconcile(base, &mut next, Local::now().date_naive());
        next.validate()?;
        if let Some(a) = &mut next.active {
            a.running = false;
            a.presence_confirmed = false;
        }
        Ok(next)
    }
}
// Keep SQLite row order identical to the model. An unchanged prefix only needs
// an append; edits, removals and reordering replace the affected table.
fn rows_to_write<'a, T: PartialEq>(
    tx: &rusqlite::Transaction<'_>,
    table: &str,
    previous: Option<&[T]>,
    current: &'a [T],
) -> Result<&'a [T]> {
    if let Some(previous) = previous
        && current.starts_with(previous)
    {
        return Ok(&current[previous.len()..]);
    }
    tx.execute(&format!("DELETE FROM {table}"), [])?;
    Ok(current)
}

fn write_json_rows<T: Serialize + PartialEq>(
    tx: &rusqlite::Transaction<'_>,
    table: &str,
    previous: Option<&[T]>,
    current: &[T],
    id: impl Fn(&T) -> String,
) -> Result<()> {
    let rows = rows_to_write(tx, table, previous, current)?;
    if !rows.is_empty() {
        let mut insert =
            tx.prepare_cached(&format!("INSERT INTO {table}(id,data) VALUES(?1,?2)"))?;
        for row in rows {
            insert.execute(params![id(row), serde_json::to_string(row)?])?;
        }
    }
    Ok(())
}

fn is_backup(path: &Path) -> bool {
    path.file_name()
        .and_then(|name| name.to_str())
        .and_then(|name| name.strip_prefix("ascend-"))
        .and_then(|name| name.strip_suffix(".sqlite3"))
        .is_some_and(|timestamp| {
            chrono::NaiveDateTime::parse_from_str(timestamp, "%Y%m%d-%H%M%S-%f").is_ok()
        })
}

const IMPORT_LIMIT: u64 = 50 * 1024 * 1024;
fn import_reader(path: &Path) -> std::io::Result<std::io::Take<fs::File>> {
    use std::io::Read;
    let file = fs::File::open(path)?;
    if file.metadata()?.len() > IMPORT_LIMIT {
        return Err(std::io::Error::other("Файл больше 50 МБ"));
    }
    // Bound the actual read too: the file can grow after the metadata check.
    Ok(file.take(IMPORT_LIMIT + 1))
}
fn check_import_limit(input: &std::io::Take<fs::File>) -> std::io::Result<()> {
    if input.limit() == 0 {
        Err(std::io::Error::other("Файл больше 50 МБ"))
    } else {
        Ok(())
    }
}
fn atomic_write(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    with_temporary_file(path, |temp| {
        use std::io::Write;
        let mut file = fs::OpenOptions::new()
            .write(true)
            .truncate(true)
            .open(temp)?;
        file.write_all(bytes)?;
        file.sync_all()
    })
}

fn with_temporary_file<E: From<std::io::Error>>(
    path: &Path,
    write: impl FnOnce(&Path) -> std::result::Result<(), E>,
) -> std::result::Result<(), E> {
    let temp = path.with_file_name(format!(
        ".{}.{}.tmp",
        path.file_name().unwrap_or_default().to_string_lossy(),
        Id::new_v4()
    ));
    fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temp)?;
    let result = write(&temp).and_then(|()| fs::rename(&temp, path).map_err(E::from));
    if result.is_err() {
        let _ = fs::remove_file(&temp);
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn failed_backup_maintenance_preserves_read_export_and_blocks_replace() {
        let directory = dir();
        let (repo, _) = Repository::open(&directory).unwrap();
        drop(repo);
        fs::remove_dir_all(directory.join("backups")).unwrap();
        fs::write(directory.join("backups"), b"blocked").unwrap();
        let (mut repo, mut state) = Repository::open(&directory).unwrap();
        assert!(repo.backup_warning.is_some());
        let before = serde_json::to_value(&state).unwrap();
        repo.export_json(&state, &directory.join("recovery.json"))
            .unwrap();
        assert!(repo.replace(&mut state, GameState::default()).is_err());
        assert_eq!(serde_json::to_value(&state).unwrap(), before);
        repo.load().unwrap();
        drop(repo);
        fs::remove_dir_all(directory).unwrap();
    }
    #[test]
    fn journal_edit_and_delete_are_atomic_and_persisted() {
        let directory = dir();
        let (mut repo, mut state) = Repository::open(&directory).unwrap();
        let id = Id::new_v4();
        let day = Local::now().date_naive();
        repo.apply(&mut state, |s| {
            s.journal.push(JournalEntry {
                id,
                day,
                text: "Original".into(),
            });
            Ok(())
        })
        .unwrap();
        assert!(
            repo.apply(&mut state, |s| s.update_journal(id, " ".into()))
                .is_err()
        );
        assert_eq!(repo.load().unwrap().journal[0].text, "Original");
        repo.apply(&mut state, |s| s.update_journal(id, "Edited".into()))
            .unwrap();
        assert_eq!(repo.load().unwrap().journal[0].id, id);
        assert_eq!(repo.load().unwrap().journal[0].day, day);
        assert_eq!(repo.load().unwrap().journal[0].text, "Edited");
        repo.apply(&mut state, |s| s.remove_journal(id)).unwrap();
        assert!(repo.load().unwrap().journal.is_empty());
        drop(repo);
        fs::remove_dir_all(directory).unwrap();
    }
    fn dir() -> PathBuf {
        std::env::temp_dir().join(format!("ascend-test-{}", Id::new_v4()))
    }
    #[test]
    fn retired_profile_data_is_removed_without_changing_progress() {
        let directory = dir();
        let (mut repo, mut state) = Repository::open(&directory).unwrap();
        let quest = add_quest(&mut state);
        let day = Local::now().date_naive();
        state
            .complete(Completion {
                id: Id::new_v4(),
                quest_id: quest,
                seconds: 1500,
                result: "Practice".into(),
                finish_quest: false,
                day,
                at: chrono::Utc::now(),
                utc_offset_seconds: 0,
            })
            .unwrap();
        state.journal.push(JournalEntry {
            id: Id::new_v4(),
            day,
            text: "Keep this entry".into(),
        });
        state.event("profile_created", "Keep this event");
        assert!(state.character_xp_milli > 0);
        let expected = serde_json::to_value(&state).unwrap();
        repo.save(&state).unwrap();
        let retired = GameEvent {
            id: Id::new_v4(),
            at: chrono::Utc::now(),
            kind: RETIRED_EVENT_KIND.into(),
            description: "Retired data".into(),
        };
        repo.conn
            .execute(
                "UPDATE profiles SET data=json_set(data,'$.routine_versions',json('[{}]'),
                 '$.routine_days',json('[{}]')) WHERE id=1",
                [],
            )
            .unwrap();
        repo.conn
            .execute(
                "INSERT INTO game_events(id,data) VALUES(?1,?2)",
                params![retired.id.to_string(), serde_json::to_string(&retired).unwrap()],
            )
            .unwrap();
        let old_revision = repo.revision;
        drop(repo);

        let (mut repo, loaded) = Repository::open(&directory).unwrap();
        assert_eq!(serde_json::to_value(&loaded).unwrap(), expected);
        assert_eq!(repo.revision, old_revision + 1);
        let metadata: String = repo
            .conn
            .query_row("SELECT data FROM profiles WHERE id=1", [], |row| row.get(0))
            .unwrap();
        let metadata: serde_json::Value = serde_json::from_str(&metadata).unwrap();
        assert!(metadata.get("routine_versions").is_none());
        assert!(metadata.get("routine_days").is_none());
        assert_eq!(serde_json::to_value(repo.load().unwrap()).unwrap(), expected);
        assert_eq!(repo.revision, old_revision + 1);

        let mut legacy = expected.clone();
        legacy["routine_versions"] = serde_json::json!([{}]);
        legacy["routine_days"] = serde_json::json!([{}]);
        legacy["events"]
            .as_array_mut()
            .unwrap()
            .push(serde_json::to_value(retired).unwrap());
        let path = directory.join("legacy.json");
        fs::write(&path, serde_json::to_vec(&legacy).unwrap()).unwrap();
        let imported = Repository::read_import(&path).unwrap();
        assert_eq!(serde_json::to_value(imported).unwrap(), expected);
        drop(repo);
        fs::remove_dir_all(directory).unwrap();
    }
    #[test]
    fn roundtrip_conflict_backup_and_import() {
        let dir = dir();
        let (mut a, mut s) = Repository::open(&dir).unwrap();
        s.starter_skills();
        a.save(&s).unwrap();
        let (mut b, mut stale) = Repository::open(&dir).unwrap();
        a.apply(&mut s, |s| {
            s.settings.name = "Анна".into();
            Ok(())
        })
        .unwrap();
        stale.settings.name = "Старая копия".into();
        assert!(matches!(b.save(&stale), Err(StorageError::Conflict)));
        let path = dir.join("export.json");
        a.export_json(&s, &path).unwrap();
        let imported = Repository::read_import(&path).unwrap();
        assert_eq!(imported.settings.name, "Анна");
        let backup = a.backup().unwrap();
        let check = Connection::open(backup).unwrap();
        assert_eq!(
            check
                .query_row("PRAGMA integrity_check", [], |r| r.get::<_, String>(0))
                .unwrap(),
            "ok"
        );
        let loaded = a.load().unwrap();
        assert_eq!(loaded.skills.len(), 11);
        drop(a);
        drop(b);
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn small_edits_leave_history_rows_alone() {
        let directory = dir();
        let (mut repo, mut state) = Repository::open(&directory).unwrap();
        let quest = add_quest(&mut state);
        state
            .complete(Completion {
                id: Id::new_v4(),
                quest_id: quest,
                seconds: 1500,
                result: "Practice".into(),
                finish_quest: false,
                day: Local::now().date_naive(),
                at: chrono::Utc::now(),
                utc_offset_seconds: 0,
            })
            .unwrap();
        repo.save(&state).unwrap();
        let before = repo.conn.total_changes();

        repo.apply(&mut state, |s| {
            s.settings.name = "Updated profile".into();
            Ok(())
        })
        .unwrap();
        assert_eq!(repo.conn.total_changes() - before, 1);

        let before = repo.conn.total_changes();
        repo.apply(&mut state, |s| {
            s.event("test", "Append");
            Ok(())
        })
        .unwrap();
        assert_eq!(repo.conn.total_changes() - before, 2);

        repo.apply(&mut state, |s| {
            s.skills[0].title = "Renamed skill".into();
            s.quests[0].title = "Renamed quest".into();
            Ok(())
        })
        .unwrap();
        let loaded = repo.load().unwrap();
        assert_eq!(loaded.skills, state.skills);
        assert_eq!(loaded.quests, state.quests);
        assert_eq!(loaded.sessions, state.sessions);
        assert_eq!(loaded.events, state.events);
        repo.apply(&mut state, |s| {
            s.events.clear();
            Ok(())
        })
        .unwrap();
        let cleared = repo.load().unwrap();
        assert!(cleared.events.is_empty());
        assert_eq!(cleared.sessions, loaded.sessions);
        assert_eq!(cleared.quests, loaded.quests);
        assert_eq!(cleared.skills, loaded.skills);
        assert_eq!(cleared.journal, loaded.journal);
        drop(repo);
        fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn backup_rotation_keeps_unrelated_files() {
        let directory = dir();
        let (repo, _) = Repository::open(&directory).unwrap();
        let backups = directory.join("backups");
        let unrelated = backups.join("archive.sqlite3");
        let unrelated_dir = backups.join("ascend-20000101-000000-000000000.sqlite3");
        fs::write(&unrelated, b"keep").unwrap();
        fs::create_dir(&unrelated_dir).unwrap();
        for day in 2..=16 {
            fs::write(
                backups.join(format!("ascend-200001{day:02}-000000-000000000.sqlite3")),
                [],
            )
            .unwrap();
        }
        repo.daily_backup().unwrap();
        assert_eq!(fs::read(unrelated).unwrap(), b"keep");
        assert!(unrelated_dir.is_dir());
        let count = fs::read_dir(backups)
            .unwrap()
            .map(|entry| entry.unwrap())
            .filter(|entry| entry.file_type().unwrap().is_file() && is_backup(&entry.path()))
            .count();
        assert_eq!(count, 14);
        drop(repo);
        fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn failed_command_never_mutates_or_writes() {
        let dir = dir();
        let (mut r, mut s) = Repository::open(&dir).unwrap();
        let before = s.settings.name.clone();
        let result = r.apply(&mut s, |s| {
            s.settings.name = "bad".into();
            Err::<(), _>(EngineError::Missing)
        });
        assert!(result.is_err());
        assert_eq!(s.settings.name, before);
        assert_eq!(r.load().unwrap().settings.name, before);
        drop(r);
        fs::remove_dir_all(dir).unwrap();
    }
    fn add_quest(s: &mut GameState) -> Id {
        s.starter_skills();
        let id = Id::new_v4();
        s.create_quest(Quest {
            id,
            title: "Сохранение".into(),
            outcome: "Проверена запись".into(),
            skill_id: s.skills[0].id,
            kind: QuestKind::Daily,
            priority: 2,
            estimate_minutes: 25,
            planned_sessions: 1,
            habit_duration_limited: false,
            habit_duration_start: None,
            difficulty: 1.0,
            bonus_milli: 0,
            deadline: None,
            dependencies: vec![],
            steps: vec![],
            status: Status::Planned,
            created_at: chrono::Utc::now(),
        })
        .unwrap();
        id
    }
    #[test]
    fn active_checkpoint_restores_paused_without_offline_time() {
        let dir = dir();
        let (mut r, mut s) = Repository::open(&dir).unwrap();
        let q = add_quest(&mut s);
        r.save(&s).unwrap();
        s.active = Some(ActiveSession {
            id: Id::new_v4(),
            quest_id: q,
            elapsed_seconds: 137,
            running: true,
            strict: false,
            presence_confirmed: false,
            focus_confirmed: true,
            notes: "Заметка".into(),
        });
        r.checkpoint(&s).unwrap();
        drop(r);
        let (r, s) = Repository::open(&dir).unwrap();
        let a = s.active.unwrap();
        assert_eq!(a.elapsed_seconds, 137);
        assert!(!a.running);
        assert_eq!(a.notes, "Заметка");
        assert_eq!(s.character_xp_milli, 0);
        drop(r);
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn csv_replays_engine_and_duplicate_import_is_idempotent() {
        let dir = dir();
        let (r, mut s) = Repository::open(&dir).unwrap();
        let q = add_quest(&mut s);
        let base = s.clone();
        s.complete(Completion {
            id: Id::new_v4(),
            quest_id: q,
            seconds: 1500,
            result: "=Результат, с запятой и \"кавычками\"".into(),
            finish_quest: true,
            day: Local::now().date_naive(),
            at: chrono::Utc::now(),
            utc_offset_seconds: 10800,
        })
        .unwrap();
        let path = dir.join("sessions.csv");
        r.export_csv(&s, &path).unwrap();
        let merged = Repository::read_csv(&path, &base).unwrap();
        assert_eq!(merged.character_xp_milli, 10000);
        assert_eq!(merged.sessions[0].result, s.sessions[0].result);
        let twice = Repository::read_csv(&path, &merged).unwrap();
        assert_eq!(twice.sessions.len(), 1);
        assert_eq!(twice.character_xp_milli, 10000);
        drop(r);
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn csv_history_replay_preserves_strict_preference_and_session_flags() {
        let dir = dir();
        let (r, mut source) = Repository::open(&dir).unwrap();
        let quest = add_quest(&mut source);
        let mut base = source.clone();
        base.settings.strict_mode = true;
        source
            .complete(Completion {
                id: Id::new_v4(),
                quest_id: quest,
                seconds: 1500,
                result: "Historical practice".into(),
                finish_quest: true,
                day: Local::now().date_naive(),
                at: chrono::Utc::now(),
                utc_offset_seconds: 0,
            })
            .unwrap();
        source.sessions[0].strict = true;
        source.sessions[0].explanation = "=IMPORTDATA(\"example\")".into();
        let path = dir.join("history.csv");
        r.export_csv(&source, &path).unwrap();
        assert!(fs::read_to_string(&path).unwrap().contains("'=IMPORTDATA"));
        let imported = Repository::read_csv(&path, &base).unwrap();
        assert!(imported.settings.strict_mode);
        assert!(imported.sessions[0].strict);
        assert_eq!(imported.sessions[0].seconds, 1500);
        assert_eq!(base.sessions.len(), 0);
        assert!(imported.active.is_none());
        drop(r);
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn csv_rejects_conflicting_session_ids_without_changing_the_base() {
        let directory = dir();
        let (repo, mut state) = Repository::open(&directory).unwrap();
        let quest = add_quest(&mut state);
        state
            .complete(Completion {
                id: Id::new_v4(),
                quest_id: quest,
                seconds: 1500,
                result: "Original result".into(),
                finish_quest: false,
                day: Local::now().date_naive(),
                at: chrono::Utc::now(),
                utc_offset_seconds: 0,
            })
            .unwrap();
        let before = serde_json::to_value(&state).unwrap();
        let path = directory.join("sessions.csv");
        for field in 0..7 {
            let mut conflicting = state.clone();
            let session = &mut conflicting.sessions[0];
            match field {
                0 => session.result = "Changed result".into(),
                1 => session.seconds += 1,
                2 => session.day += chrono::Duration::days(1),
                3 => session.completed_at += chrono::Duration::seconds(1),
                4 => session.utc_offset_seconds = 3600,
                5 => session.completed_quest = true,
                _ => session.strict = true,
            }
            repo.export_csv(&conflicting, &path).unwrap();
            assert!(Repository::read_csv(&path, &state).is_err());
            assert_eq!(serde_json::to_value(&state).unwrap(), before);
        }
        repo.export_csv(&state, &path).unwrap();
        let duplicate = Repository::read_csv(&path, &state).unwrap();
        assert_eq!(duplicate.sessions, state.sessions);
        assert_eq!(duplicate.character_xp_milli, state.character_xp_milli);
        drop(repo);
        fs::remove_dir_all(directory).unwrap();
    }
    #[test]
    fn loads_keep_one_revision_during_concurrent_writes() {
        use std::sync::{Arc, Barrier};
        let dir = dir();
        let (mut reader, mut initial) = Repository::open(&dir).unwrap();
        initial.starter_skills();
        initial.settings.name = "0".into();
        for skill in &mut initial.skills {
            skill.title = "0".into();
        }
        reader.save(&initial).unwrap();
        let barrier = Arc::new(Barrier::new(2));
        let writer_barrier = barrier.clone();
        let writer_dir = dir.clone();
        let writer = std::thread::spawn(move || {
            let (mut writer, mut state) = Repository::open(writer_dir).unwrap();
            writer_barrier.wait();
            for revision in 1..=100 {
                state.settings.name = revision.to_string();
                for skill in &mut state.skills {
                    skill.title = revision.to_string();
                }
                writer.save(&state).unwrap();
            }
        });
        barrier.wait();
        for _ in 0..200 {
            let state = reader.load().unwrap();
            assert!(
                state
                    .skills
                    .iter()
                    .all(|skill| skill.title == state.settings.name)
            );
        }
        writer.join().unwrap();
        assert_eq!(reader.load().unwrap().settings.name, "100");
        drop(reader);
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn imports_remain_bounded_if_a_file_grows_after_opening() {
        use std::io::Read;
        let dir = dir();
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("growing.json");
        fs::write(&path, b"{}").unwrap();
        let mut reader = import_reader(&path).unwrap();
        fs::OpenOptions::new()
            .write(true)
            .open(&path)
            .unwrap()
            .set_len(IMPORT_LIMIT + 4096)
            .unwrap();
        let copied = std::io::copy(&mut reader, &mut std::io::sink()).unwrap();
        assert_eq!(copied, IMPORT_LIMIT + 1);
        assert!(check_import_limit(&reader).is_err());
        assert!(import_reader(&path).is_err());
        assert_eq!(reader.read(&mut [0; 1]).unwrap(), 0);
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn failed_atomic_export_removes_its_temporary_file() {
        let dir = dir();
        fs::create_dir_all(dir.join("occupied")).unwrap();
        assert!(atomic_write(&dir.join("occupied"), b"data").is_err());
        let entries: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .map(|entry| entry.unwrap().file_name())
            .collect();
        assert_eq!(entries, vec![std::ffi::OsString::from("occupied")]);
        fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn csv_export_cannot_replace_the_database_or_its_sidecars() {
        let directory = dir();
        let (mut repo, state) = Repository::open(&directory).unwrap();
        let database = directory.join("ascend.sqlite3");
        let before = fs::read(&database).unwrap();
        for name in ["ascend.sqlite3", "ascend.sqlite3-wal", "ascend.sqlite3-shm"] {
            assert!(repo.export_csv(&state, &directory.join(name)).is_err());
        }
        assert_eq!(fs::read(&database).unwrap(), before);
        repo.load().unwrap();
        repo.export_csv(&state, &directory.join("sessions.csv"))
            .unwrap();
        drop(repo);
        let (repo, _) = Repository::open(&directory).unwrap();
        drop(repo);
        fs::remove_dir_all(directory).unwrap();
    }
    #[test]
    fn csv_unknown_foreign_keys_do_not_change_base() {
        let dir = dir();
        let (r, mut s) = Repository::open(&dir).unwrap();
        let q = add_quest(&mut s);
        s.complete(Completion {
            id: Id::new_v4(),
            quest_id: q,
            seconds: 60,
            result: "Тест".into(),
            finish_quest: true,
            day: Local::now().date_naive(),
            at: chrono::Utc::now(),
            utc_offset_seconds: 0,
        })
        .unwrap();
        let path = dir.join("sessions.csv");
        r.export_csv(&s, &path).unwrap();
        let base = GameState::default();
        assert!(Repository::read_csv(&path, &base).is_err());
        assert_eq!(base.sessions.len(), 0);
        drop(r);
        fs::remove_dir_all(dir).unwrap();
    }
}
