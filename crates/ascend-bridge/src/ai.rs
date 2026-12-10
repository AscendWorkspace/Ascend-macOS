use super::{invalid, *};
use serde::Serialize;

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct AIPlanCreate {
    #[serde(rename = "ref")]
    reference: String,
    title: String,
    outcome: String,
    skill_id: Id,
    minutes: u32,
    planned_sessions: u32,
    priority: u8,
    difficulty: f64,
    steps: Vec<String>,
    dependencies: Vec<String>,
    kind: Option<QuestKind>,
    deadline: Option<NaiveDate>,
    bonus_milli: Option<u64>,
    completed_step_indices: Option<Vec<usize>>,
}
// A separate sparse local wire form for outline creation. The normal plan
// stays strict. Defaults are applied in Rust before validation and hashing.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AIPlanOutlineCreate {
    #[serde(rename = "ref")]
    reference: String,
    title: String,
    skill_id: Id,
    dependencies: Vec<String>,
    #[serde(default = "outline_minutes")]
    minutes: u32,
    #[serde(default = "outline_sessions")]
    planned_sessions: u32,
    #[serde(default = "outline_priority")]
    priority: u8,
    #[serde(default = "outline_difficulty")]
    difficulty: f64,
    #[serde(default = "outline_kind")]
    kind: QuestKind,
    deadline: Option<NaiveDate>,
    bonus_milli: Option<u64>,
}
fn outline_minutes() -> u32 {
    30
}
fn outline_sessions() -> u32 {
    1
}
fn outline_priority() -> u8 {
    2
}
fn outline_difficulty() -> f64 {
    1.0
}
fn outline_kind() -> QuestKind {
    QuestKind::Project
}
impl From<AIPlanOutlineCreate> for AIPlanCreate {
    fn from(q: AIPlanOutlineCreate) -> Self {
        Self {
            reference: q.reference,
            title: q.title,
            outcome: String::new(),
            skill_id: q.skill_id,
            minutes: q.minutes,
            planned_sessions: q.planned_sessions,
            priority: q.priority,
            difficulty: q.difficulty,
            steps: Vec::new(),
            dependencies: q.dependencies,
            kind: Some(q.kind),
            deadline: q.deadline,
            bonus_milli: q.bonus_milli,
            completed_step_indices: None,
        }
    }
}
#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct AIPlanEdit {
    id: Id,
    title: Option<String>,
    outcome: Option<String>,
    minutes: Option<u32>,
    planned_sessions: Option<u32>,
    priority: Option<u8>,
    difficulty: Option<f64>,
    steps: Option<Vec<String>>,
    dependencies: Option<Vec<String>>,
    kind: Option<QuestKind>,
    deadline: Option<String>,
    skill_id: Option<Id>,
    bonus_milli: Option<u64>,
    status: Option<Status>,
    completed_step_indices: Option<Vec<usize>>,
}
// Executed only by the explicit confirmation action. Repository::apply commits
// the final validated graph once, never a sequence of partially applied edits.
#[derive(Deserialize, Serialize)]
#[serde(try_from = "AiPlanWire")]
pub(crate) struct AiPlan {
    creates: Vec<AIPlanCreate>,
    updates: Vec<AIPlanEdit>,
    deletes: Vec<Id>,
    archives: Vec<Id>,
    #[serde(skip_serializing_if = "Option::is_none")]
    delete_all: Option<BulkDeletion>,
}
#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct BulkDeletion {
    deleted: usize,
    retained: usize,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AiPlanWire {
    creates: Vec<AIPlanCreate>,
    #[serde(default)]
    outline_creates: Vec<AIPlanOutlineCreate>,
    updates: Vec<AIPlanEdit>,
    deletes: Vec<Id>,
    archives: Vec<Id>,
    #[serde(default)]
    delete_all: Option<BulkDeletion>,
}
impl TryFrom<AiPlanWire> for AiPlan {
    type Error = &'static str;
    fn try_from(wire: AiPlanWire) -> std::result::Result<Self, Self::Error> {
        if !wire.creates.is_empty() && !wire.outline_creates.is_empty() {
            return Err("Cannot combine detailed and outline creations");
        }
        if wire.delete_all.is_some()
            && (!wire.creates.is_empty()
                || !wire.outline_creates.is_empty()
                || !wire.updates.is_empty()
                || !wire.deletes.is_empty()
                || !wire.archives.is_empty())
        {
            return Err("Bulk deletion must be a standalone operation");
        }
        let creates = if wire.outline_creates.is_empty() {
            wire.creates
        } else {
            wire.outline_creates.into_iter().map(Into::into).collect()
        };
        Ok(Self {
            creates,
            updates: wire.updates,
            deletes: wire.deletes,
            archives: wire.archives,
            delete_all: wire.delete_all,
        })
    }
}
impl AiPlan {
    // A standalone operation bound to the workspace revision and confirmed counts.
    // No model-generated IDs, per-quest lookup, or graph contraction is necessary.
    fn apply_bulk_deletion(
        s: &mut GameState,
        expected: BulkDeletion,
    ) -> std::result::Result<Value, EngineError> {
        use std::collections::HashSet;
        if s.active.is_some() {
            return Err(invalid("Stop the active session before changing its quest"));
        }
        let protected: HashSet<_> = s
            .sessions
            .iter()
            .map(|session| session.quest_id)
            .chain(
                s.plans
                    .iter()
                    .flat_map(|plan| plan.items.iter().map(|item| item.quest_id)),
            )
            .chain(
                s.quests
                    .iter()
                    .filter(|quest| quest.steps.iter().any(|step| step.done))
                    .map(|quest| quest.id),
            )
            .collect();
        let retained = s
            .quests
            .iter()
            .filter(|q| protected.contains(&q.id))
            .count();
        let deleted = s.quests.len() - retained;
        if s.quests.is_empty() || deleted != expected.deleted || retained != expected.retained {
            return Err(invalid("Quest history changed; request a new plan"));
        }
        let mut events = Vec::with_capacity(s.quests.len());
        s.quests.retain_mut(|q| {
            if protected.contains(&q.id) {
                if !matches!(
                    q.status,
                    Status::Completed | Status::Cancelled | Status::Missed
                ) {
                    q.status = Status::Cancelled;
                }
                q.dependencies.clear();
                events.push((
                    "quest_archived",
                    format!("Quest retained for history: {}", q.title),
                ));
                true
            } else {
                events.push(("quest_deleted", format!("Quest deleted: {}", q.title)));
                false
            }
        });
        s.validate()?;
        for (kind, message) in events {
            s.event(kind, message);
        }
        Ok(json!({"created":0,"updated":0,"deleted":deleted,"retained":retained,"quest_ids":[]}))
    }

    pub(crate) fn apply(self, s: &mut GameState) -> std::result::Result<Value, EngineError> {
        let Self {
            creates,
            updates,
            deletes,
            archives,
            delete_all,
        } = self;
        if let Some(expected) = delete_all {
            return Self::apply_bulk_deletion(s, expected);
        }
        let counts = (creates.len(), updates.len(), deletes.len(), archives.len());
        use std::collections::{HashMap, HashSet};
        if !(1..=500).contains(&(creates.len() + updates.len() + deletes.len() + archives.len())) {
            return Err(invalid("Quest plan must contain 1–500 operations"));
        }
        let mut touched = HashSet::new();
        for id in updates
            .iter()
            .map(|q| q.id)
            .chain(deletes.iter().copied())
            .chain(archives.iter().copied())
        {
            if !touched.insert(id) || !s.quests.iter().any(|q| q.id == id) {
                return Err(invalid(&format!("Unknown or duplicate quest ID: {id}")));
            }
            if s.active.as_ref().is_some_and(|a| a.quest_id == id) {
                return Err(invalid("Stop the active session before changing its quest"));
            }
        }
        let protected: HashSet<_> = s
            .sessions
            .iter()
            .map(|session| session.quest_id)
            .chain(
                s.plans
                    .iter()
                    .flat_map(|plan| plan.items.iter().map(|item| item.quest_id)),
            )
            .chain(
                s.quests
                    .iter()
                    .filter(|quest| quest.steps.iter().any(|step| step.done))
                    .map(|quest| quest.id),
            )
            .collect();
        if deletes.iter().any(|id| protected.contains(id))
            || archives.iter().any(|id| !protected.contains(id))
        {
            return Err(invalid("Quest history changed; request a new plan"));
        }
        let removed: HashSet<_> = deletes.iter().chain(archives.iter()).copied().collect();
        let archive_set: HashSet<_> = archives.iter().copied().collect();
        let mut refs: HashMap<String, Id> = s
            .quests
            .iter()
            .filter(|q| !removed.contains(&q.id))
            .map(|q| (q.id.to_string(), q.id))
            .collect();
        for q in &creates {
            let valid = q.reference.strip_prefix("new:").is_some_and(|alias| {
                (1..=76).contains(&alias.len())
                    && alias.as_bytes()[0].is_ascii_alphanumeric()
                    && alias
                        .bytes()
                        .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
            });
            if !valid || refs.contains_key(&q.reference) {
                return Err(invalid(&format!(
                    "Invalid or duplicate temporary reference: {}",
                    q.reference
                )));
            }
            refs.insert(q.reference.clone(), Id::new_v4());
        }
        let resolve = |deps: Vec<String>| -> std::result::Result<Vec<Id>, EngineError> {
            if deps.len() > 500 {
                return Err(invalid("Too many quest prerequisites"));
            }
            let mut seen = HashSet::new();
            deps.into_iter()
                .map(|dep| {
                    let id = refs.get(&dep).copied().ok_or_else(|| {
                        invalid(&format!("Unknown or removed prerequisite: {dep}"))
                    })?;
                    if !seen.insert(id) {
                        return Err(invalid("Duplicate quest prerequisite"));
                    }
                    Ok(id)
                })
                .collect()
        };
        fn steps(
            titles: Vec<String>,
            previous: &[QuestStep],
            explicit_completion: bool,
        ) -> std::result::Result<Vec<QuestStep>, EngineError> {
            if titles.len() > 24 {
                return Err(invalid("At most 24 quest steps"));
            }
            let mut used = HashSet::new();
            let steps = titles
                .into_iter()
                .map(|title| {
                    if title.trim().is_empty() || title.chars().count() > 120 {
                        return Err(invalid("Invalid quest step"));
                    }
                    let title = title.trim().to_string();
                    // Preserve completed steps when their titles are unchanged.
                    if let Some(old) = previous
                        .iter()
                        .filter(|step| step.title.trim() == title && !used.contains(&step.id))
                        .max_by_key(|step| step.done)
                    {
                        used.insert(old.id);
                        return Ok(old.clone());
                    }
                    Ok(QuestStep {
                        id: Id::new_v4(),
                        title,
                        done: false,
                    })
                })
                .collect::<std::result::Result<Vec<_>, _>>()?;
            if !explicit_completion
                && previous
                    .iter()
                    .any(|step| step.done && !used.contains(&step.id))
            {
                return Err(invalid("Keep completed quest steps when editing the plan"));
            }
            Ok(steps)
        }
        fn set_completed_steps(
            steps: &mut [QuestStep],
            indices: Vec<usize>,
        ) -> std::result::Result<(), EngineError> {
            let mut selected = HashSet::new();
            if indices
                .into_iter()
                .any(|i| i >= steps.len() || !selected.insert(i))
            {
                return Err(invalid("Invalid completed step indices"));
            }
            for (i, step) in steps.iter_mut().enumerate() {
                step.done = selected.contains(&i);
            }
            Ok(())
        }
        fn check(q: &Quest) -> std::result::Result<(), EngineError> {
            if !(1..=1440).contains(&q.estimate_minutes)
                || !(1..=3).contains(&q.priority)
                || !(0.5..=2.0).contains(&q.difficulty)
                || !(1..=10000).contains(&q.planned_sessions)
                || (q.kind == QuestKind::Habit && !(7..=365).contains(&q.planned_sessions))
            {
                return Err(invalid(&format!("Invalid quest fields: {}", q.title)));
            }
            Ok(())
        }
        let session_quests: HashSet<_> =
            s.sessions.iter().map(|session| session.quest_id).collect();
        // Partial projects may still change kind through the AI editor. Once a
        // milestone has paid its bonus, its chain must retain that allocation.
        let finished_quests: HashSet<_> = s
            .sessions
            .iter()
            .filter(|session| session.completed_quest)
            .map(|session| session.quest_id)
            .collect();
        let quests_by_id: HashMap<_, _> = s.quests.iter().map(|quest| (quest.id, quest)).collect();
        let mut todo: Vec<_> = s
            .quests
            .iter()
            .filter(|quest| {
                quest.kind == QuestKind::Project
                    && quest.bonus_milli > 0
                    && finished_quests.contains(&quest.id)
            })
            .map(|quest| quest.id)
            .collect();
        let mut paid_chain = HashSet::new();
        while let Some(id) = todo.pop() {
            if paid_chain.insert(id)
                && let Some(quest) = quests_by_id.get(&id)
            {
                todo.extend(quest.dependencies.iter().copied());
            }
        }
        for edit in updates {
            if let Some(status) = edit.status {
                s.set_quest_status(edit.id, status)?;
            }
            let q = s
                .quests
                .iter_mut()
                .find(|q| q.id == edit.id)
                .ok_or(EngineError::Missing)?;
            if edit.title.is_none()
                && edit.outcome.is_none()
                && edit.minutes.is_none()
                && edit.planned_sessions.is_none()
                && edit.priority.is_none()
                && edit.difficulty.is_none()
                && edit.steps.is_none()
                && edit.dependencies.is_none()
                && edit.kind.is_none()
                && edit.deadline.is_none()
                && edit.skill_id.is_none()
                && edit.bonus_milli.is_none()
                && edit.status.is_none()
                && edit.completed_step_indices.is_none()
            {
                return Err(invalid("Empty quest edit"));
            }
            let dependencies = edit.dependencies.map(resolve).transpose()?;
            let kind = edit.kind.unwrap_or(q.kind);
            let bonus = edit.bonus_milli.unwrap_or(q.bonus_milli);
            if (session_quests.contains(&q.id) && q.kind == QuestKind::Habit && kind != q.kind)
                || (paid_chain.contains(&q.id)
                    && (kind != q.kind
                        || bonus != q.bonus_milli
                        || dependencies
                            .as_ref()
                            .is_some_and(|deps| deps != &q.dependencies)))
            {
                return Err(invalid(
                    "Keep the kind, bonus and dependencies of awarded quests",
                ));
            }
            if let Some(x) = edit.title {
                q.title = title(x)?;
            }
            if let Some(x) = edit.outcome {
                q.outcome = outcome(x)?;
            }
            if let Some(x) = edit.minutes {
                q.estimate_minutes = x;
            }
            if let Some(x) = edit.planned_sessions {
                q.planned_sessions = x;
            }
            if let Some(x) = edit.priority {
                q.priority = x;
            }
            if let Some(x) = edit.difficulty {
                q.difficulty = x;
            }
            if let Some(x) = edit.steps {
                q.steps = steps(x, &q.steps, edit.completed_step_indices.is_some())?;
            }
            if let Some(indices) = edit.completed_step_indices {
                set_completed_steps(&mut q.steps, indices)?;
            }
            if let Some(skill_id) = edit.skill_id {
                if skill_id != q.skill_id && session_quests.contains(&q.id) {
                    return Err(invalid(
                        "Cannot move a quest with recorded sessions to another skill",
                    ));
                }
                q.skill_id = skill_id;
            }
            if let Some(dependencies) = dependencies {
                q.dependencies = dependencies;
            }
            if let Some(kind) = edit.kind {
                q.kind = kind;
            }
            if let Some(bonus) = edit.bonus_milli {
                q.bonus_milli = bonus;
            }
            if let Some(deadline) = edit.deadline {
                q.deadline = if deadline.is_empty() {
                    None
                } else {
                    let date = NaiveDate::parse_from_str(&deadline, "%Y-%m-%d")
                        .map_err(|_| invalid("Invalid quest deadline"))?;
                    if date.format("%Y-%m-%d").to_string() != deadline {
                        return Err(invalid("Invalid quest deadline"));
                    }
                    Some(date)
                };
            }
            check(q)?;
        }
        let mut events = Vec::new();
        for q in &mut s.quests {
            if removed.contains(&q.id) {
                if archive_set.contains(&q.id) {
                    if !matches!(
                        q.status,
                        Status::Completed | Status::Cancelled | Status::Missed
                    ) {
                        q.status = Status::Cancelled;
                    }
                    q.dependencies.clear();
                    events.push((
                        "quest_archived",
                        format!("Quest retained for history: {}", q.title),
                    ));
                } else {
                    events.push(("quest_deleted", format!("Quest deleted: {}", q.title)));
                }
            } else if q.dependencies.iter().any(|id| removed.contains(id)) {
                return Err(invalid(&format!(
                    "Update dependencies of remaining quest: {}",
                    q.title
                )));
            }
        }
        s.quests
            .retain(|q| !removed.contains(&q.id) || archive_set.contains(&q.id));
        let mut created_ids = Vec::new();
        for draft in creates {
            let mut q = Quest {
                id: refs[&draft.reference],
                title: title(draft.title)?,
                outcome: outcome(draft.outcome)?,
                skill_id: draft.skill_id,
                kind: draft.kind.unwrap_or(QuestKind::Daily),
                priority: draft.priority,
                estimate_minutes: draft.minutes,
                planned_sessions: draft.planned_sessions,
                difficulty: draft.difficulty,
                bonus_milli: draft.bonus_milli.unwrap_or(0),
                deadline: draft.deadline,
                dependencies: resolve(draft.dependencies)?,
                steps: steps(draft.steps, &[], false)?,
                status: Status::Planned,
                created_at: Utc::now(),
            };
            if let Some(indices) = draft.completed_step_indices {
                set_completed_steps(&mut q.steps, indices)?;
            }
            check(&q)?;
            created_ids.push(json!({"ref":draft.reference,"id":q.id}));
            events.push(("quest_created", format!("Quest created: {}", q.title)));
            s.quests.push(q);
        }
        // Validates skill membership, cycles, project budgets, historical references and XP.
        s.validate()?;
        for (kind, message) in events {
            s.event(kind, message);
        }
        Ok(
            json!({"created":counts.0,"updated":counts.1,"deleted":counts.2,"retained":counts.3,"quest_ids":created_ids}),
        )
    }
}

fn title(value: String) -> std::result::Result<String, EngineError> {
    if value.trim().is_empty() || value.chars().count() > 200 {
        return Err(invalid("Invalid quest title"));
    }
    Ok(value.trim().to_owned())
}

fn outcome(value: String) -> std::result::Result<String, EngineError> {
    if value.chars().count() > 2000 {
        return Err(invalid("Invalid quest outcome"));
    }
    Ok(value.trim().to_owned())
}

#[cfg(test)]
mod outline_tests {
    use super::*;

    #[test]
    fn bulk_delete_all_preserves_history_and_has_no_plan_limit() {
        let mut state = GameState::default();
        let skill = state.add_skill("SQL".into(), Domain::Mind, vec![]);
        for index in 0..650 {
            let dependencies = state.quests.last().map(|q| vec![q.id]).unwrap_or_default();
            state.quests.push(Quest {
                id: Id::new_v4(),
                title: format!("Quest {index}"),
                outcome: String::new(),
                skill_id: skill,
                kind: QuestKind::Daily,
                priority: 2,
                estimate_minutes: 30,
                planned_sessions: 1,
                difficulty: 1.0,
                bonus_milli: 0,
                deadline: None,
                dependencies,
                steps: if index == 1 {
                    vec![QuestStep {
                        id: Id::new_v4(),
                        title: "Done".into(),
                        done: true,
                    }]
                } else {
                    vec![]
                },
                status: Status::Planned,
                created_at: Utc::now(),
            });
        }
        let kept = state.quests[1].id;
        let wire = json!({"creates":[],"updates":[],"deletes":[],"archives":[],"delete_all":{"deleted":649,"retained":1}});
        let mut mixed = wire.clone();
        mixed["deletes"] = json!([kept]);
        assert!(serde_json::from_value::<AiPlan>(mixed).is_err());
        let mut stale = wire.clone();
        stale["delete_all"]["deleted"] = json!(648);
        assert!(
            serde_json::from_value::<AiPlan>(stale)
                .unwrap()
                .apply(&mut state)
                .is_err()
        );
        assert_eq!(state.quests.len(), 650);
        let receipt = serde_json::from_value::<AiPlan>(wire)
            .unwrap()
            .apply(&mut state)
            .unwrap();
        assert_eq!(receipt["deleted"], json!(649));
        assert_eq!(receipt["retained"], json!(1));
        assert_eq!(state.quests.len(), 1);
        assert_eq!(state.quests[0].id, kept);
        assert_eq!(state.quests[0].status, Status::Cancelled);
        assert!(state.quests[0].steps[0].done && state.quests[0].dependencies.is_empty());
        assert_eq!(state.skills.len(), 1);
    }

    #[test]
    fn outline_defaults_normalize_to_the_detailed_transaction() {
        let skill = Id::new_v4();
        let compact = json!({"creates": [], "outline_creates": [
            {"ref":"new:1", "title":"First", "skill_id":skill,"dependencies":[]},
            {"ref":"new:2", "title":"Second", "skill_id":skill,"dependencies":["new:1"],"minutes":60,"planned_sessions":3,"kind":"Daily"}
        ], "updates":[],"deletes":[],"archives":[]});
        let plan: AiPlan = serde_json::from_value(compact.clone()).unwrap();
        assert_eq!(plan.creates[0].minutes, 30);
        assert_eq!(plan.creates[0].planned_sessions, 1);
        assert_eq!(plan.creates[0].priority, 2);
        assert_eq!(plan.creates[0].difficulty, 1.0);
        assert_eq!(plan.creates[0].kind, Some(QuestKind::Project));
        assert!(plan.creates[0].outcome.is_empty() && plan.creates[0].steps.is_empty());
        assert_eq!(plan.creates[1].minutes, 60);
        assert_eq!(plan.creates[1].planned_sessions, 3);
        assert_eq!(plan.creates[1].kind, Some(QuestKind::Daily));
        let canonical = serde_json::to_value(&plan).unwrap();
        assert!(canonical.get("outline_creates").is_none());
        let expanded: AiPlan = serde_json::from_value(canonical.clone()).unwrap();
        assert_eq!(serde_json::to_value(expanded).unwrap(), canonical);
        let mut mixed = compact.clone();
        mixed["creates"] = canonical["creates"].clone();
        assert!(serde_json::from_value::<AiPlan>(mixed).is_err());
        let mut malformed = compact;
        malformed["outline_creates"][0]["steps"] = json!([]);
        assert!(serde_json::from_value::<AiPlan>(malformed).is_err());
    }
}
