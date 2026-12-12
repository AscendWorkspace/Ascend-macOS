use crate::*;
use chrono::{DateTime, Datelike, NaiveDate, Utc, Weekday};
use std::collections::{HashMap, HashSet};

#[derive(Debug, thiserror::Error)]
pub enum EngineError {
    #[error("Объект не найден")]
    Missing,
    #[error("{0}")]
    Invalid(String),
    #[error("Сначала выполните зависимости")]
    Locked,
}
type Result<T> = std::result::Result<T, EngineError>;
fn invalid(s: &str) -> EngineError {
    EngineError::Invalid(s.into())
}
fn clean_steps(steps: Vec<QuestStep>) -> Result<Vec<QuestStep>> {
    let mut seen = HashSet::new();
    let mut cleaned = Vec::new();
    for mut step in steps {
        let title = step.title.trim();
        if title.is_empty() {
            continue;
        }
        if title.chars().count() > 120 {
            return Err(invalid("Подпункт слишком длинный"));
        }
        if !seen.insert(step.id) {
            return Err(invalid("Подпункты не должны повторяться"));
        }
        step.title = title.to_string();
        cleaned.push(step);
        if cleaned.len() > 24 {
            return Err(invalid("Не больше 24 подпунктов"));
        }
    }
    Ok(cleaned)
}
fn steps_are_clean(steps: &[QuestStep]) -> bool {
    matches!(clean_steps(steps.to_vec()), Ok(cleaned) if cleaned == steps)
}
fn normalize_quest(q: &mut Quest) -> Result<()> {
    q.title = q.title.trim().to_string();
    q.outcome = q.outcome.trim().to_string();
    q.steps = clean_steps(std::mem::take(&mut q.steps))?;
    if q.dependencies.iter().copied().collect::<HashSet<_>>().len() != q.dependencies.len() {
        return Err(invalid("Зависимости не должны повторяться"));
    }
    if q.title.is_empty() {
        return Err(invalid("Укажите название"));
    }
    if q.kind == QuestKind::Habit {
        if q.planned_sessions > 365 {
            return Err(invalid("Привычка: от 1 до 365 дней или без ограничения"));
        }
    } else if !(1..=10_000).contains(&q.planned_sessions) {
        return Err(invalid("Количество сессий должно быть от 1 до 10000"));
    }
    if q.estimate_minutes == 0
        || q.estimate_minutes > 1440
        || !(0.5..=2.0).contains(&q.difficulty)
        || !(1..=3).contains(&q.priority)
    {
        return Err(invalid("Проверьте время, сложность и приоритет"));
    }
    Ok(())
}

#[derive(Debug, Clone)]
pub struct Completion {
    pub id: Id,
    pub quest_id: Id,
    pub seconds: u32,
    pub result: String,
    pub finish_quest: bool,
    pub day: NaiveDate,
    pub at: DateTime<Utc>,
    pub utc_offset_seconds: i32,
}
impl GameState {
    pub fn create_quest(&mut self, q: Quest) -> Result<()> {
        self.apply_quest_changes(vec![q], vec![], &[])
    }
    pub fn update_quest(&mut self, id: Id, mut next: Quest) -> Result<()> {
        next.id = id;
        self.apply_quest_changes(vec![], vec![(next, None)], &[])
    }
    /// Both the manual editor and the AI plan use this atomic graph mutation.
    /// Validate the final graph so a batch may refer to later creations and
    /// redistribute unpaid bonuses without invalid intermediate states.
    pub fn apply_quest_changes(
        &mut self,
        creates: Vec<Quest>,
        updates: Vec<(Quest, Option<Status>)>,
        removals: &[Id],
    ) -> Result<()> {
        let mut next = self.clone();
        let mut touched: HashSet<_> = removals.iter().copied().collect();
        if touched.len() != removals.len() { return Err(invalid("Повторяющиеся квесты")); }
        let (executed, paid_chain) = if updates.is_empty() {
            (HashSet::new(), HashSet::new())
        } else {
            self.frozen_quest_economics()
        };
        for (mut quest, status) in updates {
            let id = quest.id;
            if !touched.insert(id) { return Err(invalid("Повторяющиеся квесты")); }
            let old = self.quests.iter().find(|q| q.id == id).ok_or(EngineError::Missing)?;
            self.prepare_quest_update(old, &mut quest, &executed, &paid_chain)?;
            if let Some(status) = status {
                next.set_quest_status(id, status)?;
                if quest.deadline == old.deadline {
                    quest.deadline = next.quests.iter().find(|q| q.id == id).unwrap().deadline;
                }
                quest.status = status;
            }
            *next.quests.iter_mut().find(|q| q.id == id).ok_or(EngineError::Missing)? = quest;
        }
        for mut q in creates {
            if !touched.insert(q.id) || next.quests.iter().any(|old| old.id == q.id) {
                return Err(invalid("Квест уже существует"));
            }
            normalize_quest(&mut q)?;
            next.check_quest_skill(&q)?;
            q.habit_duration_limited = q.kind == QuestKind::Habit && q.planned_sessions > 0;
            q.habit_duration_start = if q.habit_duration_limited {
                Some(q.habit_duration_start.unwrap_or_else(|| Self::habit_start(&q)))
            } else { None };
            next.event("quest_created", format!("Создано: {}. Оценка, вес, сложность и бонус зафиксированы.", q.title));
            next.quests.push(q);
        }
        if !removals.is_empty() { next.remove_quests(removals)?; }
        next.validate()?;
        *self = next;
        Ok(())
    }
    fn check_quest_skill(&self, q: &Quest) -> Result<()> {
        if !self.skills.iter().any(|s| s.id == q.skill_id && !s.archived) {
            return Err(invalid("Навык отсутствует или закрыт"));
        }
        Ok(())
    }
    /// Compute the frozen reward identities once for an entire edit batch.
    fn frozen_quest_economics(&self) -> (HashSet<Id>, HashSet<Id>) {
        // Freeze economic identity of executed quests and their ancestors. Text and steps remain editable.
        let mut executed: HashSet<Id> = self.sessions.iter().map(|s| s.quest_id).collect();
        executed.extend(self.active.iter().map(|s| s.quest_id));
        let mut paid_chain: HashSet<Id> = self
            .quests
            .iter()
            .filter(|q| {
                executed.contains(&q.id) && q.kind == QuestKind::Project && q.bonus_milli > 0
            })
            .map(|q| q.id)
            .collect();
        loop {
            let parents: Vec<_> = self
                .quests
                .iter()
                .filter(|q| paid_chain.contains(&q.id))
                .flat_map(|q| q.dependencies.iter().copied())
                .collect();
            let count = paid_chain.len();
            paid_chain.extend(parents);
            if paid_chain.len() == count {
                break;
            }
        }
        (executed, paid_chain)
    }
    fn prepare_quest_update(
        &self,
        old: &Quest,
        next: &mut Quest,
        executed: &HashSet<Id>,
        paid_chain: &HashSet<Id>,
    ) -> Result<()> {
        let id = old.id;
        self.check_quest_skill(old)?;
        self.check_quest_skill(next)?;
        next.status = old.status;
        next.created_at = old.created_at;
        normalize_quest(next)?;
        next.habit_duration_limited = next.kind == QuestKind::Habit && next.planned_sessions > 0;
        next.habit_duration_start = if next.habit_duration_limited {
            if old.habit_duration_limited { Some(Self::habit_limit_start(old)) }
            else { Some(next.habit_duration_start.unwrap_or_else(|| chrono::Local::now().date_naive())) }
        } else { None };
        // An unlimited habit retains its existing mastery goal.
        if next.kind == QuestKind::Habit && old.kind == QuestKind::Habit
            && !old.habit_duration_limited && next.planned_sessions == 0
        {
            next.planned_sessions = old.planned_sessions;
        }
        if next.skill_id != old.skill_id
            && self.sessions.iter().any(|session| session.quest_id == id)
        {
            return Err(invalid(
                "Навык квеста с сохранёнными сессиями менять нельзя",
            ));
        }

        let changes_reward = old.kind != next.kind || old.bonus_milli != next.bonus_milli;
        if (executed.contains(&id) && changes_reward)
            || (paid_chain.contains(&id)
                && (changes_reward || old.dependencies != next.dependencies))
        {
            return Err(invalid(
                "Тип, бонус и зависимости исполненного квеста менять нельзя",
            ));
        }
        Ok(())
    }
    fn project_root_map(&self) -> HashMap<Id, HashSet<Id>> {
        // Propagate project roots once in dependency order. Rewalking every ancestor for every
        // milestone made long project chains grow quartically during save and import validation.
        let nodes = &self.quests;
        let positions: HashMap<_, _> = nodes.iter().enumerate().map(|(i, q)| (q.id, i)).collect();
        let mut pending = vec![0; nodes.len()];
        let mut dependents = vec![Vec::new(); nodes.len()];
        for (index, quest) in nodes.iter().enumerate() {
            for dep in &quest.dependencies {
                if let Some(&parent) = positions.get(dep) {
                    pending[index] += 1;
                    dependents[parent].push(index);
                }
            }
        }
        let mut ready: Vec<_> = pending
            .iter()
            .enumerate()
            .filter_map(|(index, count)| (*count == 0).then_some(index))
            .collect();
        let mut roots = vec![HashSet::new(); nodes.len()];
        let mut result = HashMap::new();
        while let Some(index) = ready.pop() {
            if roots[index].is_empty() && nodes[index].kind == QuestKind::Project {
                roots[index].insert(nodes[index].id);
            }
            let current = std::mem::take(&mut roots[index]);
            for &child in &dependents[index] {
                roots[child].extend(current.iter().copied());
                pending[child] -= 1;
                if pending[child] == 0 {
                    ready.push(child);
                }
            }
            result.insert(nodes[index].id, current);
        }
        result
    }
    pub fn complete(&mut self, c: Completion) -> Result<u64> {
        if self.sessions.iter().any(|s| s.id == c.id) {
            return Ok(0);
        }
        if c.seconds == 0
            || c.seconds > 86400
            || c.result.trim().is_empty()
            || !(-86399..=86399).contains(&c.utc_offset_seconds)
        {
            return Err(invalid(
                "Подтвердите результат и время (от 1 секунды до 24 часов)",
            ));
        }
        let strict = self.active.as_ref().is_some_and(|a| a.strict);
        if self.settings.strict_mode {
            let confirmed = self.active.as_ref().is_some_and(|active| {
                active.strict
                    && active.id == c.id
                    && active.quest_id == c.quest_id
                    && c.seconds <= active.elapsed_seconds
            });
            if !confirmed {
                return Err(invalid(
                    "В строгом режиме время засчитывается только запущенной сессией",
                ));
            }
        }
        if let Some(active) = self.active.as_ref().filter(|a| a.strict)
            && (active.id != c.id
                || active.quest_id != c.quest_id
                || c.seconds > active.elapsed_seconds)
        {
            return Err(invalid(
                "В строгой сессии можно сохранить только подтверждённое таймером время",
            ));
        }
        let q = self
            .quests
            .iter()
            .find(|q| q.id == c.quest_id)
            .ok_or(EngineError::Missing)?
            .clone();
        if q.status == Status::Paused {
            return Err(invalid("Сначала возобновите квест"));
        }
        if matches!(q.status, Status::Cancelled | Status::Missed)
            || q.status == Status::Completed
            || (self.habit_ended_on(&q, c.day) && !self.active.as_ref().is_some_and(|a| a.id == c.id && a.quest_id == q.id))
        {
            return Err(invalid("Квест уже закрыт"));
        }
        if !self.quest_unlocked_on(&q, c.day)
            && !self.active.as_ref().is_some_and(|a| a.id == c.id && a.quest_id == q.id)
        {
            return Err(EngineError::Locked);
        }
        if q.kind == QuestKind::Habit
            && self
                .sessions
                .iter()
                .any(|s| s.quest_id == q.id && s.day == c.day)
        {
            return Err(invalid("Эта привычка уже отмечена сегодня"));
        }
        if q.kind == QuestKind::Habit && !c.finish_quest {
            return Err(invalid(
                "Привычка отмечается после выполнения. Для частичной практики используйте обычную задачу",
            ));
        }
        if c.finish_quest && q.kind != QuestKind::Habit {
            let already = self
                .sessions
                .iter()
                .filter(|session| session.quest_id == q.id)
                .count();
            if already + 1 < q.planned_sessions as usize {
                return Err(invalid(
                    "Квест закрывается после всех запланированных сессий",
                ));
            }
        }
        // One shared daily pool, including habits, so switching skills does not reset R.
        let prior: u32 = self
            .sessions
            .iter()
            .filter(|s| s.day == c.day)
            .map(|s| s.credited_seconds)
            .fold(0_u32, u32::saturating_add);
        let mut award = xp::practice(c.seconds, q.estimate_minutes, q.difficulty, prior);
        if q.kind == QuestKind::Habit {
            let used: u64 = self
                .sessions
                .iter()
                .filter(|s| {
                    s.day == c.day
                        && self
                            .quests
                            .iter()
                            .any(|q| q.id == s.quest_id && q.kind == QuestKind::Habit)
                })
                .map(|s| s.reward_milli)
                .sum();
            // The habit base reward uses the same difficulty multiplier as practice.
            let reward = (1000.0 * q.difficulty.clamp(0.5, 2.0)).round() as u64;
            award.milli = reward.min(4000_u64.saturating_sub(used));
            award.explanation = format!(
                "Поддерживающее действие: {:.1} XP. Общий предел всех привычек — 4 XP/день, одна отметка привычки в день.",
                award.milli as f64 / 1000.0
            );
        }
        if c.finish_quest && q.kind == QuestKind::Project && q.bonus_milli > 0 {
            let earlier: u64 = self
                .sessions
                .iter()
                .filter(|session| session.quest_id == q.id)
                .map(|session| session.reward_milli)
                .sum();
            let practice = earlier.saturating_add(award.milli);
            let bonus = q.bonus_milli.min(practice);
            award.milli = award.milli.saturating_add(bonus);
            award.explanation.push_str(&format!(
                " + {:.2} XP: бонус этапа, не выше XP практики по этому этапу.",
                bonus as f64 / 1000.0
            ));
        }
        // All validation precedes mutations. Repository commits this complete state atomically.
        let skill_xp = self
            .skills
            .iter()
            .find(|s| s.id == q.skill_id)
            .ok_or(EngineError::Missing)?
            .xp_milli
            .checked_add(award.milli)
            .ok_or_else(|| invalid("Переполнение XP"))?;
        let character_xp = self
            .character_xp_milli
            .checked_add(award.milli)
            .ok_or_else(|| invalid("Переполнение XP"))?;
        self.character_xp_milli = character_xp;
        self.skills
            .iter_mut()
            .find(|s| s.id == q.skill_id)
            .ok_or(EngineError::Missing)?
            .xp_milli = skill_xp;
        if c.finish_quest {
            if q.kind != QuestKind::Habit {
                let quest = self.quests.iter_mut().find(|v| v.id == q.id).unwrap();
                quest.status = Status::Completed;
                for step in &mut quest.steps {
                    step.done = true;
                }
            }
            if let Some(plan) = self.plans.iter_mut().find(|p| p.day == c.day) {
                for item in &mut plan.items {
                    if item.quest_id == q.id {
                        item.completed = true;
                    }
                }
            }
        }
        self.sessions.push(Session {
            id: c.id,
            quest_id: q.id,
            skill_id: q.skill_id,
            day: c.day,
            completed_at: c.at,
            utc_offset_seconds: c.utc_offset_seconds,
            seconds: c.seconds,
            credited_seconds: award.credited_seconds,
            estimate_minutes: q.estimate_minutes,
            difficulty: q.difficulty,
            reward_milli: award.milli,
            explanation: award.explanation.clone(),
            result: c.result,
            completed_quest: c.finish_quest,
            strict,
        });
        if self.active.as_ref().is_some_and(|a| a.id == c.id) {
            self.active = None;
        }
        self.event(
            "session_completed",
            format!(
                "{}: +{:.2} XP. {}",
                q.title,
                award.milli as f64 / 1000.0,
                award.explanation
            ),
        );
        Ok(award.milli)
    }
    pub fn commit_plan(&mut self, day: NaiveDate, ids: &[Id]) -> Result<()> {
        if ids.len() > 3 || ids.is_empty() {
            return Err(invalid("Выберите от одного до трёх обязательств"));
        }
        if self.plans.iter().any(|p| p.day == day) {
            return Err(invalid(
                "План уже принят. Используйте перенос с объяснением",
            ));
        }
        let mut seen = HashSet::new();
        let mut items = vec![];
        for id in ids {
            if !seen.insert(id) {
                return Err(invalid("Обязательства не должны повторяться"));
            }
            let q = self
                .quests
                .iter()
                .find(|q| q.id == *id)
                .ok_or(EngineError::Missing)?;
            if !self.quest_unlocked_on(q, day)
                || self.habit_ended_on(q, day)
                || matches!(
                    q.status,
                    Status::Completed | Status::Cancelled | Status::Missed | Status::Paused
                )
                || self
                    .sessions
                    .iter()
                    .any(|s| s.quest_id == *id && s.day == day)
            {
                return Err(invalid("План принимается до начала выполнения"));
            }
            items.push(PlanItem {
                quest_id: *id,
                weight: f64::from(q.priority),
                estimate_minutes: q.estimate_minutes,
                completed: false,
                excused: false,
            });
        }
        self.plans.push(DailyPlan {
            day,
            created_at: Utc::now(),
            items,
            rest: false,
            reason: String::new(),
        });
        self.event(
            "plan_committed",
            format!("{day}: принято {} обязательств", ids.len()),
        );
        Ok(())
    }
    pub fn excuse(&mut self, day: NaiveDate, quest_id: Option<Id>, reason: String) -> Result<()> {
        if reason.trim().is_empty() {
            return Err(invalid("Укажите причину изменения плана"));
        }
        if let Some(p) = self.plans.iter_mut().find(|p| p.day == day) {
            for i in &mut p.items {
                if !i.completed && (quest_id.is_none() || quest_id == Some(i.quest_id)) {
                    i.excused = true;
                }
            }
            if quest_id.is_none() {
                p.rest = true;
            }
            p.reason = reason.clone();
        } else if quest_id.is_none() {
            self.plans.push(DailyPlan {
                day,
                created_at: Utc::now(),
                items: vec![],
                rest: true,
                reason: reason.clone(),
            });
        } else {
            return Err(EngineError::Missing);
        }
        self.event("plan_changed", format!("{day}: {reason}"));
        Ok(())
    }
    pub fn set_quest_status(&mut self, id: Id, status: Status) -> Result<()> {
        if matches!(status, Status::Completed | Status::Active) {
            return Err(invalid("Завершите занятие с подтверждением результата"));
        }
        if self
            .active
            .as_ref()
            .is_some_and(|session| session.quest_id == id)
        {
            return Err(invalid("Сначала завершите активную сессию"));
        }
        if self.quests.iter().any(|q| q.id == id && self.skills.iter().any(|s| s.id == q.skill_id && s.archived)) {
            return Err(invalid("Навык закрыт"));
        }
        {
            let quest = self
                .quests
                .iter_mut()
                .find(|quest| quest.id == id)
                .ok_or(EngineError::Missing)?;
            if quest.status == Status::Completed {
                return Err(invalid("Квест уже завершён"));
            }
            // Returning a missed quest to the plan drops the expired date, or the next day would miss it again.
            if quest.status == Status::Missed && status != Status::Missed {
                quest.deadline = None;
            }
            quest.status = status;
        }
        self.event("quest_status", format!("{id}: {}", status.label()));
        Ok(())
    }
    pub fn verify_mastery(&mut self, id: Id, evidence: String) -> Result<()> {
        if evidence.trim().chars().count() < 8 {
            return Err(invalid(
                "Опишите проверенный результат подробнее (от 8 символов)",
            ));
        }
        let skill = self
            .skills
            .iter()
            .find(|s| s.id == id)
            .ok_or(EngineError::Missing)?;
        if !self.skill_unlocked(skill) {
            return Err(EngineError::Locked);
        }
        if !self.skill_quests_completed(id) {
            return Err(invalid("Сначала выполните все квесты этого навыка"));
        }
        let open = self
            .quests
            .iter()
            .filter(|quest| {
                quest.skill_id == id && !matches!(quest.status, Status::Cancelled | Status::Missed)
            })
            .count();
        // One confirmation opens a questless skill. Further confirmations stop at the finished quests.
        let cap = open.max(1);
        if self
            .skills
            .iter()
            .find(|s| s.id == id)
            .is_some_and(|skill| skill.mastery as usize >= cap)
        {
            return Err(invalid(
                "Все выполненные квесты этого навыка уже подтверждены",
            ));
        }
        let s = self.skills.iter_mut().find(|s| s.id == id).unwrap();
        if s.evidence.contains(&evidence) {
            return Err(invalid("Этот результат уже подтверждён"));
        }
        s.mastery = s
            .mastery
            .checked_add(1)
            .ok_or_else(|| invalid("Достигнут предел мастерства"))?;
        s.evidence.push(evidence.clone());
        let title = s.title.clone();
        self.event("mastery_verified", format!("{title}: {evidence}"));
        Ok(())
    }
    /// Keep closed records for quests with history (same policy as AI deletion).
    pub fn protected_quest_ids(&self) -> HashSet<Id> {
        self.sessions.iter().map(|s| s.quest_id)
            .chain(self.plans.iter().flat_map(|p| p.items.iter().map(|i| i.quest_id)))
            .chain(self.quests.iter().filter(|q| q.steps.iter().any(|s| s.done)).map(|q| q.id))
            .collect()
    }
    /// A quest without recorded work or plan references can be physically removed.
    pub fn remove_quests(&mut self, ids: &[Id]) -> Result<()> {
        let selected: HashSet<_> = ids.iter().copied().collect();
        if selected.is_empty() || selected.len() != ids.len()
            || selected.iter().any(|id| !self.quests.iter().any(|q| q.id == *id))
        {
            return Err(EngineError::Missing);
        }
        if self.active.as_ref().is_some_and(|a| selected.contains(&a.quest_id)) {
            return Err(invalid("Сначала завершите активную сессию"));
        }
        let protected = self.protected_quest_ids();
        let mut events = Vec::new();
        self.quests.retain_mut(|q| {
            if !selected.contains(&q.id) { return true; }
            if protected.contains(&q.id) {
                if !matches!(q.status, Status::Completed | Status::Cancelled | Status::Missed) {
                    q.status = Status::Cancelled;
                }
                events.push(("quest_archived", format!("Quest retained for history: {}", q.title)));
                true
            } else {
                events.push(("quest_deleted", format!("Quest deleted: {}", q.title)));
                false
            }
        });
        for quest in &mut self.quests {
            quest.dependencies.retain(|id| !selected.contains(id));
        }
        for (kind, title) in events { self.event(kind, title); }
        Ok(())
    }
    /// Keep the skill and its records when deletion would discard progress or
    /// invalidate historical references. Archived skills cannot accept new work.
    pub fn remove_skill(&mut self, id: Id) -> Result<()> {
        let skill = self.skills.iter().find(|s| s.id == id && !s.archived)
            .ok_or(EngineError::Missing)?;
        let title = skill.title.clone();
        let quests: HashSet<_> = self.quests.iter().filter(|q| q.skill_id == id)
            .map(|q| q.id).collect();
        if self.active.as_ref().is_some_and(|a| quests.contains(&a.quest_id)) {
            return Err(invalid("Сначала завершите активную сессию"));
        }
        let keep = skill.mastery > 0 || skill.xp_milli > 0 || !skill.evidence.is_empty()
            || self.sessions.iter().any(|s| s.skill_id == id)
            || self.targets.iter().any(|t| t.skill_id == id)
            || self.plans.iter().any(|p| p.items.iter().any(|i| quests.contains(&i.quest_id)))
            || self.quests.iter().any(|q| (quests.contains(&q.id) &&
                (q.status == Status::Completed || q.steps.iter().any(|s| s.done))) ||
                (!quests.contains(&q.id) && q.dependencies.iter().any(|d| quests.contains(d))))
            || self.skills.iter().any(|s| s.prerequisites.contains(&id));
        if keep {
            self.skills.iter_mut().find(|s| s.id == id).unwrap().archived = true;
            for q in self.quests.iter_mut().filter(|q| q.skill_id == id) {
                if !matches!(q.status, Status::Completed | Status::Cancelled | Status::Missed) {
                    q.status = Status::Cancelled;
                }
            }
            self.event("skill_archived", format!("Навык закрыт: {title}"));
        } else {
            self.quests.retain(|q| q.skill_id != id);
            self.skills.retain(|s| s.id != id);
            self.event("skill_deleted", format!("Навык удалён: {title}"));
        }
        Ok(())
    }
    pub fn set_target(&mut self, target: WeeklyTarget, today: NaiveDate) -> Result<()> {
        if target.week < GameState::week(today) {
            return Err(invalid("Цели прошлых недель зафиксированы"));
        }
        if target.week.weekday() != Weekday::Mon {
            return Err(invalid("Недельная цель должна начинаться в понедельник"));
        }
        if !target.target.is_finite()
            || target.target <= 0.0
            || !target.weight.is_finite()
            || !(0.0..=10.0).contains(&target.weight)
            || target.weight == 0.0
            || !self.skills.iter().any(|s| s.id == target.skill_id && !s.archived)
        {
            return Err(invalid(
                "Цель должна быть положительной, а вес — больше 0 и не больше 10",
            ));
        }
        // An accepted weekly target is immutable; a new plan starts next Monday.
        if self
            .targets
            .iter()
            .any(|t| t.week == target.week && t.skill_id == target.skill_id)
        {
            return Err(invalid(
                "Цель этого навыка уже принята на неделю. Изменения — со следующей недели",
            ));
        }
        self.event(
            "target_set",
            format!(
                "Неделя {}: {} {} для {}",
                target.week,
                target.target,
                target.unit,
                self.skill_name(target.skill_id)
            ),
        );
        self.targets.push(target);
        Ok(())
    }
    pub fn update_skill(
        &mut self,
        id: Id,
        title: String,
        domain: Domain,
        prerequisites: Vec<Id>,
        focus_rules: FocusRules,
    ) -> Result<()> {
        let title = title.trim().to_string();
        if title.is_empty()
            || prerequisites.contains(&id)
            || prerequisites
                .iter()
                .any(|parent| !self.skills.iter().any(|skill| skill.id == *parent))
        {
            return Err(invalid("Проверьте название и зависимости навыка"));
        }
        let focus_rules = focus_rules
            .normalized()
            .map_err(|_| invalid("Проверьте список приложений и сайтов"))?;
        let index = self
            .skills
            .iter()
            .position(|skill| skill.id == id)
            .ok_or(EngineError::Missing)?;
        if self.skills[index].archived { return Err(invalid("Навык закрыт")); }
        let previous = self.skills[index].clone();
        self.skills[index].title = title;
        self.skills[index].domain = domain;
        self.skills[index].prerequisites = prerequisites;
        self.skills[index].focus_rules = focus_rules;
        if let Err(error) = self.validate() {
            self.skills[index] = previous;
            return Err(error);
        }
        Ok(())
    }
    pub fn update_journal(&mut self, id: Id, text: String) -> Result<()> {
        if text.trim().is_empty() {
            return Err(invalid("Введите запись"));
        }
        let entry = self
            .journal
            .iter_mut()
            .find(|entry| entry.id == id)
            .ok_or(EngineError::Missing)?;
        entry.text = text.trim().into();
        Ok(())
    }
    pub fn remove_journal(&mut self, id: Id) -> Result<()> {
        let index = self
            .journal
            .iter()
            .position(|entry| entry.id == id)
            .ok_or(EngineError::Missing)?;
        self.journal.remove(index);
        Ok(())
    }
    pub fn validate(&self) -> Result<()> {
        if self.habit_history.as_ref().is_some_and(|history| !history.valid()) {
            return Err(invalid("Некорректная история ежедневных квестов"));
        }
        if self.schema_version != 1 {
            return Err(invalid("Неподдерживаемая версия данных"));
        }
        if self
            .settings
            .avatar
            .as_ref()
            .is_some_and(|image| image.len() > 1_048_576)
        {
            return Err(invalid("Изображение профиля слишком большое"));
        }
        fn unique(ids: impl Iterator<Item = Id>) -> bool {
            let mut s = HashSet::new();
            ids.into_iter().all(|id| s.insert(id))
        }
        let skills: HashMap<_, _> = self.skills.iter().map(|s| (s.id, s.domain)).collect();
        let quests: HashMap<_, _> = self.quests.iter().map(|q| (q.id, q.skill_id)).collect();
        let archived: HashSet<_> = self.skills.iter().filter(|s| s.archived).map(|s| s.id).collect();
        if self.quests.iter().any(|q| archived.contains(&q.skill_id) && !matches!(q.status, Status::Completed | Status::Cancelled | Status::Missed)) {
            return Err(invalid("Закрытый навык содержит активный квест"));
        }
        if skills.len() != self.skills.len()
            || quests.len() != self.quests.len()
            || !unique(self.sessions.iter().map(|s| s.id))
            || !unique(self.targets.iter().map(|s| s.id))
            || !unique(self.events.iter().map(|s| s.id))
            || !unique(self.journal.iter().map(|s| s.id))
        {
            return Err(invalid("Повторяющиеся идентификаторы"));
        }
        if self.skills.iter().any(|skill| {
            let rules = &skill.focus_rules;
            normalize_focus_lists(&rules.apps, &rules.sites)
                .ok()
                .is_none_or(|(apps, sites)| apps != rules.apps || sites != rules.sites)
        }) {
            return Err(invalid("Проверьте список приложений и сайтов"));
        }
        if self
            .skills
            .iter()
            .any(|s| s.prerequisites.iter().any(|i| !skills.contains_key(i)))
            || self.quests.iter().any(|q| {
                !skills.contains_key(&q.skill_id)
                    || q.dependencies.iter().any(|i| !quests.contains_key(i))
                    || q.estimate_minutes == 0
                    || q.estimate_minutes > 1440
                    || (if q.kind == QuestKind::Habit { q.planned_sessions > 365 } else { !(1..=10_000).contains(&q.planned_sessions) })
                    || !q.difficulty.is_finite()
                    || !(0.5..=2.0).contains(&q.difficulty)
                    || !(1..=3).contains(&q.priority)
                    || q.bonus_milli > 40000
                    || (q.kind != QuestKind::Project && q.bonus_milli != 0)
                    || (q.kind != QuestKind::Habit
                        && skills.get(&q.skill_id) == Some(&Domain::Recovery))
                    || !steps_are_clean(&q.steps)
            })
        {
            return Err(invalid("Нарушены ссылки или правила квестов"));
        }
        fn acyclic<'a>(nodes: impl Iterator<Item = (Id, &'a [Id])>) -> bool {
            // Kahn's algorithm uses bounded heap storage instead of one call frame per dependency.
            let nodes: Vec<_> = nodes.collect();
            let positions: std::collections::HashMap<_, _> = nodes
                .iter()
                .enumerate()
                .map(|(index, (id, _))| (*id, index))
                .collect();
            let mut pending = vec![0; nodes.len()];
            let mut dependents = vec![Vec::new(); nodes.len()];
            for (index, (_, deps)) in nodes.iter().enumerate() {
                for dep in *deps {
                    if let Some(&parent) = positions.get(dep) {
                        pending[index] += 1;
                        dependents[parent].push(index);
                    }
                }
            }
            let mut ready: Vec<_> = pending
                .iter()
                .enumerate()
                .filter_map(|(index, count)| (*count == 0).then_some(index))
                .collect();
            let mut visited = 0;
            while let Some(index) = ready.pop() {
                visited += 1;
                for &child in &dependents[index] {
                    pending[child] -= 1;
                    if pending[child] == 0 {
                        ready.push(child);
                    }
                }
            }
            visited == nodes.len()
        }
        if !acyclic(
            self.skills
                .iter()
                .map(|s| (s.id, s.prerequisites.as_slice())),
        ) || !acyclic(
            self.quests
                .iter()
                .map(|q| (q.id, q.dependencies.as_slice())),
        ) {
            return Err(invalid("Обнаружен цикл зависимостей"));
        }
        let mut budgets = HashMap::new();
        let project_roots = if self.quests.iter().any(|q| q.bonus_milli > 0) {
            self.project_root_map()
        } else {
            HashMap::new()
        };
        for q in self.quests.iter().filter(|q| q.bonus_milli > 0) {
            let roots = &project_roots[&q.id];
            if roots.len() != 1 {
                return Err(invalid("Некорректная цепочка бонусов проекта"));
            }
            let total = budgets
                .entry(*roots.iter().next().unwrap())
                .or_insert(0_u64);
            *total = total
                .checked_add(q.bonus_milli)
                .ok_or_else(|| invalid("Переполнение бонуса"))?;
            if *total > 40000 {
                return Err(invalid("Бюджет бонусов проекта превышен"));
            }
        }
        if self.sessions.iter().any(|s| {
            !skills.contains_key(&s.skill_id)
                || s.seconds == 0
                || s.seconds > 86400
                || s.credited_seconds > s.seconds
                || s.estimate_minutes == 0
                || s.estimate_minutes > 1440
                || s.credited_seconds > s.estimate_minutes.saturating_mul(75)
                || !s.difficulty.is_finite()
                || !(0.5..=2.0).contains(&s.difficulty)
                || !(-86399..=86399).contains(&s.utc_offset_seconds)
                || quests.get(&s.quest_id) != Some(&s.skill_id)
                || s.result.trim().is_empty()
        }) {
            return Err(invalid("Некорректный журнал сессий"));
        }
        let mut skill_totals = HashMap::<Id, u64>::new();
        let total = self.sessions.iter().try_fold(0_u64, |total, session| {
            let subtotal = skill_totals.entry(session.skill_id).or_default();
            *subtotal = subtotal.checked_add(session.reward_milli)?;
            total.checked_add(session.reward_milli)
        });
        if total != Some(self.character_xp_milli)
            || self
                .skills
                .iter()
                .any(|skill| skill_totals.get(&skill.id).copied().unwrap_or(0) != skill.xp_milli)
        {
            return Err(invalid("XP не соответствует журналу"));
        }
        let mut days = HashSet::new();
        if self.plans.iter().any(|p| {
            !days.insert(p.day)
                || p.items.len() > 3
                || !unique(p.items.iter().map(|i| i.quest_id))
                || p.items.iter().any(|i| {
                    !quests.contains_key(&i.quest_id) || !i.weight.is_finite() || i.weight <= 0.0
                })
        }) {
            return Err(invalid("Некорректный план"));
        }
        let mut targets = HashSet::new();
        if self.targets.iter().any(|t| {
            !skills.contains_key(&t.skill_id)
                || !t.target.is_finite()
                || t.target <= 0.0
                || !t.weight.is_finite()
                || t.weight <= 0.0
                || !targets.insert((t.week, t.skill_id))
                || t.week.weekday() != Weekday::Mon
        }) {
            return Err(invalid("Некорректные недельные цели"));
        }
        if self.checkins.iter().any(|c| {
            c.energy > 100 || c.fatigue > 100 || c.focus > 100 || c.available_minutes > 1440
        }) || self.active.as_ref().is_some_and(|a| {
            !quests.contains_key(&a.quest_id)
                || a.elapsed_seconds > 86400
                || self.sessions.iter().any(|session| session.id == a.id)
        }) {
            return Err(invalid("Некорректное состояние таймера или самочувствия"));
        }
        Ok(())
    }
}

#[cfg(test)]
mod project_index_tests {
    use super::*;

    fn node(skill_id: Id, kind: QuestKind, dependencies: Vec<Id>) -> Quest {
        Quest {
            id: Id::new_v4(),
            title: "Milestone".into(),
            outcome: String::new(),
            skill_id,
            kind,
            priority: 1,
            estimate_minutes: 25,
            planned_sessions: 1,
            habit_duration_limited: false,
            habit_duration_start: None,
            difficulty: 1.0,
            bonus_milli: 0,
            deadline: None,
            dependencies,
            steps: vec![],
            status: Status::Planned,
            created_at: Utc::now(),
        }
    }
    fn original_roots(state: &GameState, quest: &Quest) -> HashSet<Id> {
        let ancestors = |quest: &Quest| {
            let mut todo = quest.dependencies.clone();
            let mut seen = HashSet::new();
            while let Some(id) = todo.pop() {
                if seen.insert(id)
                    && let Some(parent) = state.quests.iter().find(|q| q.id == id)
                {
                    todo.extend(&parent.dependencies);
                }
            }
            seen
        };
        let all = ancestors(quest);
        let mut roots: HashSet<_> = state
            .quests
            .iter()
            .filter(|q| q.kind == QuestKind::Project && all.contains(&q.id))
            .filter(|q| {
                !ancestors(q).iter().any(|id| {
                    state
                        .quests
                        .iter()
                        .any(|p| p.id == *id && p.kind == QuestKind::Project)
                })
            })
            .map(|q| q.id)
            .collect();
        if roots.is_empty() {
            roots.insert(quest.id);
        }
        roots
    }
    #[test]
    fn indexed_project_roots_match_branching_and_intermediate_tasks() {
        for seed in 0..30_u64 {
            let mut state = GameState::default();
            let skill = state.add_skill("Projects".into(), Domain::Mind, vec![]);
            let mut random = seed + 1;
            for index in 0..30 {
                let mut dependencies = Vec::new();
                for previous in &state.quests {
                    random = random.wrapping_mul(6364136223846793005).wrapping_add(1);
                    if random % 11 == 0 {
                        dependencies.push(previous.id);
                    }
                }
                let kind = if index % 3 == 0 {
                    QuestKind::Daily
                } else {
                    QuestKind::Project
                };
                state.quests.push(node(skill, kind, dependencies));
            }
            let indexed = state.project_root_map();
            for quest in state.quests.iter().filter(|q| q.kind == QuestKind::Project) {
                assert_eq!(indexed[&quest.id], original_roots(&state, quest));
            }
            // Source order is not dependency order in imported JSON.
            state.quests.reverse();
            assert_eq!(state.project_root_map(), indexed);
        }
    }
    #[test]
    fn long_project_chain_validates_its_shared_bonus_without_rewalking_ancestors() {
        let mut state = GameState::default();
        let skill = state.add_skill("Projects".into(), Domain::Mind, vec![]);
        for _ in 0..2000 {
            let dependencies = state.quests.last().map(|q| vec![q.id]).unwrap_or_default();
            let mut quest = node(skill, QuestKind::Project, dependencies);
            quest.bonus_milli = 20;
            state.quests.push(quest);
        }
        state.validate().unwrap();
        state.quests.last_mut().unwrap().bonus_milli = 21;
        assert!(state.validate().is_err());
    }
    #[test]
    fn moving_a_project_recalculates_the_whole_descendant_budget_atomically() {
        let mut state = GameState::default();
        let skill = state.add_skill("Projects".into(), Domain::Mind, vec![]);
        let mut left = node(skill, QuestKind::Project, vec![]);
        left.bonus_milli = 20_000;
        let mut child = node(skill, QuestKind::Project, vec![left.id]);
        child.bonus_milli = 20_000;
        let mut right = node(skill, QuestKind::Project, vec![]);
        right.bonus_milli = 30_000;
        state.quests = vec![left.clone(), child.clone(), right.clone()];
        state.validate().unwrap();
        let mut moved = left.clone();
        moved.dependencies = vec![right.id];
        assert!(state.update_quest(left.id, moved).is_err());
        assert!(state.quests[0].dependencies.is_empty());
        let mut moved = child.clone();
        moved.dependencies = vec![right.id];
        assert!(state.update_quest(child.id, moved.clone()).is_err());
        assert_eq!(state.quests[1].dependencies, vec![left.id]);
        moved.bonus_milli = 10_000;
        state.update_quest(child.id, moved).unwrap();
        assert_eq!(state.quests[1].dependencies, vec![right.id]);
        state.validate().unwrap();
    }
}
