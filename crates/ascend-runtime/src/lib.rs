use ascend_core::*;
use ascend_storage::Repository;
use chrono::{DateTime, FixedOffset, Local, NaiveDate, Utc};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    io::{self, BufRead, Read, Write},
    path::PathBuf,
    sync::{Arc, Mutex},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

/// Time dependencies used by the local runtime.
pub trait Clock: Send + Sync {
    fn now_utc(&self) -> DateTime<Utc>;
    fn today(&self) -> NaiveDate;
    fn utc_offset_seconds(&self) -> i32;
    fn monotonic(&self) -> Instant;
    fn unix_millis(&self) -> u64;
}

#[derive(Debug, Default, Clone, Copy)]
pub struct SystemClock;

impl Clock for SystemClock {
    fn now_utc(&self) -> DateTime<Utc> {
        Utc::now()
    }

    fn today(&self) -> NaiveDate {
        Local::now().date_naive()
    }

    fn utc_offset_seconds(&self) -> i32 {
        Local::now().offset().local_minus_utc()
    }

    fn monotonic(&self) -> Instant {
        Instant::now()
    }

    fn unix_millis(&self) -> u64 {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis()
            .min(u64::MAX as u128) as u64
    }
}

#[derive(Debug)]
struct ManualClockState {
    utc: DateTime<Utc>,
    monotonic: Instant,
    offset_seconds: i32,
}

/// A deterministic clock for runtime and integration tests.
#[derive(Debug)]
pub struct ManualClock {
    state: Mutex<ManualClockState>,
}

impl ManualClock {
    pub fn new(utc: DateTime<Utc>, offset_seconds: i32) -> Self {
        Self {
            state: Mutex::new(ManualClockState {
                utc,
                monotonic: Instant::now(),
                offset_seconds,
            }),
        }
    }

    pub fn advance(&self, duration: Duration) {
        let mut state = self.state.lock().expect("manual clock lock");
        state.utc += chrono::Duration::from_std(duration).expect("valid duration");
        state.monotonic += duration;
    }

    pub fn set_utc(&self, utc: DateTime<Utc>) {
        self.state.lock().expect("manual clock lock").utc = utc;
    }

    pub fn set_offset_seconds(&self, offset_seconds: i32) {
        self.state.lock().expect("manual clock lock").offset_seconds = offset_seconds;
    }
}

impl Clock for ManualClock {
    fn now_utc(&self) -> DateTime<Utc> {
        self.state.lock().expect("manual clock lock").utc
    }

    fn today(&self) -> NaiveDate {
        let state = self.state.lock().expect("manual clock lock");
        let offset = FixedOffset::east_opt(state.offset_seconds).expect("valid UTC offset");
        state.utc.with_timezone(&offset).date_naive()
    }

    fn utc_offset_seconds(&self) -> i32 {
        self.state.lock().expect("manual clock lock").offset_seconds
    }

    fn monotonic(&self) -> Instant {
        self.state.lock().expect("manual clock lock").monotonic
    }

    fn unix_millis(&self) -> u64 {
        self.state
            .lock()
            .expect("manual clock lock")
            .utc
            .timestamp_millis()
            .max(0) as u64
    }
}

mod ai;
use ai::AiPlan;

#[derive(Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
enum Command {
    Load,
    Tick {
        #[serde(default)]
        compact: bool,
    },
    Pause,
    ResetTimer,
    Presence {
        id: Id,
        present: bool,
        observed_at_ms: u64,
    },
    Focus {
        #[serde(default)]
        id: Option<Id>,
        #[serde(default)]
        observed_at_ms: Option<u64>,
        bundle_id: String,
        #[serde(default)]
        host: Option<String>,
        #[serde(default)]
        site_unavailable: bool,
    },
    DiscardSession {
        id: Id,
    },
    Notes {
        #[serde(default)]
        id: Option<Id>,
        text: String,
        #[serde(default)]
        compact: bool,
    },
    Onboard {
        name: String,
        minutes: u32,
        #[serde(default = "default_starter")]
        starter: bool,
    },
    Settings {
        name: String,
        avatar: Option<String>,
        #[serde(default)]
        bio: Option<String>,
        minutes: u32,
        growth: u8,
        #[serde(default)]
        strict: bool,
    },
    ApplyAiQuestPlan {
        scope: Id,
        revision: i64,
        operation_id: Id,
        plan: AiPlan,
    },
    ValidateAiQuestPlan {
        scope: Id,
        revision: i64,
        plan: AiPlan,
    },
    AiQuestReceipt {
        scope: Id,
        operation_id: Id,
    },
    CreateQuest {
        title: String,
        outcome: String,
        skill_id: Id,
        kind: QuestKind,
        priority: u8,
        minutes: u32,
        #[serde(default)]
        planned_sessions: Option<u32>,
        difficulty: f64,
        bonus: u64,
        deadline: Option<NaiveDate>,
        dependencies: Vec<Id>,
        #[serde(default)]
        steps: Vec<QuestStep>,
    },
    UpdateQuest {
        id: Id,
        title: String,
        outcome: String,
        skill_id: Id,
        kind: QuestKind,
        priority: u8,
        minutes: u32,
        #[serde(default = "default_planned_sessions")]
        planned_sessions: u32,
        difficulty: f64,
        bonus: u64,
        #[serde(default)]
        bonus_milli: Option<u64>,
        deadline: Option<NaiveDate>,
        dependencies: Vec<Id>,
        #[serde(default)]
        steps: Vec<QuestStep>,
    },
    CreateSkill {
        title: String,
        domain: Domain,
        prerequisites: Vec<Id>,
        #[serde(flatten)]
        focus_rules: FocusRules,
    },
    UpdateSkill {
        id: Id,
        title: String,
        domain: Domain,
        prerequisites: Vec<Id>,
        #[serde(flatten)]
        focus_rules: FocusRules,
    },
    DeleteSkill {
        id: Id,
    },
    DeleteSkills {
        ids: Vec<Id>,
    },
    DeleteQuests {
        ids: Vec<Id>,
    },
    Verify {
        id: Id,
        evidence: String,
    },
    Plan {
        ids: Vec<Id>,
    },
    Excuse {
        id: Option<Id>,
        reason: String,
    },
    Target {
        skill_id: Id,
        target: f64,
        weight: f64,
        unit: TargetUnit,
        next_week: bool,
    },
    Checkin {
        energy: u8,
        fatigue: u8,
        focus: u8,
        minutes: u32,
        unwell: bool,
    },
    Journal {
        text: String,
    },
    UpdateJournal {
        id: Id,
        text: String,
    },
    DeleteJournal {
        id: Id,
    },
    DeleteJournals {
        ids: Vec<Id>,
    },
    ClearActivity,
    Status {
        id: Id,
        status: Status,
    },
    Start {
        id: Id,
        #[serde(default)]
        strict: bool,
    },
    Complete {
        id: Id,
        quest_id: Id,
        seconds: u32,
        result: String,
        finish: bool,
    },
    Export {
        path: PathBuf,
        csv: bool,
    },
    PreviewImport {
        path: PathBuf,
    },
    ConfirmImport,
    CancelImport,
    Backup,
}
pub struct Engine {
    clock: Arc<dyn Clock>,
    repo: Repository,
    state: GameState,
    pending: Option<(GameState, Option<i64>)>,
    last: Instant,
    fraction: Duration,
    presence: Option<PresenceLease>,
    focus: Option<FocusLease>,
    backup_day: NaiveDate,
    snapshot_day: NaiveDate,
}
type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
fn invalid(text: &str) -> EngineError {
    EngineError::Invalid(text.into())
}
fn default_starter() -> bool {
    true
}
#[derive(Clone, Copy)]
struct PresenceLease {
    id: Id,
    from: Instant,
    until: Instant,
}
#[derive(Clone, Copy)]
struct FocusLease {
    id: Id,
    observed_at_ms: u64,
    from: Instant,
    until: Instant,
    allowed: bool,
}
fn focus_configuration(state: &GameState) -> Option<(Id, FocusRules)> {
    let active = state.active.as_ref()?;
    let quest = state
        .quests
        .iter()
        .find(|quest| quest.id == active.quest_id)?;
    let skill = state
        .skills
        .iter()
        .find(|skill| skill.id == quest.skill_id)?;
    Some((skill.id, skill.focus_rules.clone()))
}
fn reset_focus_after_edit(state: &mut GameState, previous: &Option<(Id, FocusRules)>) -> bool {
    let changed = focus_configuration(state) != *previous;
    if changed {
        let restricts = state
            .active
            .as_ref()
            .is_some_and(|active| state.restricts_focus(active.quest_id));
        if let Some(active) = &mut state.active {
            active.focus_confirmed = !restricts;
        }
    }
    changed
}
impl Engine {
    fn settle_if_needed(&mut self) -> Result<bool> {
        let today = self.clock.today();
        let due = self.state.quests.iter().any(|quest| self.state.quest_deadline_due(quest, today));
        if due {
            self.repo.apply(&mut self.state, |state| {
                state.settle_deadlines(today);
                Ok(())
            })?;
        }
        Ok(due)
    }
    pub fn open(path: PathBuf) -> Result<Self> {
        Self::open_with_clock(path, Arc::new(SystemClock))
    }

    pub fn open_with_clock(path: PathBuf, clock: Arc<dyn Clock>) -> Result<Self> {
        let (mut repo, mut state) = Repository::open(path)?;
        let today = clock.today();
        repo.set_history_day(today);
        if state.habit_history.is_none() {
            repo.apply(&mut state, |_| Ok(()))?;
        }
        repo.checkpoint(&state)?;
        let last = clock.monotonic();
        Ok(Self {
            clock,
            repo,
            state,
            pending: None,
            last,
            fraction: Duration::ZERO,
            presence: None,
            focus: None,
            backup_day: today,
            snapshot_day: today,
        })
    }
    fn advance(&mut self) -> Result<()> {
        let now = self.clock.monotonic();
        let delta = now.saturating_duration_since(self.last);
        let from = self.last;
        self.last = now;
        let restricts = self
            .state
            .active
            .as_ref()
            .is_some_and(|active| self.state.restricts_focus(active.quest_id));
        let focus_ok = self.state.active.as_ref().is_some_and(|active| {
            self.focus
                .as_ref()
                .is_some_and(|lease| lease.id == active.id && lease.allowed && lease.until > now)
        });
        let previous = self.state.active.clone();
        if let Some(a) = &mut self.state.active
            && a.running
        {
            if delta > Duration::from_secs(5) {
                a.running = false;
                self.presence = None;
                self.focus = None;
            } else {
                let mut start = from;
                let mut end = now;
                if a.strict {
                    if let Some(lease) = self.presence.filter(|lease| lease.id == a.id) {
                        start = start.max(lease.from);
                        end = end.min(lease.until);
                    } else {
                        end = start;
                    }
                }
                if restricts {
                    if let Some(lease) =
                        self.focus.filter(|lease| lease.id == a.id && lease.allowed)
                    {
                        start = start.max(lease.from);
                        end = end.min(lease.until);
                    } else {
                        end = start;
                    }
                }
                let eligible = end.saturating_duration_since(start);
                let elapsed = self.fraction + eligible;
                a.elapsed_seconds = a
                    .elapsed_seconds
                    .saturating_add(elapsed.as_secs() as u32)
                    .min(86400);
                self.fraction = elapsed - Duration::from_secs(elapsed.as_secs());
            }
        }
        if let Some(active) = &mut self.state.active {
            active.presence_confirmed = active.strict
                && active.running
                && self
                    .presence
                    .is_some_and(|lease| lease.id == active.id && lease.until > now);
            active.focus_confirmed = !restricts || (active.running && focus_ok);
        }
        if self.state.active != previous
            && let Err(error) = self.repo.checkpoint(&self.state)
        {
            self.state.active = previous;
            return Err(error.into());
        }
        if self.backup_day != self.clock.today() {
            self.repo.maintain_backup();
            self.backup_day = self.clock.today();
        }
        Ok(())
    }
    fn run(&mut self, cmd: Command) -> Result<Value> {
        self.repo.set_history_day(self.clock.today());
        let inspect_ai = matches!(
            &cmd,
            Command::ValidateAiQuestPlan { .. } | Command::AiQuestReceipt { .. }
        );
        let settled = !inspect_ai && self.settle_if_needed()?;
        let compact = matches!(
            &cmd,
            Command::Tick { compact: true }
                | Command::Notes { compact: true, .. }
                | Command::Presence { .. }
                | Command::Focus { .. }
        );
        let mut extra = json!({});
        match cmd {
            Command::Load => {}
            Command::Tick { .. } => self.advance()?,
            Command::Onboard {
                name,
                minutes,
                starter,
            } => {
                self.repo.apply(&mut self.state, |s| {
                    if name.trim().is_empty() || !(5..=1440).contains(&minutes) {
                        return Err(invalid("Укажите имя и время от 5 до 1440 минут"));
                    }
                    s.settings.name = name.trim().into();
                    s.settings.daily_minutes = minutes;
                    s.settings.onboarded = true;
                    if starter {
                        s.starter_skills();
                    }
                    s.event("profile_created", "Профиль создан");
                    Ok(())
                })?;
            }
            Command::Settings {
                name,
                avatar,
                bio,
                minutes,
                growth,
                strict,
            } => {
                self.repo.apply(&mut self.state, |s| {
                    let name = name.trim().chars().take(64).collect::<String>();
                    if name.is_empty() || minutes == 0 || minutes > 1440 || growth > 15 {
                        return Err(invalid("Проверьте настройки профиля"));
                    }
                    s.settings.name = name;
                    s.settings.daily_minutes = minutes;
                    s.settings.growth_percent = growth;
                    s.settings.strict_mode = strict;
                    if let Some(bio) = bio {
                        s.settings.bio = bio.trim().chars().take(140).collect();
                    }
                    if let Some(avatar) = avatar {
                        if avatar.len() > 1_048_576 {
                            return Err(invalid("Изображение профиля слишком большое"));
                        }
                        s.settings.avatar = if avatar.is_empty() {
                            None
                        } else {
                            Some(avatar)
                        };
                    }
                    Ok(())
                })?;
            }
            Command::ApplyAiQuestPlan {
                scope,
                revision,
                operation_id,
                plan,
            } => {
                let request = json!({"revision":revision,"plan":plan});
                self.advance()?;
                let today = self.clock.today();
                let now = self.clock.now_utc();
                let focus_before = focus_configuration(&self.state);
                let result = self.repo.apply_ai_operation(
                    &mut self.state,
                    scope,
                    revision,
                    operation_id,
                    &request,
                    |state| {
                        let result = plan.apply(state, today, now)?;
                        reset_focus_after_edit(state, &focus_before);
                        Ok(result)
                    },
                )?;
                if focus_configuration(&self.state) != focus_before { self.focus = None; }
                extra = json!({"ai_result":result});
            }
            Command::ValidateAiQuestPlan {
                scope,
                revision,
                plan,
            } => {
                if (scope, revision) != self.repo.ai_workspace() {
                    return Err(invalid("Quests changed. Request a new proposal.").into());
                }
                plan.apply(&mut self.state.clone(), self.clock.today(), self.clock.now_utc())?;
                return Ok(json!({"ok":true}));
            }
            Command::AiQuestReceipt {
                scope,
                operation_id,
            } => {
                if scope != self.repo.ai_workspace().0 {
                    return Err(invalid("Quest plan belongs to a different profile").into());
                }
                let receipt = self.repo.ai_operation(operation_id)?;
                return Ok(json!({"ok":true,"extra":{"ai_result":receipt}}));
            }
            Command::CreateQuest {
                title,
                outcome,
                skill_id,
                kind,
                priority,
                minutes,
                planned_sessions,
                difficulty,
                bonus,
                deadline,
                dependencies,
                steps,
            } => {
                self.repo.apply(&mut self.state, |s| {
                    s.create_quest(Quest {
                        id: Id::new_v4(),
                        title: title.trim().into(),
                        outcome: outcome.trim().into(),
                        skill_id,
                        kind,
                        priority,
                        estimate_minutes: minutes,
                        planned_sessions: planned_sessions.unwrap_or(if kind == QuestKind::Habit { 0 } else { 1 }),
                        habit_duration_limited: false,
                        habit_duration_start: Some(self.clock.today()),
                        difficulty,
                        bonus_milli: bonus.saturating_mul(1000),
                        deadline,
                        dependencies,
                        steps,
                        status: Status::Planned,
                        created_at: self.clock.now_utc(),
                    })
                })?;
            }
            Command::UpdateQuest {
                id,
                title,
                outcome,
                skill_id,
                kind,
                priority,
                minutes,
                planned_sessions,
                difficulty,
                bonus,
                bonus_milli,
                deadline,
                dependencies,
                steps,
            } => {
                self.advance()?;
                let focus_before = focus_configuration(&self.state);
                let changed = self.repo.apply(&mut self.state, |s| {
                    s.update_quest(
                        id,
                        Quest {
                            id,
                            title,
                            outcome,
                            skill_id,
                            kind,
                            priority,
                            estimate_minutes: minutes,
                            planned_sessions,
                            habit_duration_limited: false,
                            habit_duration_start: Some(self.clock.today()),
                            difficulty,
                            bonus_milli: bonus_milli.unwrap_or_else(|| bonus.saturating_mul(1000)),
                            deadline,
                            dependencies,
                            steps,
                            status: Status::Planned,
                            created_at: self.clock.now_utc(),
                        },
                    )?;
                    Ok(reset_focus_after_edit(s, &focus_before))
                })?;
                if changed {
                    self.focus = None;
                }
            }
            Command::CreateSkill {
                title,
                domain,
                prerequisites,
                focus_rules,
            } => {
                self.repo.apply(&mut self.state, |s| {
                    if title.trim().is_empty()
                        || prerequisites
                            .iter()
                            .any(|id| !s.skills.iter().any(|skill| skill.id == *id))
                    {
                        return Err(invalid("Проверьте название и зависимости навыка"));
                    }
                    let focus_rules = focus_rules
                        .normalized()
                        .map_err(|_| invalid("Проверьте список приложений и сайтов"))?;
                    let id = s.add_skill(title.trim().into(), domain, prerequisites);
                    if let Some(skill) = s.skills.iter_mut().find(|skill| skill.id == id) {
                        skill.focus_rules = focus_rules;
                    }
                    Ok(())
                })?;
            }
            Command::UpdateSkill {
                id,
                title,
                domain,
                prerequisites,
                focus_rules,
            } => {
                self.advance()?;
                let focus_before = focus_configuration(&self.state);
                let changed = self.repo.apply(&mut self.state, |s| {
                    s.update_skill(id, title, domain, prerequisites, focus_rules)?;
                    Ok(reset_focus_after_edit(s, &focus_before))
                })?;
                if changed {
                    self.focus = None;
                }
            }
            Command::DeleteSkill { id } => {
                self.repo.apply(&mut self.state, |s| s.remove_skill(id))?;
            }
            Command::DeleteSkills { ids } => {
                self.repo.apply(&mut self.state, |s| {
                    for id in ids {
                        s.remove_skill(id)?;
                    }
                    Ok(())
                })?;
                if self.state.active.is_none() {
                    self.focus = None;
                }
            }
            Command::DeleteQuests { ids } => {
                self.repo.apply(&mut self.state, |s| s.remove_quests(&ids))?;
                if self.state.active.is_none() {
                    self.focus = None;
                }
            }
            Command::Verify { id, evidence } => {
                self.repo
                    .apply(&mut self.state, |s| s.verify_mastery(id, evidence))?;
            }
            Command::Plan { ids } => {
                let ids = if ids.is_empty() {
                    ascend_planner::propose(&self.state, self.clock.today())
                } else {
                    ids
                };
                self.repo
                    .apply(&mut self.state, |s| s.commit_plan(self.clock.today(), &ids))?;
            }
            Command::Excuse { id, reason } => {
                self.repo.apply(&mut self.state, |s| {
                    s.excuse(self.clock.today(), id, reason)
                })?;
            }
            Command::Target {
                skill_id,
                target,
                weight,
                unit,
                next_week,
            } => {
                self.repo.apply(&mut self.state, |s| {
                    s.set_target(
                        WeeklyTarget {
                            id: Id::new_v4(),
                            week: GameState::week(self.clock.today())
                                + chrono::Duration::days(if next_week { 7 } else { 0 }),
                            skill_id,
                            target,
                            weight,
                            unit,
                        },
                        self.clock.today(),
                    )
                })?;
            }
            Command::Checkin {
                energy,
                fatigue,
                focus,
                minutes,
                unwell,
            } => {
                self.repo.apply(&mut self.state, |s| {
                    s.checkins.retain(|c| c.day != self.clock.today());
                    s.checkins.push(CheckIn {
                        day: self.clock.today(),
                        energy,
                        fatigue,
                        focus,
                        available_minutes: minutes,
                        unwell,
                    });
                    s.event("checkin", "Самочувствие обновлено");
                    Ok(())
                })?;
            }
            Command::Journal { text } => {
                self.repo.apply(&mut self.state, |s| {
                    if text.trim().is_empty() {
                        return Err(invalid("Введите запись"));
                    }
                    s.journal.push(JournalEntry {
                        id: Id::new_v4(),
                        day: self.clock.today(),
                        text: text.trim().into(),
                    });
                    Ok(())
                })?;
            }
            Command::UpdateJournal { id, text } => {
                self.repo
                    .apply(&mut self.state, |s| s.update_journal(id, text))?;
            }
            Command::DeleteJournal { id } => {
                self.repo.apply(&mut self.state, |s| s.remove_journal(id))?;
            }
            Command::DeleteJournals { ids } => {
                self.repo.apply(&mut self.state, |s| {
                    for id in ids {
                        s.remove_journal(id)?;
                    }
                    Ok(())
                })?;
            }
            Command::ClearActivity => {
                self.repo.apply(&mut self.state, |s| {
                    s.events.clear();
                    Ok(())
                })?;
            }
            Command::Status { id, status } => {
                self.repo
                    .apply(&mut self.state, |s| s.set_quest_status(id, status))?;
            }
            Command::Start { id, strict } => {
                self.repo.apply(&mut self.state, |s| {
                    if s.active.is_some() {
                        return Err(invalid("Сначала завершите текущее занятие"));
                    }
                    let strict = strict || s.settings.strict_mode;
                    let index = s
                        .quests
                        .iter()
                        .position(|q| q.id == id)
                        .ok_or(EngineError::Missing)?;
                    let q = &s.quests[index];
                    if !s.quest_unlocked_on(q, self.clock.today()) {
                        return Err(EngineError::Locked);
                    }
                    if q.status == Status::Paused {
                        return Err(invalid("Сначала возобновите квест"));
                    }
                    if s.habit_ended_on(q, self.clock.today()) || !matches!(q.status, Status::Planned | Status::Active) {
                        return Err(invalid("Квест закрыт"));
                    }
                    if q.kind == QuestKind::Habit
                        && s.sessions
                            .iter()
                            .any(|v| v.quest_id == id && v.day == self.clock.today())
                    {
                        return Err(invalid("Привычка уже выполнена сегодня"));
                    }
                    let skill_id = q.skill_id;
                    let restricts = s
                        .skills
                        .iter()
                        .any(|skill| skill.id == skill_id && skill.focus_rules.restricts_focus());
                    s.active = Some(ActiveSession {
                        id: Id::new_v4(),
                        quest_id: id,
                        elapsed_seconds: 0,
                        running: true,
                        strict,
                        presence_confirmed: false,
                        focus_confirmed: !restricts,
                        notes: String::new(),
                    });
                    s.quests[index].status = Status::Active;
                    Ok(())
                })?;
                self.last = self.clock.monotonic();
                self.fraction = Duration::ZERO;
                self.presence = None;
                self.focus = None;
            }
            Command::Pause => {
                self.advance()?;
                self.repo.apply(&mut self.state, |s| {
                    let restricts = s
                        .active
                        .as_ref()
                        .is_some_and(|active| s.restricts_focus(active.quest_id));
                    if let Some(active) = &mut s.active {
                        active.running = !active.running;
                        active.presence_confirmed = false;
                        if !active.running {
                            active.focus_confirmed = !restricts;
                        }
                    }
                    Ok(())
                })?;
                self.last = self.clock.monotonic();
                self.presence = None;
                self.focus = None;
            }
            Command::ResetTimer => {
                self.advance()?;
                self.repo.apply(&mut self.state, |state| {
                    if let Some(active) = &mut state.active {
                        active.elapsed_seconds = 0;
                    }
                    Ok(())
                })?;
                self.fraction = Duration::ZERO;
                self.last = self.clock.monotonic();
            }
            Command::Focus {
                id,
                observed_at_ms,
                bundle_id,
                host,
                site_unavailable,
            } => {
                self.advance()?;
                let wall = self.clock.unix_millis();
                // Legacy callers have no timestamp. Tagged observations must remain
                // bound to their session and cannot extend a cached browser result.
                let observed_at_ms = observed_at_ms.unwrap_or(wall);
                let age = wall.saturating_sub(observed_at_ms);
                let fresh = observed_at_ms <= wall.saturating_add(100) && age < 2500;
                let matches_session = self
                    .state
                    .active
                    .as_ref()
                    .is_some_and(|active| id.is_none_or(|id| id == active.id));
                let ordered = self
                    .focus
                    .is_none_or(|lease| observed_at_ms >= lease.observed_at_ms);
                let decision = self
                    .state
                    .active
                    .as_ref()
                    .filter(|active| active.running)
                    .map(|active| {
                        (
                            active.id,
                            self.state.focus_allows(
                                active.quest_id,
                                &bundle_id,
                                host.as_deref(),
                                site_unavailable,
                            ),
                        )
                    });
                let now = self.clock.monotonic();
                if fresh && matches_session && ordered {
                    if let Some((id, allowed)) = decision {
                        let until = now + Duration::from_millis(2500 - age);
                        let until = self
                            .focus
                            .filter(|lease| {
                                lease.id == id && lease.observed_at_ms == observed_at_ms
                            })
                            .map_or(until, |lease| lease.until.min(until));
                        if allowed {
                            let from = self
                                .focus
                                .filter(|lease| {
                                    lease.id == id && lease.allowed && lease.until >= now
                                })
                                .map(|lease| lease.from)
                                .unwrap_or(now);
                            self.focus = Some(FocusLease {
                                id,
                                observed_at_ms,
                                from,
                                until,
                                allowed: true,
                            });
                        } else {
                            self.focus = Some(FocusLease {
                                id,
                                observed_at_ms,
                                from: now,
                                until,
                                allowed: false,
                            });
                        }
                    } else {
                        self.focus = None;
                    }
                }
                let confirmed = self.state.active.as_ref().is_some_and(|active| {
                    !self.state.restricts_focus(active.quest_id)
                        || self.focus.as_ref().is_some_and(|lease| {
                            lease.id == active.id && lease.allowed && lease.until > now
                        })
                });
                let previous = self.state.active.clone();
                if let Some(active) = &mut self.state.active {
                    active.focus_confirmed = confirmed;
                }
                if self.state.active != previous
                    && let Err(error) = self.repo.checkpoint(&self.state)
                {
                    self.state.active = previous;
                    self.focus = None;
                    return Err(error.into());
                }
            }
            Command::Presence {
                id,
                present,
                observed_at_ms,
            } => {
                self.advance()?;
                if self
                    .state
                    .active
                    .as_ref()
                    .is_some_and(|a| a.id == id && a.strict && a.running)
                {
                    let now = self.clock.monotonic();
                    let wall = self.clock.unix_millis();
                    let fresh = observed_at_ms <= wall.saturating_add(100)
                        && wall.saturating_sub(observed_at_ms) <= 1000;
                    if present && fresh {
                        let from = self
                            .presence
                            .filter(|lease| lease.id == id && lease.until >= now)
                            .map_or(now, |lease| lease.from);
                        self.presence = Some(PresenceLease {
                            id,
                            from,
                            // Subtract delivery latency so delayed frames cannot extend presence.
                            until: now
                                + Duration::from_millis(1500 - wall.saturating_sub(observed_at_ms)),
                        });
                    } else {
                        self.presence = None;
                    }
                    let previous = self.state.active.clone();
                    if let Some(a) = &mut self.state.active {
                        a.presence_confirmed = self.presence.is_some();
                    }
                    if self.state.active != previous
                        && let Err(error) = self.repo.checkpoint(&self.state)
                    {
                        self.state.active = previous;
                        self.presence = None;
                        return Err(error.into());
                    }
                }
            }
            Command::DiscardSession { id } => {
                if self.state.active.as_ref().is_some_and(|a| a.id == id) {
                    self.repo.apply(&mut self.state, |s| {
                        if let Some(active) = s.active.take()
                            && let Some(quest) =
                                s.quests.iter_mut().find(|q| q.id == active.quest_id)
                            && quest.status == Status::Active
                        {
                            quest.status = Status::Planned;
                        }
                        Ok(())
                    })?;
                    self.presence = None;
                    self.focus = None;
                    self.fraction = Duration::ZERO;
                }
            }
            Command::Notes { id, text, .. } => {
                let previous = self.state.active.clone();
                if let Some(active) = &mut self.state.active
                    && id.is_none_or(|id| id == active.id)
                {
                    active.notes = text;
                }
                if self.state.active != previous
                    && let Err(error) = self.repo.checkpoint(&self.state)
                {
                    self.state.active = previous;
                    return Err(error.into());
                }
            }
            Command::Complete {
                id,
                quest_id,
                seconds,
                result,
                finish,
            } => {
                if !self.state.sessions.iter().any(|session| session.id == id)
                    && let Some(active) = &self.state.active
                    && (active.id == id || active.quest_id == quest_id)
                    && (active.id != id || active.quest_id != quest_id)
                {
                    return Err(invalid("Сначала завершите текущее занятие").into());
                }
                self.repo.apply(&mut self.state, |s| {
                    s.complete(Completion {
                        id,
                        quest_id,
                        seconds,
                        result,
                        finish_quest: finish,
                        day: self.clock.today(),
                        at: self.clock.now_utc(),
                        utc_offset_seconds: self.clock.utc_offset_seconds(),
                    })
                })?;
                if self.state.active.is_none() {
                    self.presence = None;
                    self.focus = None;
                }
            }
            Command::Export { path, csv } => {
                if csv {
                    self.repo.export_csv(&self.state, &path)?;
                } else {
                    self.repo.export_json(&self.state, &path)?;
                }
                extra = json!({"file":path});
            }
            Command::PreviewImport { path } => {
                if self.state.active.as_ref().is_some_and(|a| a.strict) {
                    return Err(invalid("Завершите строгую сессию перед импортом данных").into());
                }
                self.pending = None;
                let imported = if path.extension().is_some_and(|v| v == "csv") {
                    Repository::read_csv(&path, &self.state)?
                } else {
                    Repository::read_import(&path)?
                };
                extra = json!({"preview":{"name":imported.settings.name,"skills":imported.skills.len(),"quests":imported.quests.len(),"sessions":imported.sessions.len()}});
                let base = path
                    .extension()
                    .is_some_and(|v| v == "csv")
                    .then(|| self.repo.revision());
                self.pending = Some((imported, base));
            }
            Command::ConfirmImport => {
                if self.state.active.as_ref().is_some_and(|a| a.strict) {
                    return Err(invalid("Завершите строгую сессию перед импортом данных").into());
                }
                let (imported, base) = self
                    .pending
                    .take()
                    .ok_or_else(|| invalid("Сначала выберите файл"))?;
                if base.is_some_and(|revision| revision != self.repo.revision()) {
                    return Err(invalid(
                        "Данные изменились. Обновите предпросмотр CSV перед импортом",
                    )
                    .into());
                }
                self.repo.replace(&mut self.state, imported)?;
                self.presence = None;
                self.focus = None;
                self.fraction = Duration::ZERO;
                self.last = self.clock.monotonic();
            }
            Command::CancelImport => {
                self.pending = None;
            }
            Command::Backup => {
                let backup = self.repo.backup()?;
                self.repo.maintain_backup();
                extra = json!({"file":backup});
            }
        }
        if compact && !settled && self.snapshot_day == self.clock.today() {
            Ok(
                json!({"ok": true, "backup_warning": self.repo.backup_warning, "timer": {"active": self.state.active}}),
            )
        } else {
            self.snapshot_day = self.clock.today();
            Ok(self.response(extra))
        }
    }
    fn response(&self, extra: Value) -> Value {
        let s = &self.state;
        let today = self.clock.today();
        let (l, current, next) = ascend_core::xp::level(ascend_core::xp::rated_milli(s));
        let d = ascend_core::discipline::calculate(s, today);
        let r = ascend_planner::recommend(s, today);
        let history:Vec<_>=ascend_planner::history(s,today,ascend_planner::history_span(s,today)).iter().map(|v|json!({"day":v.day,"minutes":v.minutes,"xp":v.xp,"fatigue":v.fatigue,"discipline":v.discipline})).collect();
        let targets: Vec<_> = s
            .targets
            .iter()
            .map(|t| json!({"id":t.id,"actual":ascend_core::balance::actual(s,t)}))
            .collect();
        let attrs: Vec<_> = ascend_core::character::attributes(s, today)
            .iter()
            .map(|(name, value)| json!({"name":name,"value":value}))
            .collect();
        let (scope, revision) = self.repo.ai_workspace();
        // Present day-specific status without changing the stored recurring quest.
        let mut displayed_state = json!(s);
        if let Some(quests) = displayed_state["quests"].as_array_mut() {
            for (row, q) in quests.iter_mut().zip(&s.quests) {
                if q.kind == QuestKind::Habit {
                    row["daily_status"] = json!(s.quest_status_on(q, today));
                    row["habit_ended"] = json!(s.habit_ended_on(q, today));
                }
            }
        }
        json!({"ok":true,"metadata":build_identity(),"backup_warning":self.repo.backup_warning,"state":displayed_state,"ai_workspace":{"scope":scope,"revision":revision},"summary":{"today":today,"week":GameState::week(today),"level":l,"level_xp":current as f64/1000.0,"next_xp":next as f64/1000.0,"discipline":d.score,"preliminary":d.preliminary,"balance":ascend_core::balance::development(s,GameState::week(today)),"suggested_minutes":r.suggested_minutes,"recommendation":r.title,"recommendation_detail":r.explanation,"proposed":ascend_planner::propose(s,today),"unlocked_skills":s.skills.iter().filter(|v|s.skill_unlocked(v)).map(|v|v.id).collect::<Vec<_>>(),"unlocked_quests":s.quests.iter().filter(|v|s.quest_unlocked_on(v,today)).map(|v|v.id).collect::<Vec<_>>(),"attributes":attrs,"history":history,"targets":targets,"directory":self.repo.directory},"extra":extra})
    }
}
/// Decode and execute one newline-delimited JSON command.
///
/// The returned value is always the response frame used by the macOS bridge.
/// Protocol errors are encoded as `ok: false` values so callers can keep the
/// existing one-request/one-response framing.
pub fn execute_json(engine: &mut Engine, line: &[u8]) -> Value {
    let response = serde_json::from_slice::<Command>(line)
        .map_err(|error| Box::new(error) as Box<dyn std::error::Error>)
        .and_then(|command| engine.run(command));
    response.unwrap_or_else(|error| json!({"ok": false, "error": error.to_string()}))
}

const MAX_COMMAND_BYTES: u64 = 50 * 1024 * 1024;
fn read_command(input: &mut impl BufRead) -> io::Result<Option<Vec<u8>>> {
    let mut line = Vec::new();
    input
        .take(MAX_COMMAND_BYTES + 1)
        .read_until(b'\n', &mut line)?;
    if line.len() as u64 > MAX_COMMAND_BYTES {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "Команда больше 50 МБ",
        ));
    }
    Ok((!line.is_empty()).then_some(line))
}
fn build_identity() -> Value {
    let mut identity: Value = serde_json::from_str(include_str!("../../../assets/Version.json"))
        .expect("valid build identity");
    identity["engine_version"] = json!(env!("CARGO_PKG_VERSION"));
    identity
}
pub fn run_stdio() -> Result<()> {
    let args: Vec<_> = std::env::args().collect();
    if args.iter().any(|arg| arg == "--version") {
        println!("{}", build_identity());
        return Ok(());
    }
    let path = args
        .iter()
        .position(|v| v == "--data-dir")
        .and_then(|i| args.get(i + 1))
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            PathBuf::from(std::env::var_os("HOME").unwrap_or_default())
                .join("Library/Application Support/ASCEND")
        });
    let mut engine = match Engine::open(path) {
        Ok(v) => v,
        Err(e) => {
            println!("{}", json!({"ok":false,"error":e.to_string()}));
            return Err(e);
        }
    };
    let mut out = io::BufWriter::new(io::stdout().lock());
    let mut input = io::stdin().lock();
    loop {
        let line = match read_command(&mut input) {
            Ok(Some(line)) => line,
            Ok(None) => break,
            Err(error) => {
                writeln!(out, "{}", json!({"ok": false, "error": error.to_string()}))?;
                out.flush()?;
                break;
            }
        };
        let value = execute_json(&mut engine, &line);
        writeln!(out, "{value}")?;
        out.flush()?;
    }
    if let Some(a) = &mut engine.state.active {
        a.running = false;
        a.presence_confirmed = false;
        engine.repo.checkpoint(&engine.state)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn json_protocol_preserves_one_response_per_command() {
        let directory = std::env::temp_dir().join(format!("ascend-json-protocol-{}", Id::new_v4()));
        let mut engine = Engine::open(directory.clone()).unwrap();

        let load = execute_json(&mut engine, br#"{"command":"load"}"#);
        assert_eq!(load["ok"], true);
        assert!(load["state"].is_object());

        let unknown = execute_json(&mut engine, br#"{"command":"unknown_command"}"#);
        assert_eq!(unknown["ok"], false);
        assert!(
            unknown["error"]
                .as_str()
                .unwrap()
                .contains("unknown variant")
        );

        let malformed = execute_json(&mut engine, br#"{"command":"load"#);
        assert_eq!(malformed["ok"], false);
        assert!(malformed["error"].is_string());

        drop(engine);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn paused_quests_reject_start_and_manual_completion_until_resumed() {
        let directory = std::env::temp_dir().join(format!("ascend-paused-{}", Id::new_v4()));
        let start = NaiveDate::from_ymd_opt(2026, 11, 15).unwrap().and_hms_opt(12, 0, 0).unwrap().and_utc();
        let clock = Arc::new(ManualClock::new(start, 3600));
        let mut engine = Engine::open_with_clock(directory.clone(), clock.clone()).unwrap();
        let cmd = |v| serde_json::from_value::<Command>(v).unwrap();
        engine.run(cmd(json!({"command":"create_skill","title":"Study","domain":"Mind","prerequisites":[]}))).unwrap();
        let skill = engine.state.skills[0].id;
        for (kind, sessions) in [("Daily", 1), ("Habit", 0)] {
            engine.run(cmd(json!({"command":"create_quest","title":kind,"outcome":"","skill_id":skill,
                "kind":kind,"priority":2,"minutes":25,"planned_sessions":sessions,"difficulty":1,"bonus":0,"dependencies":[]}))).unwrap();
            let id = engine.state.quests.last().unwrap().id;
            engine.run(Command::Status { id, status: Status::Paused }).unwrap();
            let before = engine.state.character_xp_milli;
            let finish = |session| Command::Complete { id: session, quest_id: id, seconds: 1500, result: "Done".into(), finish: true };
            assert!(engine.run(Command::Start { id, strict: false }).is_err());
            assert!(engine.run(finish(Id::new_v4())).is_err());
            assert!(!ascend_planner::propose(&engine.state, clock.today()).contains(&id));
            assert_eq!(engine.state.character_xp_milli, before);
            let (scope, revision) = engine.repo.ai_workspace();
            engine.run(cmd(json!({"command":"apply_ai_quest_plan","scope":scope,"revision":revision,
                "operation_id":Id::new_v4(),"plan":{"creates":[],"updates":[{"id":id,"status":"Planned"}],"deletes":[],"archives":[]}}))).unwrap();
            engine.run(Command::Start { id, strict: false }).unwrap();
            let session = engine.state.active.as_ref().unwrap().id;
            engine.run(finish(session)).unwrap();
            assert!(engine.state.character_xp_milli > before);
        }
        drop(engine);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn shortening_habit_preserves_todays_obligation_for_manual_and_ai_edits() {
        for via_ai in [false, true] {
            let directory = std::env::temp_dir().join(format!("ascend-shorten-{}", Id::new_v4()));
            let start = NaiveDate::from_ymd_opt(2026, 11, 15).unwrap().and_hms_opt(12, 0, 0).unwrap().and_utc();
            let clock = Arc::new(ManualClock::new(start, 3600));
            let mut engine = Engine::open_with_clock(directory.clone(), clock.clone()).unwrap();
            let cmd = |v| serde_json::from_value::<Command>(v).unwrap();
            engine.run(cmd(json!({"command":"create_skill","title":"Study","domain":"Mind","prerequisites":[]}))).unwrap();
            let skill = engine.state.skills[0].id;
            engine.run(cmd(json!({"command":"create_quest","title":"Habit","outcome":"","skill_id":skill,
                "kind":"Habit","priority":2,"minutes":25,"planned_sessions":30,"difficulty":1,"bonus":0,"dependencies":[]}))).unwrap();
            let id = engine.state.quests[0].id;
            let day1 = clock.today();
            let finish = |session| Command::Complete { id: session, quest_id: id, seconds: 1500, result: "Done".into(), finish: true };
            engine.run(finish(Id::new_v4())).unwrap();
            clock.advance(Duration::from_secs(9 * 86400));
            let day10 = clock.today();
            if via_ai {
                let (scope, revision) = engine.repo.ai_workspace();
                engine.run(cmd(json!({"command":"apply_ai_quest_plan","scope":scope,"revision":revision,
                    "operation_id":Id::new_v4(),"plan":{"creates":[],"updates":[{"id":id,"planned_sessions":7}],"deletes":[],"archives":[]}}))).unwrap();
            } else {
                engine.run(cmd(json!({"command":"update_quest","id":id,"title":"Habit","outcome":"","skill_id":skill,
                    "kind":"Habit","priority":2,"minutes":25,"planned_sessions":7,"difficulty":1,"bonus":0,"dependencies":[]}))).unwrap();
            }
            assert_eq!(engine.state.quests[0].planned_sessions, 7);
            let score = |s: &GameState, day| ascend_core::discipline::calculate(s, day).score.unwrap();
            assert!((score(&engine.state, day10) - 10.0).abs() < 1e-9);
            assert_eq!(score(&engine.state, day1), 100.0);
            drop(engine);
            let mut engine = Engine::open_with_clock(directory.clone(), clock.clone()).unwrap();
            let q = &engine.state.quests[0];
            assert_eq!(engine.state.quest_status_on(q, day10), Status::Planned);
            assert!(!engine.state.habit_ended_on(q, day10));
            assert!(ascend_planner::propose(&engine.state, day10).contains(&id));
            engine.run(Command::Start { id, strict: false }).unwrap();
            let session = engine.state.active.as_ref().unwrap().id;
            engine.run(finish(session)).unwrap();
            assert_eq!(engine.state.quest_status_on(&engine.state.quests[0], day10), Status::Completed);
            assert!((score(&engine.state, day10) - 20.0).abs() < 1e-9);
            clock.advance(Duration::from_secs(86400));
            let day11 = clock.today();
            assert!(engine.state.habit_ended_on(&engine.state.quests[0], day11));
            assert!(engine.run(Command::Start { id, strict: false }).is_err());
            assert!(engine.run(finish(Id::new_v4())).is_err());
            assert!((score(&engine.state, day11) - 20.0).abs() < 1e-9);
            drop(engine);
            std::fs::remove_dir_all(directory).unwrap();
        }
    }

    #[test]
    fn habit_history_survives_priority_pause_deletion_and_restart() {
        let directory = std::env::temp_dir().join(format!("ascend-habit-history-{}", Id::new_v4()));
        let start = NaiveDate::from_ymd_opt(2026, 11, 15).unwrap().and_hms_opt(12, 0, 0).unwrap().and_utc();
        let clock = Arc::new(ManualClock::new(start, 3600));
        let mut engine = Engine::open_with_clock(directory.clone(), clock.clone()).unwrap();
        let cmd = |v| serde_json::from_value::<Command>(v).unwrap();
        engine.run(cmd(json!({"command":"create_skill","title":"Study","domain":"Mind","prerequisites":[]}))).unwrap();
        let skill = engine.state.skills[0].id;
        for (title, priority) in [("High", 3), ("Low", 1)] {
            engine.run(cmd(json!({"command":"create_quest","title":title,"outcome":"","skill_id":skill,
                "kind":"Habit","priority":priority,"minutes":25,"planned_sessions":0,"difficulty":1,"bonus":0,"dependencies":[]}))).unwrap();
        }
        let high = engine.state.quests[0].id;
        let low = engine.state.quests[1].id;
        let day1 = clock.today();
        let score = |s: &GameState, day| ascend_core::discipline::calculate(s, day).score.unwrap();
        let finish = |id| Command::Complete { id: Id::new_v4(), quest_id: id, seconds: 1500, result: "Done".into(), finish: true };
        engine.run(finish(high)).unwrap();
        assert_eq!(score(&engine.state, day1), 75.0);
        clock.advance(Duration::from_secs(86400));
        engine.run(Command::Status { id: low, status: Status::Paused }).unwrap();
        let (scope, revision) = engine.repo.ai_workspace();
        engine.run(cmd(json!({"command":"apply_ai_quest_plan","scope":scope,"revision":revision,
            "operation_id":Id::new_v4(),"plan":{"creates":[],"updates":[{"id":high,"priority":1}],"deletes":[],"archives":[]}}))).unwrap();
        assert_eq!(score(&engine.state, day1), 75.0);
        assert_eq!(score(&engine.state, clock.today()), 37.5);
        clock.advance(Duration::from_secs(86400));
        engine.run(finish(high)).unwrap();
        let expected = 400.0 / 9.0;
        assert!((score(&engine.state, clock.today()) - expected).abs() < 1e-9);
        let xp = engine.state.character_xp_milli;
        engine.run(Command::DeleteQuests { ids: vec![high, low] }).unwrap();
        assert_eq!(engine.state.quests.len(), 1);
        assert_eq!(engine.state.quests[0].status, Status::Cancelled);
        assert_eq!(engine.state.character_xp_milli, xp);
        assert_eq!(engine.state.skills[0].xp_milli, xp);
        assert_eq!(engine.state.sessions.len(), 2);
        clock.advance(Duration::from_secs(86400));
        drop(engine);
        let reopened = Engine::open_with_clock(directory.clone(), clock.clone()).unwrap();
        assert_eq!(score(&reopened.state, day1), 75.0);
        assert!((score(&reopened.state, clock.today()) - expected).abs() < 1e-9);
        assert_eq!(reopened.state.character_xp_milli, xp);
        assert_eq!(reopened.state.sessions.len(), 2);
        let path = directory.join("history.json");
        reopened.repo.export_json(&reopened.state, &path).unwrap();
        let imported = Repository::read_import(&path).unwrap();
        assert_eq!(imported.habit_history, reopened.state.habit_history);
        assert_eq!(score(&imported, day1), 75.0);
        drop(reopened);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn archived_skill_preserves_habit_cap_and_history_after_reopen() {
        let directory = std::env::temp_dir().join(format!("ascend-archive-skill-{}", Id::new_v4()));
        let start = NaiveDate::from_ymd_opt(2026, 11, 15).unwrap().and_hms_opt(12, 0, 0).unwrap().and_utc();
        let clock = Arc::new(ManualClock::new(start, 3600));
        let mut engine = Engine::open_with_clock(directory.clone(), clock.clone()).unwrap();
        let cmd = |v| serde_json::from_value::<Command>(v).unwrap();
        for title in ["First", "Second"] {
            engine.run(cmd(json!({"command":"create_skill","title":title,"domain":"Mind","prerequisites":[]}))).unwrap();
        }
        let first = engine.state.skills[0].id;
        let second = engine.state.skills[1].id;
        for (title, skill_id) in [("A", first), ("B", first), ("C", second)] {
            engine.run(cmd(json!({"command":"create_quest","title":title,"outcome":"","skill_id":skill_id,
                "kind":"Habit","priority":2,"minutes":25,"planned_sessions":0,"difficulty":2,"bonus":0,"dependencies":[]}))).unwrap();
        }
        let ids: Vec<_> = engine.state.quests.iter().map(|q| q.id).collect();
        let finish = |id| Command::Complete { id: Id::new_v4(), quest_id: id, seconds: 1500, result: "Done".into(), finish: true };
        engine.run(finish(ids[0])).unwrap();
        engine.run(finish(ids[1])).unwrap();
        let before = ascend_core::discipline::calculate(&engine.state, clock.today()).score;
        assert_eq!(engine.state.character_xp_milli, 4000);
        engine.run(Command::DeleteSkill { id: first }).unwrap();
        assert!(engine.state.skills[0].archived);
        assert_eq!(ascend_core::discipline::calculate(&engine.state, clock.today()).score, before);
        drop(engine);
        let mut engine = Engine::open_with_clock(directory.clone(), clock.clone()).unwrap();
        engine.run(finish(ids[2])).unwrap();
        assert_eq!(engine.state.character_xp_milli, 4000);
        assert_eq!(engine.state.sessions.len(), 3);
        assert_eq!(engine.state.sessions[2].reward_milli, 0);
        assert_eq!(ascend_core::discipline::calculate(&engine.state, clock.today()).score, Some(100.0));
        engine.state.validate().unwrap();
        drop(engine);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn explicit_bulk_deletes_are_atomic() {
        let directory = std::env::temp_dir().join(format!("ascend-bulk-delete-{}", Id::new_v4()));
        let mut engine = Engine::open(directory.clone()).unwrap();
        let cmd = |v| serde_json::from_value::<Command>(v).unwrap();
        engine.run(cmd(json!({"command":"onboard","name":"Test","minutes":90,"starter":false}))).unwrap();
        for name in ["First", "Second"] {
            engine.run(cmd(json!({"command":"create_skill","title":name,"domain":"Mind","prerequisites":[]}))).unwrap();
            engine.run(cmd(json!({"command":"journal","text":name}))).unwrap();
        }
        let skills: Vec<_> = engine.state.skills.iter().map(|s| s.id).collect();
        let entries: Vec<_> = engine.state.journal.iter().map(|j| j.id).collect();
        for title in ["A", "B"] {
            engine.run(cmd(json!({"command":"create_quest","title":title,"outcome":"","skill_id":skills[0],"kind":"Daily","priority":2,"minutes":25,"difficulty":1,"bonus":0,"dependencies":[]}))).unwrap();
        }
        let quests: Vec<_> = engine.state.quests.iter().map(|q| q.id).collect();
        assert!(engine.run(Command::DeleteJournals { ids: vec![entries[0], Id::new_v4()] }).is_err());
        assert_eq!(engine.state.journal.len(), 2);
        assert!(engine.run(Command::DeleteSkills { ids: vec![skills[0], Id::new_v4()] }).is_err());
        assert_eq!(engine.state.skills.len(), 2);
        assert_eq!(engine.state.quests.len(), 2);
        assert!(engine.run(Command::DeleteQuests { ids: vec![quests[0], Id::new_v4()] }).is_err());
        assert_eq!(engine.state.quests.len(), 2);
        engine.run(Command::DeleteQuests { ids: quests }).unwrap();
        engine.run(Command::DeleteJournals { ids: entries }).unwrap();
        engine.run(Command::DeleteSkills { ids: skills }).unwrap();
        drop(engine);
        let reopened = Engine::open(directory.clone()).unwrap();
        assert!(reopened.state.quests.is_empty());
        assert!(reopened.state.journal.is_empty());
        assert!(reopened.state.skills.is_empty());
        reopened.state.validate().unwrap();
        drop(reopened);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn command_reader_bounds_unterminated_input_and_keeps_record_boundaries() {
        let mut input = io::Cursor::new(b"{\"command\":\"load\"}\n{\"command\":\"pause\"}");
        assert!(matches!(
            serde_json::from_slice::<Command>(&read_command(&mut input).unwrap().unwrap()).unwrap(),
            Command::Load
        ));
        assert!(matches!(
            serde_json::from_slice::<Command>(&read_command(&mut input).unwrap().unwrap()).unwrap(),
            Command::Pause
        ));
        assert!(read_command(&mut input).unwrap().is_none());
        let mut infinite = io::BufReader::new(io::repeat(b'x'));
        assert_eq!(
            read_command(&mut infinite).unwrap_err().kind(),
            io::ErrorKind::InvalidData
        );
    }
    #[test]
    fn ai_complex_sql_plan_is_atomic_and_preserves_history() {
        let directory = std::env::temp_dir().join(format!("ascend-ai-complex-{}", Id::new_v4()));
        let mut engine = Engine::open(directory.clone()).unwrap();
        let cmd = |v| serde_json::from_value::<Command>(v).unwrap();
        engine
            .run(cmd(
                json!({"command":"onboard","name":"Test","minutes":90,"starter":false}),
            ))
            .unwrap();
        engine
            .run(cmd(
                json!({"command":"create_skill","title":"SQL","domain":"Mind","prerequisites":[]}),
            ))
            .unwrap();
        let skill = engine.state.skills[0].id;
        let confirmed = |engine: &Engine, plan: Value| {
            let (scope, revision) = engine.repo.ai_workspace();
            json!({"command":"apply_ai_quest_plan","scope":scope,"revision":revision,
                "operation_id":Id::new_v4(),"plan":plan})
        };
        let make = |reference: &str, title: &str, deps: Vec<String>, review: bool| {
            json!({
                "ref":reference,"title":title,"outcome":"Practice SQL","skill_id":skill,"minutes":60,
                "planned_sessions":if review {1} else {3},"priority":2,"difficulty":1.0,
                "steps":if review {vec![]} else {vec!["Rewrite", "Examples", "Practice", "Extra practice"]},"dependencies":deps
            })
        };
        engine.run(cmd(confirmed(&engine, json!({"creates":[make("new:old1","Old history",vec![],false),make("new:old2","Old delete",vec![],false)],"updates":[],"deletes":[],"archives":[]})))).unwrap();
        let old1 = engine
            .state
            .quests
            .iter()
            .find(|q| q.title == "Old history")
            .unwrap()
            .id;
        let old2 = engine
            .state
            .quests
            .iter()
            .find(|q| q.title == "Old delete")
            .unwrap()
            .id;
        engine
            .run(cmd(json!({"command":"plan","ids":[old1]})))
            .unwrap();
        let completed_session = Id::new_v4();
        engine
            .run(cmd(
                json!({"command":"complete","id":completed_session,"quest_id":old1,
            "seconds":3600,"result":"Completed SQL practice","finish":false}),
            ))
            .unwrap();
        let history_before = engine.state.sessions.clone();
        let xp_before = engine.state.character_xp_milli;
        let before = engine.state.quests.clone();
        let skills_before = engine.state.skills.clone();
        let mut creates = Vec::new();
        let mut parents = Vec::new();
        for i in 1..=7 {
            let reference = format!("new:chapter-{i}");
            creates.push(make(&reference, &format!("Chapter {i}"), parents, false));
            parents = vec![reference];
            if i % 2 == 0 {
                let a = format!("new:review-{i}-a");
                let b = format!("new:review-{i}-b");
                creates.push(make(&a, &format!("Review {i} A"), parents.clone(), true));
                creates.push(make(&b, &format!("Review {i} B"), parents, true));
                parents = vec![a, b];
            }
        }
        creates.reverse();
        let bad = vec![
            make("new:a", "A", vec!["new:b".into()], false),
            make("new:b", "B", vec!["new:a".into()], false),
        ];
        assert!(
            engine
                .run(cmd(confirmed(
                    &engine,
                    json!({"creates":bad,"updates":[],"deletes":[old2],"archives":[old1]})
                )))
                .is_err()
        );
        assert_eq!(engine.state.quests, before);
        assert!(
            engine
                .run(cmd(confirmed(
                    &engine,
                    json!({"creates":[],"updates":[],"deletes":[old1],"archives":[]})
                )))
                .is_err()
        );
        assert_eq!(engine.state.quests, before);
        let payload = confirmed(
            &engine,
            json!({"creates":creates,"updates":[],"deletes":[old2],"archives":[old1]}),
        );
        let mut preview = payload.clone();
        preview["command"] = json!("validate_ai_quest_plan");
        assert!(engine.run(cmd(preview)).is_ok());
        assert_eq!(engine.state.quests, before);
        let mut stale = payload.clone();
        stale["revision"] = json!(engine.repo.ai_workspace().1 - 1);
        assert!(engine.run(cmd(stale)).is_err());
        assert_eq!(engine.state.quests, before);
        let mut wrong_profile = payload.clone();
        wrong_profile["scope"] = json!(Id::new_v4());
        assert!(engine.run(cmd(wrong_profile)).is_err());
        let result = engine.run(cmd(payload.clone())).unwrap()["extra"]["ai_result"].clone();
        assert_eq!(result["created"], 13);
        assert_eq!(result["quest_ids"].as_array().unwrap().len(), 13);
        assert_eq!(engine.state.sessions, history_before);
        assert_eq!(engine.state.character_xp_milli, xp_before);
        let list = engine.run(Command::Load).unwrap();
        assert_eq!(list["state"]["quests"].as_array().unwrap().len(), 14);
        assert_eq!(
            engine.run(cmd(payload.clone())).unwrap()["extra"]["ai_result"],
            result
        );
        let mut different = payload.clone();
        different["plan"]["creates"] = json!([]);
        assert!(engine.run(cmd(different)).is_err());
        assert_eq!(engine.state.quests.len(), 14);
        assert_eq!(engine.state.skills, skills_before);
        assert!(
            engine
                .state
                .quests
                .iter()
                .any(|q| q.id == old1 && q.status == Status::Cancelled)
        );
        assert!(!engine.state.quests.iter().any(|q| q.id == old2));
        assert_eq!(
            engine
                .state
                .quests
                .iter()
                .filter(|q| q.title.starts_with("Chapter")
                    && q.planned_sessions == 3
                    && q.estimate_minutes == 60
                    && q.steps.len() == 4)
                .count(),
            7
        );
        assert_eq!(
            engine
                .state
                .quests
                .iter()
                .filter(|q| q.title.starts_with("Review")
                    && q.planned_sessions == 1
                    && q.dependencies.len() == 1)
                .count(),
            6
        );
        assert!(
            engine
                .state
                .plans
                .iter()
                .any(|p| p.items.iter().any(|i| i.quest_id == old1))
        );
        engine.state.validate().unwrap();
        drop(engine);
        let mut reopened = Engine::open(directory.clone()).unwrap();
        assert_eq!(
            reopened.run(cmd(payload)).unwrap()["extra"]["ai_result"],
            result
        );
        assert_eq!(reopened.state.quests.len(), 14);
        drop(reopened);
        std::fs::remove_dir_all(directory).unwrap();
    }
    #[test]
    fn ai_quest_step_and_deadline_edits_preserve_history_and_freeze_rewards() {
        let directory = std::env::temp_dir().join(format!("ascend-ai-steps-{}", Id::new_v4()));
        let mut engine = Engine::open(directory.clone()).unwrap();
        let cmd = |v| serde_json::from_value::<Command>(v).unwrap();
        engine
            .run(cmd(
                json!({"command":"create_skill","title":"SQL","domain":"Mind","prerequisites":[]}),
            ))
            .unwrap();
        let skill = engine.state.skills[0].id;
        let done = Id::new_v4();
        engine.run(cmd(json!({"command":"create_quest","title":"Existing","outcome":"","skill_id":skill,
            "kind":"Project","priority":1,"minutes":30,"planned_sessions":3,"difficulty":1,"bonus":3,"dependencies":[],
            "steps":[{"id":Id::new_v4(),"title":"Read","done":false},{"id":done,"title":"Read","done":true}]}))).unwrap();
        let id = engine.state.quests[0].id;
        engine
            .run(cmd(
                json!({"command":"complete","id":Id::new_v4(),"quest_id":id,
                "seconds":1800,"result":"Saved practice","finish":false}),
            ))
            .unwrap();
        let sessions_before = engine.state.sessions.clone();
        let xp_before = engine.state.character_xp_milli;
        let (scope, revision) = engine.repo.ai_workspace();
        let make = |steps: Vec<&str>, deadline: &str| {
            json!({"command":"apply_ai_quest_plan",
            "scope":scope,"revision":revision,"operation_id":Id::new_v4(),"plan":{"creates":[],
            "updates":[{"id":id,"steps":steps,"deadline":deadline}],
            "deletes":[],"archives":[]}})
        };
        let mut forbidden = make(vec!["Read"], "2030-01-03");
        forbidden["plan"]["updates"][0]["kind"] = json!("Daily");
        forbidden["plan"]["updates"][0]["bonus_milli"] = json!(0);
        assert!(engine.run(cmd(forbidden)).is_err());
        assert!(engine.run(cmd(make(vec![], "2027-01-03"))).is_err());
        assert!(engine.run(cmd(make(vec!["Read"], "2027-02-29"))).is_err());
        engine
            .run(cmd(make(vec!["Read", "Practice"], "2030-01-03")))
            .unwrap();
        let quest = &engine.state.quests[0];
        assert_eq!(quest.kind, QuestKind::Project);
        assert_eq!(quest.bonus_milli, 3000);
        assert_eq!(quest.planned_sessions, 3);
        assert_eq!(quest.estimate_minutes, 30);
        assert_eq!(quest.title, "Existing");
        assert_eq!(quest.steps[0].id, done);
        assert!(quest.steps[0].done && !quest.steps[1].done);
        assert_eq!(quest.deadline.unwrap().to_string(), "2030-01-03");
        assert_eq!(engine.state.sessions, sessions_before);
        assert_eq!(engine.state.character_xp_milli, xp_before);
        drop(engine);
        let engine = Engine::open(directory.clone()).unwrap();
        assert_eq!(engine.state.quests[0].kind, QuestKind::Project);
        assert_eq!(engine.state.sessions, sessions_before);
        drop(engine);
        std::fs::remove_dir_all(directory).unwrap();
    }
    #[test]
    fn compact_snapshots_and_import_cancellation() {
        let directory = std::env::temp_dir().join(format!("ascend-compact-{}", Id::new_v4()));
        let mut engine = Engine::open(directory.clone()).unwrap();
        let cmd = |v| serde_json::from_value::<Command>(v).unwrap();
        assert!(
            engine
                .run(cmd(json!({"command":"tick"})))
                .unwrap()
                .get("state")
                .is_some()
        );
        let snapshot = engine
            .run(cmd(json!({"command":"tick", "compact":true})))
            .unwrap();
        assert!(snapshot.get("state").is_none());
        assert!(snapshot["timer"]["active"].is_null());
        engine.snapshot_day = engine.clock.today() - chrono::Duration::days(1);
        assert!(
            engine
                .run(cmd(json!({"command":"tick", "compact":true})))
                .unwrap()
                .get("summary")
                .is_some()
        );
        engine.pending = Some((engine.state.clone(), None));
        engine.run(Command::CancelImport).unwrap();
        assert!(engine.pending.is_none());
        assert!(engine.run(Command::ConfirmImport).is_err());
        drop(engine);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn ai_edits_cannot_release_paid_project_or_habit_budgets() {
        let directory = std::env::temp_dir().join(format!("ascend-ai-economics-{}", Id::new_v4()));
        let mut engine = Engine::open(directory.clone()).unwrap();
        let cmd = |value| serde_json::from_value::<Command>(value).unwrap();
        engine
            .run(cmd(
                json!({"command":"create_skill","title":"Study","domain":"Mind",
                "prerequisites":[]}),
            ))
            .unwrap();
        let skill = engine.state.skills[0].id;
        engine
            .run(cmd(
                json!({"command":"create_quest","title":"Paid milestone","outcome":"",
                "skill_id":skill,"kind":"Project","priority":2,"minutes":100,
                "planned_sessions":1,"difficulty":1,"bonus":40,"dependencies":[]}),
            ))
            .unwrap();
        let project = engine.state.quests[0].id;
        engine
            .run(cmd(
                json!({"command":"complete","id":Id::new_v4(),"quest_id":project,
                "seconds":6000,"result":"Paid practice","finish":true}),
            ))
            .unwrap();
        assert_eq!(engine.state.sessions[0].reward_milli, 80_000);
        engine
            .run(cmd(
                json!({"command":"create_quest","title":"Next milestone","outcome":"",
                "skill_id":skill,"kind":"Project","priority":2,"minutes":100,
                "planned_sessions":1,"difficulty":1,"bonus":0,"dependencies":[project]}),
            ))
            .unwrap();
        let child = engine.state.quests[1].id;
        let (scope, revision) = engine.repo.ai_workspace();
        let before = serde_json::to_value(&engine.state).unwrap();
        let plan = json!({"command":"apply_ai_quest_plan","scope":scope,"revision":revision,
            "operation_id":Id::new_v4(),"plan":{"creates":[],"updates":[
                {"id":child,"title":"Changed before failure","bonus_milli":40000},
                {"id":project,"bonus_milli":0}],"deletes":[],"archives":[]}});
        assert!(engine.run(cmd(plan)).is_err());
        assert_eq!(serde_json::to_value(&engine.state).unwrap(), before);
        assert_eq!(engine.repo.ai_workspace(), (scope, revision));

        engine
            .run(cmd(
                json!({"command":"create_quest","title":"Habit","outcome":"",
                "skill_id":skill,"kind":"Habit","priority":2,"minutes":25,
                "planned_sessions":7,"difficulty":1,"bonus":0,"dependencies":[]}),
            ))
            .unwrap();
        let habit = engine.state.quests[2].id;
        engine
            .run(cmd(
                json!({"command":"complete","id":Id::new_v4(),"quest_id":habit,
                "seconds":1500,"result":"Daily action","finish":true}),
            ))
            .unwrap();
        assert_eq!(engine.state.sessions[1].reward_milli, 1000);
        let (scope, revision) = engine.repo.ai_workspace();
        let before = serde_json::to_value(&engine.state).unwrap();
        let plan = json!({"command":"apply_ai_quest_plan","scope":scope,"revision":revision,
            "operation_id":Id::new_v4(),"plan":{"creates":[],"updates":[
                {"id":habit,"kind":"Daily"}],"deletes":[],"archives":[]}});
        assert!(engine.run(cmd(plan)).is_err());
        assert_eq!(serde_json::to_value(&engine.state).unwrap(), before);
        assert_eq!(engine.repo.ai_workspace(), (scope, revision));
        drop(engine);
        std::fs::remove_dir_all(directory).unwrap();
    }
}

#[cfg(test)]
mod strict_tests;
