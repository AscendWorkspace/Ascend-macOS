use crate::*;
use chrono::{Duration, NaiveDate};
use std::collections::{BTreeMap, HashMap};
#[derive(Debug, Clone, Default)]
pub struct Discipline {
    pub score: Option<f64>,
    pub preliminary: bool,
}
/// Reuses journal indexes when calculating a chart with many historical dates.
pub struct Calculator {
    periods: Vec<crate::habit_history::HabitPeriod>,
    // day -> (completed weight, completed weight outside a scheduled period)
    completions: BTreeMap<NaiveDate, (u64, u64)>,
}
impl Calculator {
    pub fn new(state: &GameState) -> Self {
        let history = state.habit_history.clone().unwrap_or_else(|| crate::habit_history::HabitHistory::from_legacy(state));
        let mut by_quest: HashMap<Id, Vec<_>> = HashMap::new();
        for period in &history.periods {
            by_quest.entry(period.quest_id).or_default().push(period);
        }
        let mut completions: BTreeMap<NaiveDate, (u64, u64)> = BTreeMap::new();
        for c in &history.completions {
            let scheduled = by_quest.get(&c.quest_id).and_then(|periods| periods.iter().find(|p| p.contains(c.day)));
            let weight = u64::from(scheduled.map_or(c.priority, |p| p.priority));
            let entry = completions.entry(c.day).or_default();
            entry.0 += weight;
            if scheduled.is_none() { entry.1 += weight; }
        }
        Self {
            periods: history.periods,
            completions,
        }
    }
    pub fn calculate(&self, today: NaiveDate) -> Discipline {
        let start = today.checked_sub_signed(Duration::days(27)).unwrap_or(NaiveDate::MIN);
        // Every day commitments use the same priority weight as plan items.
        // Ordinary daily plans cannot add to the score.
        let mut expected = 0_u64;
        let mut completed = 0_u64;
        let mut observed = [false; 28];
        for period in &self.periods {
            let from = period.start.max(start);
            let to = period.end.unwrap_or(today).min(today);
            if from > to { continue; }
            expected += u64::from(period.priority) * ((to - from).num_days() as u64 + 1);
            observed[(from - start).num_days() as usize..=(to - start).num_days() as usize].fill(true);
        }
        for (day, (done, outside)) in self.completions.range(start..=today) {
            completed += done;
            expected += outside;
            observed[(*day - start).num_days() as usize] = true;
        }
        let observed_days = observed.iter().filter(|day| **day).count();
        let score = (expected > 0).then(|| 100.0 * completed as f64 / expected as f64);
        Discipline {
            score,
            preliminary: observed_days < 7,
        }
    }
}

pub fn calculate(state: &GameState, today: NaiveDate) -> Discipline {
    Calculator::new(state).calculate(today)
}
