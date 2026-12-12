//! Calendar-day commitments are independent of a quest's current configuration.
use crate::{GameState, Id, Quest, QuestKind, Status};
use chrono::{Duration, NaiveDate};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HabitPeriod {
    pub quest_id: Id,
    pub start: NaiveDate,
    /// Inclusive; None means indefinitely.
    pub end: Option<NaiveDate>,
    pub priority: u8,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HabitCompletion {
    pub quest_id: Id,
    pub day: NaiveDate,
    pub priority: u8,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct HabitHistory {
    pub periods: Vec<HabitPeriod>,
    pub completions: Vec<HabitCompletion>,
}

fn schedule(q: &Quest) -> Option<(u8, Option<NaiveDate>)> {
    if q.kind != QuestKind::Habit || !matches!(q.status, Status::Planned | Status::Active) {
        return None;
    }
    let limit = (q.habit_duration_limited && q.planned_sessions > 0)
        .then(|| GameState::habit_limit_start(q).checked_add_signed(Duration::days(i64::from(q.planned_sessions) - 1)).unwrap_or(NaiveDate::MAX));
    let end = match (q.deadline, limit) {
        (Some(a), Some(b)) => Some(a.min(b)),
        (a, b) => a.or(b),
    };
    Some((q.priority, end))
}

impl HabitPeriod {
    pub fn contains(&self, day: NaiveDate) -> bool {
        self.start <= day && self.end.is_none_or(|end| day <= end)
    }
}

impl HabitHistory {
    /// Older profiles only know the current schedule and actual completions.
    /// Do not invent paused/closed intervals that were never recorded.
    pub fn from_legacy(state: &GameState) -> Self {
        let mut history = Self::default();
        for q in &state.quests {
            if let Some((priority, end)) = schedule(q) {
                let start = GameState::habit_start(q);
                if end.is_none_or(|end| end >= start) {
                    history.periods.push(HabitPeriod { quest_id: q.id, start, end, priority });
                }
            }
        }
        history.record_completions(state, &HashSet::new());
        history
    }

    fn record_completions(&mut self, state: &GameState, previous_sessions: &HashSet<Id>) {
        let habits: HashMap<_, _> = state.quests.iter().filter(|q| q.kind == QuestKind::Habit)
            .map(|q| (q.id, q.priority)).collect();
        let mut by_quest: HashMap<Id, Vec<&HabitPeriod>> = HashMap::new();
        for period in &self.periods {
            by_quest.entry(period.quest_id).or_default().push(period);
        }
        let mut seen: HashSet<_> = self.completions.iter().map(|c| (c.quest_id, c.day)).collect();
        for s in &state.sessions {
            if !s.completed_quest || previous_sessions.contains(&s.id) { continue; }
            let Some(&fallback) = habits.get(&s.quest_id) else { continue; };
            if seen.insert((s.quest_id, s.day)) {
                let priority = by_quest.get(&s.quest_id).and_then(|periods| periods.iter().find(|p| p.contains(s.day)))
                    .map_or(fallback, |p| p.priority);
                self.completions.push(HabitCompletion { quest_id: s.quest_id, day: s.day, priority });
            }
        }
    }

    /// Called at the transactional boundary, including AI edits and skill deletion.
    /// Existing obligations for today stay fixed; new/resumed quests may start today.
    /// Edits to existing obligations take effect tomorrow.
    pub fn reconcile(previous: &GameState, next: &mut GameState, today: NaiveDate) {
        let mut history = previous.habit_history.clone().unwrap_or_else(|| Self::from_legacy(previous));
        let old: HashMap<_, _> = previous.quests.iter().filter_map(|q| schedule(q).map(|s| (q.id, s))).collect();
        let new: HashMap<_, _> = next.quests.iter().filter_map(|q| schedule(q).map(|s| (q.id, s))).collect();
        let changed: std::collections::BTreeSet<_> = old.keys().chain(new.keys()).copied().filter(|id| old.get(id) != new.get(id)).collect();
        for id in changed {
            let due_today = history.periods.iter().any(|p| p.quest_id == id && p.contains(today));
            // A second edit on the same day replaces the pending future configuration.
            history.periods.retain(|p| p.quest_id != id || p.start <= today);
            for p in history.periods.iter_mut().filter(|p| p.quest_id == id && p.end.is_none_or(|end| end > today)) {
                p.end = Some(today);
            }
            if let Some(&(priority, end)) = new.get(&id) {
                let start = if due_today { today.succ_opt() } else { Some(today) };
                if let Some(start) = start.filter(|start| end.is_none_or(|end| end >= *start)) {
                    history.periods.push(HabitPeriod { quest_id: id, start, end, priority });
                }
            }
        }
        let previous_sessions = previous.sessions.iter().map(|s| s.id).collect();
        history.record_completions(next, &previous_sessions);
        next.habit_history = Some(history);
    }

    pub fn valid(&self) -> bool {
        let mut ranges = self.periods.iter().collect::<Vec<_>>();
        ranges.sort_unstable_by_key(|p| (p.quest_id, p.start));
        let mut seen = HashSet::new();
        ranges.iter().all(|p| (1..=3).contains(&p.priority) && p.end.is_none_or(|end| end >= p.start))
            && ranges.windows(2).all(|w| w[0].quest_id != w[1].quest_id || w[0].end.is_some_and(|end| end < w[1].start))
            && self.completions.iter().all(|c| (1..=3).contains(&c.priority) && seen.insert((c.quest_id, c.day)))
    }
}
