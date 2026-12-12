use crate::*;
use chrono::{Duration, NaiveDate, Utc};

fn day() -> NaiveDate {
    NaiveDate::from_ymd_opt(2026, 11, 15).unwrap()
}
fn setup() -> GameState {
    let mut state = GameState::default();
    state.starter_skills();
    state
}
fn quest(state: &GameState, kind: QuestKind) -> Quest {
    Quest {
        id: Id::new_v4(),
        title: "Тестовая практика".into(),
        outcome: "Решена задача, тесты проходят".into(),
        skill_id: state.skills[0].id,
        kind,
        priority: 3,
        estimate_minutes: 25,
        planned_sessions: if kind == QuestKind::Habit { 0 } else { 1 },
        habit_duration_limited: false,
        habit_duration_start: None,
        difficulty: 1.0,
        bonus_milli: 0,
        deadline: None,
        dependencies: vec![],
        steps: vec![],
        status: Status::Planned,
        created_at: Utc::now(),
    }
}
fn completion(quest_id: Id) -> Completion {
    Completion {
        id: Id::new_v4(),
        quest_id,
        seconds: 1500,
        result: "Реализация проверена тестами".into(),
        finish_quest: true,
        day: day(),
        at: Utc::now(),
        utc_offset_seconds: 10800,
    }
}
fn near(actual: f64, expected: f64) {
    assert!(
        (actual - expected).abs() < 1e-8,
        "{actual} is not {expected}"
    );
}
fn skill(state: &GameState, domain: Domain) -> Id {
    state
        .skills
        .iter()
        .find(|skill| skill.domain == domain)
        .unwrap()
        .id
}
fn index(value: f64) -> f64 {
    100.0 * (1.0 - (-value / 1200.0).exp())
}
fn attribute(state: &GameState, name: &str) -> Option<f64> {
    character::attributes(state, day())
        .into_iter()
        .find(|(label, _)| *label == name)
        .map(|(_, value)| value)
}

#[test]
fn xp_tiers_difficulty_and_credit_cap_meet_at_exact_boundaries() {
    assert_eq!(xp::practice(1500, 25, 0.5, 0).milli, 5_000);
    assert_eq!(xp::practice(1500, 25, 2.0, 0).milli, 20_000);
    assert_eq!(xp::practice(1500, 25, f64::NAN, 0).milli, 10_000);
    assert_eq!(xp::practice(1, 25, 1.0, 0).milli, 7);

    let full = xp::practice(10_800, 144, 1.0, 0);
    assert_eq!(full.credited_seconds, 10_800);
    assert_eq!(full.milli, 72_000);
    assert_eq!(xp::practice(1, 1440, 1.0, 10_800).milli, 3);

    assert_eq!(xp::practice(18_000, 240, 1.0, 0).milli, 96_000);
    assert_eq!(xp::practice(1, 1440, 1.0, 18_000).milli, 2);
    // 800s at full rate and 1,200s at half rate.
    assert_eq!(xp::practice(2_000, 40, 1.0, 10_000).milli, 9_333);

    let capped = xp::practice(1_501, 20, 1.0, 0);
    assert_eq!(capped.credited_seconds, 1_500);
    assert_eq!(capped.milli, 10_000);
    let day_long = xp::practice(86_400, 1440, 1.0, 0);
    assert_eq!(day_long.credited_seconds, 86_400);
    assert_eq!(day_long.milli, 210_000);

    let whole = xp::practice(10_801, 200, 1.0, 0).milli;
    let head = xp::practice(10_799, 200, 1.0, 0).milli;
    let tail = xp::practice(2, 200, 1.0, 10_799).milli;
    assert_eq!(whole, head + tail);
}

#[test]
fn a_quest_can_be_created_without_an_outcome() {
    let mut state = setup();
    let mut task = quest(&state, QuestKind::Daily);
    task.outcome = "   ".into();
    state.create_quest(task.clone()).unwrap();
    assert_eq!(
        state
            .quests
            .iter()
            .find(|item| item.id == task.id)
            .unwrap()
            .outcome,
        ""
    );
    task.id = Id::new_v4();
    task.title = "  ".into();
    task.outcome = "Готовый результат".into();
    assert!(state.create_quest(task).is_err());
}

#[test]
fn completing_a_quest_checks_off_its_steps() {
    let mut state = setup();
    let mut task = quest(&state, QuestKind::Daily);
    task.planned_sessions = 2;
    task.steps = vec![
        QuestStep {
            id: Id::new_v4(),
            title: "Открытый шаг".into(),
            done: false,
        },
        QuestStep {
            id: Id::new_v4(),
            title: "Уже готовый шаг".into(),
            done: true,
        },
    ];
    let id = task.id;
    state.create_quest(task).unwrap();
    let mut partial = completion(id);
    partial.finish_quest = false;
    state.complete(partial).unwrap();
    assert!(state.quests[0].steps.iter().any(|step| !step.done));
    state.complete(completion(id)).unwrap();
    assert_eq!(state.quests[0].status, Status::Completed);
    assert!(state.quests[0].steps.iter().all(|step| step.done));
}

#[test]
fn editing_a_quest_keeps_saved_progress_and_steps_can_change() {
    let mut state = setup();
    let mut task = quest(&state, QuestKind::Daily);
    let id = task.id;
    let skill = task.skill_id;
    let created = task.created_at;
    let step = Id::new_v4();
    task.steps = vec![QuestStep {
        id: step,
        title: "  Черновик  ".into(),
        done: false,
    }];
    state.create_quest(task).unwrap();
    assert_eq!(state.quests[0].steps[0].title, "Черновик");
    state.complete(completion(id)).unwrap();
    let xp = state.character_xp_milli;
    let reward = state.sessions[0].reward_milli;
    let kept = Id::new_v4();
    let mut edited = state.quests[0].clone();
    edited.title = "  Новое название  ".into();
    edited.outcome = "   ".into();
    edited.steps = vec![
        QuestStep {
            id: step,
            title: "Первый".into(),
            done: true,
        },
        QuestStep {
            id: kept,
            title: "  Второй  ".into(),
            done: false,
        },
        QuestStep {
            id: Id::new_v4(),
            title: "   ".into(),
            done: false,
        },
    ];
    state.update_quest(id, edited).unwrap();
    let saved = state.quests.iter().find(|quest| quest.id == id).unwrap();
    assert_eq!(saved.title, "Новое название");
    assert_eq!(saved.outcome, "");
    assert_eq!(saved.status, Status::Completed);
    assert_eq!(saved.created_at, created);
    assert_eq!(saved.skill_id, skill);
    assert_eq!(saved.steps.len(), 2);
    assert!(saved.steps[0].done);
    assert_eq!(saved.steps[1].title, "Второй");
    assert_eq!(state.character_xp_milli, xp);
    assert_eq!(state.sessions[0].reward_milli, reward);
    assert_eq!(state.sessions[0].skill_id, skill);

    let mut removed = state
        .quests
        .iter()
        .find(|quest| quest.id == id)
        .unwrap()
        .clone();
    removed.steps.retain(|item| item.id == kept);
    state.update_quest(id, removed).unwrap();
    assert_eq!(
        state
            .quests
            .iter()
            .find(|quest| quest.id == id)
            .unwrap()
            .steps
            .len(),
        1
    );

    let mut blank = state
        .quests
        .iter()
        .find(|quest| quest.id == id)
        .unwrap()
        .clone();
    blank.title = "  ".into();
    assert!(state.update_quest(id, blank).is_err());
    assert_eq!(
        state
            .quests
            .iter()
            .find(|quest| quest.id == id)
            .unwrap()
            .title,
        "Новое название"
    );

    let mut moved = state
        .quests
        .iter()
        .find(|quest| quest.id == id)
        .unwrap()
        .clone();
    moved.skill_id = state.skills[1].id;
    assert!(state.update_quest(id, moved).is_err());
    assert_eq!(
        state
            .quests
            .iter()
            .find(|quest| quest.id == id)
            .unwrap()
            .skill_id,
        skill
    );

    let mut other = quest(&state, QuestKind::Daily);
    let other_id = other.id;
    other.dependencies = vec![id];
    state.create_quest(other).unwrap();
    let mut cycle = state
        .quests
        .iter()
        .find(|quest| quest.id == id)
        .unwrap()
        .clone();
    cycle.dependencies = vec![other_id];
    assert!(state.update_quest(id, cycle).is_err());
    assert!(
        state
            .quests
            .iter()
            .find(|quest| quest.id == id)
            .unwrap()
            .dependencies
            .is_empty()
    );
    assert_eq!(state.character_xp_milli, xp);
}

#[test]
fn habit_rewards_scale_with_difficulty_and_their_time_still_spends_the_shared_day() {
    let mut state = setup();
    for (count, expected) in [(0, 0), (1, 1), (6, 6), (7, 7), (365, 365)] {
        let mut habit = quest(&state, QuestKind::Habit);
        habit.planned_sessions = count;
        let id = habit.id;
        state.create_quest(habit).unwrap();
        assert_eq!(
            state
                .quests
                .iter()
                .find(|quest| quest.id == id)
                .unwrap()
                .planned_sessions,
            expected
        );
    }
    let before = state.quests.len();
    let mut too_long = quest(&state, QuestKind::Habit);
    too_long.planned_sessions = 366;
    assert!(state.create_quest(too_long).is_err());
    for count in [0, 10_001] {
        let mut task = quest(&state, QuestKind::Daily);
        task.planned_sessions = count;
        assert!(state.create_quest(task).is_err());
    }
    assert_eq!(state.quests.len(), before);

    let recovery = skill(&state, Domain::Recovery);
    for kind in [QuestKind::Daily, QuestKind::Project] {
        let mut blocked = quest(&state, kind);
        blocked.skill_id = recovery;
        assert!(state.create_quest(blocked).is_err());
    }
    let mut allowed = quest(&state, QuestKind::Habit);
    allowed.skill_id = recovery;
    allowed.difficulty = 2.0;
    let recovery_habit = allowed.id;
    state.create_quest(allowed).unwrap();
    assert_eq!(state.complete(completion(recovery_habit)).unwrap(), 2_000);

    let mut filler = quest(&state, QuestKind::Daily);
    filler.estimate_minutes = 240;
    let filler_id = filler.id;
    state.create_quest(filler).unwrap();
    let mut long = completion(filler_id);
    long.seconds = 18_000;
    long.finish_quest = false;
    long.day += Duration::days(1);
    assert_eq!(state.complete(long).unwrap(), 96_000);
    let mut after_pool = quest(&state, QuestKind::Habit);
    after_pool.difficulty = 2.0;
    let after_id = after_pool.id;
    state.create_quest(after_pool).unwrap();
    let mut marked = completion(after_id);
    marked.day += Duration::days(1);
    assert_eq!(state.complete(marked).unwrap(), 2_000);

    let mut same_day = completion(after_id);
    same_day.day += Duration::days(1);
    let sessions = state.sessions.len();
    assert!(state.complete(same_day).is_err());
    assert_eq!(state.sessions.len(), sessions);
    let mut partial = completion(after_id);
    partial.day += Duration::days(2);
    partial.finish_quest = false;
    assert!(state.complete(partial).is_err());
}

#[test]
fn a_zero_xp_habit_still_counts_and_spends_credited_time() {
    let mut state = setup();
    let mut habits = Vec::new();
    for index in 0..5 {
        let mut habit = quest(&state, QuestKind::Habit);
        habit.title = format!("Привычка {index}");
        if index == 4 {
            habit.estimate_minutes = 180;
        }
        habits.push(habit.id);
        state.create_quest(habit).unwrap();
    }
    for id in &habits[..4] {
        assert_eq!(state.complete(completion(*id)).unwrap(), 1_000);
    }
    let mut fifth = completion(habits[4]);
    fifth.seconds = 10_800;
    assert_eq!(state.complete(fifth).unwrap(), 0);
    assert_eq!(state.habit_days(habits[4]), 1);
    assert!(state.sessions[4].completed_quest);
    assert_eq!(state.sessions[4].credited_seconds, 10_800);

    let mut task = quest(&state, QuestKind::Daily);
    task.skill_id = skill(&state, Domain::Body);
    let task_id = task.id;
    state.create_quest(task).unwrap();
    let reward = state.complete(completion(task_id)).unwrap();
    assert_eq!(reward, 4_500);
    assert_eq!(state.character_xp_milli, 8_500);
    state.validate().unwrap();
}

#[test]
fn habit_duration_is_calendar_days_and_legacy_habits_keep_repeating() {
    let mut state = setup();
    let mut legacy = quest(&state, QuestKind::Habit);
    legacy.planned_sessions = 7;
    legacy.created_at = day().and_hms_opt(12, 0, 0).unwrap().and_local_timezone(chrono::Local).single().unwrap().with_timezone(&Utc);
    let legacy_id = legacy.id;
    state.quests.push(legacy);
    let mut old = completion(legacy_id);
    old.day += Duration::days(30);
    state.complete(old).unwrap();
    assert!(!GameState::habit_ended(&state.quests[0], day() + Duration::days(31)));

    let mut limited = quest(&state, QuestKind::Habit);
    limited.planned_sessions = 2;
    limited.created_at = state.quests[0].created_at;
    let id = limited.id;
    state.create_quest(limited).unwrap();
    assert!(!GameState::habit_ended(&state.quests[1], day()));
    state.complete(completion(id)).unwrap();
    let tomorrow = day() + Duration::days(1);
    assert_eq!(state.quest_status_on(&state.quests[1], tomorrow), Status::Planned);
    let after = tomorrow + Duration::days(1);
    assert_eq!(state.quest_status_on(&state.quests[1], after), Status::Missed);
    let mut late = completion(id);
    late.day = after;
    assert!(state.complete(late).is_err());
    let mut last = completion(id);
    last.day = tomorrow;
    state.complete(last).unwrap();
    assert_eq!(state.quest_status_on(&state.quests[1], after), Status::Completed);
    state.validate().unwrap();
}

#[test]
fn project_bonus_is_capped_by_practice_and_by_each_chain() {
    let mut tiny = setup();
    let mut project = quest(&tiny, QuestKind::Project);
    project.bonus_milli = 40_000;
    let id = project.id;
    tiny.create_quest(project).unwrap();
    let mut one_second = completion(id);
    one_second.seconds = 1;
    assert_eq!(tiny.complete(one_second).unwrap(), 14);
    assert_eq!(tiny.character_xp_milli, 14);

    let mut partial = setup();
    let mut project = quest(&partial, QuestKind::Project);
    project.bonus_milli = 40_000;
    let id = project.id;
    partial.create_quest(project).unwrap();
    let mut open = completion(id);
    open.finish_quest = false;
    assert_eq!(partial.complete(open).unwrap(), 10_000);
    assert_ne!(partial.quests[0].status, Status::Completed);
    assert_eq!(partial.complete(completion(id)).unwrap(), 30_000);
    assert_eq!(partial.character_xp_milli, 40_000);

    let mut early = setup();
    let mut project = quest(&early, QuestKind::Project);
    project.planned_sessions = 2;
    project.bonus_milli = 40_000;
    let id = project.id;
    early.create_quest(project).unwrap();
    assert!(early.complete(completion(id)).is_err());
    assert!(early.sessions.is_empty());
    assert_eq!(early.character_xp_milli, 0);
    assert_eq!(early.quests[0].status, Status::Planned);

    let mut chains = setup();
    let mut first = quest(&chains, QuestKind::Project);
    first.bonus_milli = 40_000;
    let first_id = first.id;
    let mut second = quest(&chains, QuestKind::Project);
    second.bonus_milli = 40_000;
    chains.create_quest(first).unwrap();
    chains.create_quest(second).unwrap();
    let mut overflow = quest(&chains, QuestKind::Project);
    overflow.dependencies = vec![first_id];
    overflow.bonus_milli = 1_000;
    assert!(chains.create_quest(overflow).is_err());
    assert_eq!(chains.quests.len(), 2);
    for kind in [QuestKind::Daily, QuestKind::Habit] {
        let mut bonus = quest(&chains, kind);
        bonus.bonus_milli = 1_000;
        assert!(chains.create_quest(bonus).is_err());
    }
    let mut too_much = quest(&chains, QuestKind::Project);
    too_much.bonus_milli = 40_001;
    assert!(chains.create_quest(too_much).is_err());
    chains.validate().unwrap();
}

#[test]
fn strict_mode_accepts_only_the_confirmed_clock() {
    let mut state = setup();
    state.settings.strict_mode = true;
    let quest_id = {
        let quest = quest(&state, QuestKind::Daily);
        let id = quest.id;
        state.create_quest(quest).unwrap();
        id
    };
    let other = {
        let quest = quest(&state, QuestKind::Daily);
        let id = quest.id;
        state.create_quest(quest).unwrap();
        id
    };
    assert!(state.complete(completion(quest_id)).is_err());
    assert!(state.sessions.is_empty());

    let session = Id::new_v4();
    state.active = Some(ActiveSession {
        id: session,
        quest_id,
        elapsed_seconds: 1_500,
        running: false,
        strict: false,
        presence_confirmed: false,
        focus_confirmed: true,
        notes: String::new(),
    });
    assert!(state.complete(completion(quest_id)).is_err());
    state.active.as_mut().unwrap().strict = true;
    let mut too_long = completion(quest_id);
    too_long.id = session;
    too_long.seconds = 1_501;
    assert!(state.complete(too_long).is_err());
    let mut wrong_quest = completion(other);
    wrong_quest.id = session;
    wrong_quest.seconds = 1_500;
    assert!(state.complete(wrong_quest).is_err());
    let mut wrong_session = completion(quest_id);
    wrong_session.seconds = 1_500;
    assert!(state.complete(wrong_session).is_err());

    let mut saved = completion(quest_id);
    saved.id = session;
    assert_eq!(state.complete(saved.clone()).unwrap(), 10_000);
    assert!(state.active.is_none());
    assert!(state.sessions[0].strict);
    assert_eq!(state.complete(saved).unwrap(), 0);
    assert_eq!(state.sessions.len(), 1);
    assert_eq!(state.character_xp_milli, 10_000);

    let mut open = setup();
    let quest_id = {
        let quest = quest(&open, QuestKind::Daily);
        let id = quest.id;
        open.create_quest(quest).unwrap();
        id
    };
    let session = Id::new_v4();
    open.active = Some(ActiveSession {
        id: session,
        quest_id,
        elapsed_seconds: 1_000,
        running: true,
        strict: true,
        presence_confirmed: true,
        focus_confirmed: true,
        notes: String::new(),
    });
    let mut over = completion(quest_id);
    over.id = session;
    over.seconds = 1_001;
    assert!(open.complete(over).is_err());
    let mut typed = quest(&open, QuestKind::Daily);
    typed.skill_id = skill(&open, Domain::Body);
    let typed_id = typed.id;
    open.create_quest(typed).unwrap();
    assert!(open.complete(completion(typed_id)).is_err());
    open.active = None;
    assert_eq!(open.complete(completion(typed_id)).unwrap(), 10_000);
    assert!(!open.sessions.last().unwrap().strict);
    state.validate().unwrap();
    open.validate().unwrap();
}

#[test]
fn deadlines_miss_only_overdue_open_quests_and_return_clears_the_date() {
    let mut state = setup();
    let mut today = quest(&state, QuestKind::Daily);
    today.deadline = Some(day());
    let today_id = today.id;
    let mut tomorrow = quest(&state, QuestKind::Daily);
    tomorrow.deadline = Some(day() + Duration::days(1));
    let tomorrow_id = tomorrow.id;
    let mut yesterday = quest(&state, QuestKind::Daily);
    yesterday.deadline = Some(day() - Duration::days(1));
    let yesterday_id = yesterday.id;
    let mut paused = quest(&state, QuestKind::Daily);
    paused.deadline = Some(day() - Duration::days(1));
    paused.status = Status::Paused;
    let paused_id = paused.id;
    let mut finished = quest(&state, QuestKind::Daily);
    finished.deadline = Some(day() - Duration::days(1));
    let finished_id = finished.id;
    state.create_quest(today).unwrap();
    state.create_quest(tomorrow).unwrap();
    state.create_quest(yesterday).unwrap();
    state.create_quest(paused).unwrap();
    state.create_quest(finished).unwrap();
    state.complete(completion(finished_id)).unwrap();
    state
        .quests
        .iter_mut()
        .find(|quest| quest.id == finished_id)
        .unwrap()
        .deadline = Some(day() - Duration::days(1));
    state.active = Some(ActiveSession {
        id: Id::new_v4(),
        quest_id: yesterday_id,
        elapsed_seconds: 10,
        running: true,
        strict: false,
        presence_confirmed: false,
        focus_confirmed: true,
        notes: String::new(),
    });
    let events = state.events.len();
    state.settle_deadlines(day());
    assert_eq!(status(&state, today_id), Status::Planned);
    assert_eq!(status(&state, tomorrow_id), Status::Planned);
    assert_eq!(status(&state, yesterday_id), Status::Planned);
    assert_eq!(status(&state, paused_id), Status::Missed);
    assert_eq!(status(&state, finished_id), Status::Completed);
    assert_eq!(state.events.len(), events + 1);
    state.settle_deadlines(day());
    assert_eq!(state.events.len(), events + 1);

    state.active = None;
    state.settle_deadlines(day());
    assert_eq!(status(&state, yesterday_id), Status::Missed);
    assert!(state.complete(completion(yesterday_id)).is_err());
    state
        .set_quest_status(yesterday_id, Status::Paused)
        .unwrap();
    assert!(
        state
            .quests
            .iter()
            .find(|quest| quest.id == yesterday_id)
            .unwrap()
            .deadline
            .is_none()
    );
    state.settle_deadlines(day());
    assert_eq!(status(&state, yesterday_id), Status::Paused);
    state
        .set_quest_status(yesterday_id, Status::Planned)
        .unwrap();
    state.complete(completion(yesterday_id)).unwrap();
    assert_eq!(status(&state, yesterday_id), Status::Completed);

    let mut protected = setup();
    let mut quest = quest(&protected, QuestKind::Daily);
    quest.deadline = Some(day() - Duration::days(1));
    quest.planned_sessions = 2;
    let id = quest.id;
    protected.create_quest(quest).unwrap();
    let session = Id::new_v4();
    protected.active = Some(ActiveSession {
        id: session,
        quest_id: id,
        elapsed_seconds: 1_500,
        running: true,
        strict: false,
        presence_confirmed: false,
        focus_confirmed: true,
        notes: String::new(),
    });
    protected.settle_deadlines(day());
    assert_eq!(status(&protected, id), Status::Planned);
    let mut sitting = completion(id);
    sitting.id = session;
    sitting.finish_quest = false;
    protected.complete(sitting).unwrap();
    assert!(protected.active.is_none());
    protected.settle_deadlines(day());
    assert_eq!(status(&protected, id), Status::Missed);
}

fn status(state: &GameState, id: Id) -> Status {
    state
        .quests
        .iter()
        .find(|quest| quest.id == id)
        .unwrap()
        .status
}

#[test]
fn status_changes_reject_closed_results_and_the_running_quest() {
    let mut state = setup();
    let first = quest(&state, QuestKind::Daily);
    let first_id = first.id;
    let second = quest(&state, QuestKind::Daily);
    let second_id = second.id;
    state.create_quest(first).unwrap();
    state.create_quest(second).unwrap();
    assert!(state.set_quest_status(first_id, Status::Completed).is_err());
    assert!(state.set_quest_status(first_id, Status::Active).is_err());
    assert!(
        state
            .set_quest_status(Id::new_v4(), Status::Paused)
            .is_err()
    );
    assert_eq!(status(&state, first_id), Status::Planned);
    state.active = Some(ActiveSession {
        id: Id::new_v4(),
        quest_id: first_id,
        elapsed_seconds: 1,
        running: true,
        strict: false,
        presence_confirmed: false,
        focus_confirmed: true,
        notes: String::new(),
    });
    assert!(state.set_quest_status(first_id, Status::Paused).is_err());
    state
        .set_quest_status(second_id, Status::Cancelled)
        .unwrap();
    assert_eq!(status(&state, second_id), Status::Cancelled);
    state.active = None;
    state.complete(completion(first_id)).unwrap();
    assert!(state.set_quest_status(first_id, Status::Cancelled).is_err());
    assert_eq!(status(&state, first_id), Status::Completed);
}

#[test]
fn mastery_floor_is_one_and_missed_quests_do_not_add_a_slot() {
    let mut state = setup();
    let skill = state.skills[0].id;
    let locked = state.skills[1].id;
    assert!(state.verify_mastery(skill, "коротко".into()).is_err());
    assert!(state.verify_mastery(skill, "   семь   ".into()).is_err());
    assert!(
        state
            .verify_mastery(locked, "Навык ещё закрыт предшественником".into())
            .is_err()
    );
    state.verify_mastery(skill, "12345678".into()).unwrap();
    assert!(state.verify_mastery(skill, "12345678".into()).is_err());
    assert_eq!(state.skills[0].mastery, 1);

    let mut only_one = quest(&state, QuestKind::Daily);
    only_one.title = "Единственный квест".into();
    let only_one = only_one.id;
    state
        .create_quest(only_one_quest(&state, only_one))
        .unwrap();
    state.complete(completion(only_one)).unwrap();
    assert!(
        state
            .verify_mastery(skill, "Один квест не добавляет второе подтверждение".into())
            .is_err()
    );
    assert_eq!(state.skills[0].mastery, 1);

    let mut missed = quest(&state, QuestKind::Daily);
    missed.title = "Пропущенный квест".into();
    missed.status = Status::Missed;
    state.create_quest(missed).unwrap();
    assert!(
        state
            .verify_mastery(skill, "Пропуск не увеличивает предел".into())
            .is_err()
    );

    let mut second = quest(&state, QuestKind::Daily);
    second.title = "Второй выполненный квест".into();
    let second = second.id;
    state.create_quest(second_quest(&state, second)).unwrap();
    state.complete(completion(second)).unwrap();
    state
        .verify_mastery(
            skill,
            "Второй квест открывает ещё одно подтверждение".into(),
        )
        .unwrap();
    assert_eq!(state.skills[0].mastery, 2);
    assert_eq!(state.character_xp_milli, 20_000);
    assert_eq!(xp::rated_milli(&state), 20_000);
}

fn only_one_quest(state: &GameState, id: Id) -> Quest {
    let mut quest = quest(state, QuestKind::Daily);
    quest.id = id;
    quest.title = "Единственный квест".into();
    quest
}
fn second_quest(state: &GameState, id: Id) -> Quest {
    let mut quest = quest(state, QuestKind::Daily);
    quest.id = id;
    quest.title = "Второй выполненный квест".into();
    quest
}

fn plan(day: NaiveDate, items: Vec<(Id, f64, u32, bool)>) -> DailyPlan {
    DailyPlan {
        day,
        created_at: Utc::now(),
        items: items
            .into_iter()
            .map(|(quest_id, weight, estimate_minutes, completed)| PlanItem {
                quest_id,
                weight,
                estimate_minutes,
                completed,
                excused: false,
            })
            .collect(),
        rest: false,
        reason: String::new(),
    }
}

#[test]
fn discipline_counts_only_every_day_quests_without_a_plan() {
    let mut state = setup();
    let mut habit = quest(&state, QuestKind::Habit);
    habit.created_at = day().and_hms_opt(0, 0, 0).unwrap().and_utc();
    let id = habit.id;
    state.create_quest(habit).unwrap();
    let mut other = quest(&state, QuestKind::Habit);
    other.created_at = day().and_hms_opt(0, 0, 0).unwrap().and_utc();
    state.create_quest(other).unwrap();
    assert_eq!(discipline::calculate(&state, day()).score, Some(0.0));
    state.complete(completion(id)).unwrap();
    assert_eq!(discipline::calculate(&state, day()).score, Some(50.0));
    assert_eq!(discipline::calculate(&state, day() + Duration::days(1)).score, Some(25.0));
    assert_eq!(discipline::calculate(&state, day() + Duration::days(28)).score, Some(0.0));
    assert_eq!(discipline::calculate(&state, day() - Duration::days(1)).score, None);
    assert!(discipline::calculate(&state, day()).preliminary);
    assert!(!discipline::calculate(&state, day() + Duration::days(6)).preliminary);
}

#[test]
fn ordinary_plans_do_not_affect_discipline() {
    let mut state = setup();
    let q = quest(&state, QuestKind::Daily);
    let id = q.id;
    state.create_quest(q).unwrap();
    state.commit_plan(day(), &[id]).unwrap();
    state.complete(completion(id)).unwrap();
    assert_eq!(discipline::calculate(&state, day() + Duration::days(1)).score, None);
}

#[test]
fn removing_quests_retains_history_and_detaches_references() {
    let mut state = setup();
    let q = quest(&state, QuestKind::Daily);
    let id = q.id;
    state.create_quest(q).unwrap();
    let mut dependent = quest(&state, QuestKind::Daily);
    dependent.dependencies = vec![id];
    let kept = dependent.id;
    state.create_quest(dependent).unwrap();
    state.commit_plan(day(), &[id]).unwrap();
    state.complete(completion(id)).unwrap();
    let xp = state.character_xp_milli;
    assert!(xp > 0);
    assert!(state.remove_quests(&[id, Id::new_v4()]).is_err());
    assert!(state.quests.iter().any(|q| q.id == id));
    state.remove_quests(&[id]).unwrap();
    assert_eq!(state.character_xp_milli, xp);
    assert_eq!(state.skills[0].xp_milli, xp);
    assert_eq!(state.sessions.len(), 1);
    assert_eq!(state.plans.len(), 1);
    assert_eq!(state.quests.len(), 2);
    assert_eq!(state.quests.iter().find(|q| q.id == id).unwrap().status, Status::Completed);
    assert!(state.quests.iter().find(|q| q.id == kept).unwrap().dependencies.is_empty());
    state.validate().unwrap();
}

#[test]
fn weekly_goals_count_credited_work_and_reject_bad_weights() {
    let mut state = setup();
    let quest_id = {
        let quest = quest(&state, QuestKind::Daily);
        let id = quest.id;
        state.create_quest(quest).unwrap();
        id
    };
    let week = GameState::week(day());
    let skill_id = state.skills[0].id;
    let target = move |unit, target, weight| WeeklyTarget {
        id: Id::new_v4(),
        week,
        skill_id,
        target,
        weight,
        unit,
    };
    let mut short = completion(quest_id);
    short.seconds = 299;
    short.finish_quest = false;
    state.complete(short).unwrap();
    assert_eq!(
        balance::actual(&state, &target(TargetUnit::Sessions, 1.0, 1.0)),
        0.0
    );
    assert_eq!(
        balance::actual(&state, &target(TargetUnit::Days, 1.0, 1.0)),
        0.0
    );
    near(
        balance::actual(&state, &target(TargetUnit::Minutes, 1.0, 1.0)),
        299.0 / 60.0,
    );

    let mut enough = completion(quest_id);
    enough.seconds = 300;
    enough.finish_quest = false;
    state.complete(enough).unwrap();
    let mut again = completion(quest_id);
    again.seconds = 300;
    again.finish_quest = false;
    state.complete(again).unwrap();
    assert_eq!(
        balance::actual(&state, &target(TargetUnit::Sessions, 1.0, 1.0)),
        2.0
    );
    assert_eq!(
        balance::actual(&state, &target(TargetUnit::Days, 1.0, 1.0)),
        1.0
    );

    let mut next_week = completion(quest_id);
    next_week.day = week + Duration::days(7);
    next_week.finish_quest = false;
    state.complete(next_week).unwrap();
    assert_eq!(
        balance::actual(&state, &target(TargetUnit::Sessions, 1.0, 1.0)),
        2.0
    );

    let mut fresh = setup();
    let mut long = quest(&fresh, QuestKind::Daily);
    long.planned_sessions = 1;
    let id = long.id;
    fresh.create_quest(long).unwrap();
    let mut hour = completion(id);
    hour.seconds = 3_600;
    hour.finish_quest = false;
    fresh.complete(hour).unwrap();
    near(
        balance::actual(&fresh, &target_for(&fresh, TargetUnit::Minutes)),
        31.25,
    );
    assert_eq!(
        balance::actual(&fresh, &target_for(&fresh, TargetUnit::Milestones)),
        0.0
    );
    let mut milestone = quest(&fresh, QuestKind::Project);
    milestone.planned_sessions = 2;
    let milestone_id = milestone.id;
    fresh.create_quest(milestone).unwrap();
    let mut unfinished = completion(milestone_id);
    unfinished.finish_quest = false;
    fresh.complete(unfinished).unwrap();
    assert_eq!(
        balance::actual(&fresh, &target_for(&fresh, TargetUnit::Milestones)),
        0.0
    );
    fresh.complete(completion(id)).unwrap();
    assert_eq!(
        balance::actual(&fresh, &target_for(&fresh, TargetUnit::Milestones)),
        0.0
    );
    fresh.complete(completion(milestone_id)).unwrap();
    assert_eq!(
        balance::actual(&fresh, &target_for(&fresh, TargetUnit::Milestones)),
        1.0
    );

    fresh
        .set_target(target_for(&fresh, TargetUnit::Minutes), day())
        .unwrap();
    fresh.targets[0].target = 1.0;
    assert_eq!(balance::development(&fresh, week), Some(100.0));

    let mut weighted = setup();
    let practiced = weighted.skills[0].id;
    let idle = weighted.skills[5].id;
    let task = quest(&weighted, QuestKind::Daily);
    let id = task.id;
    weighted.create_quest(task).unwrap();
    weighted.complete(completion(id)).unwrap();
    for (skill_id, weight) in [(practiced, 10.0), (idle, 1.0)] {
        weighted
            .set_target(
                WeeklyTarget {
                    id: Id::new_v4(),
                    week,
                    skill_id,
                    target: 25.0,
                    weight,
                    unit: TargetUnit::Minutes,
                },
                day(),
            )
            .unwrap();
    }
    near(
        balance::development(&weighted, week).unwrap(),
        1_000.0 / 11.0,
    );

    let mut legacy = weighted.clone();
    legacy.targets[0].weight = 50.0;
    legacy.targets[1].weight = 10.0;
    legacy.validate().unwrap();
    assert_eq!(balance::development(&legacy, week), Some(50.0));

    let mut rejected = setup();
    let base = WeeklyTarget {
        id: Id::new_v4(),
        week,
        skill_id: rejected.skills[0].id,
        target: 25.0,
        weight: 1.0,
        unit: TargetUnit::Minutes,
    };
    for weight in [0.0, -1.0, 10.1, f64::NAN, f64::INFINITY] {
        let mut bad = base.clone();
        bad.weight = weight;
        assert!(rejected.set_target(bad, day()).is_err());
    }
    let mut bad_target = base.clone();
    bad_target.target = f64::NAN;
    assert!(rejected.set_target(bad_target, day()).is_err());
    let mut midweek = base.clone();
    midweek.week += Duration::days(1);
    assert!(rejected.set_target(midweek.clone(), day()).is_err());
    rejected.targets.push(midweek);
    assert!(rejected.validate().is_err());
    rejected.targets.clear();
    let mut previous = base.clone();
    previous.week -= Duration::days(7);
    assert!(rejected.set_target(previous, day()).is_err());
    let mut missing = base.clone();
    missing.skill_id = Id::new_v4();
    assert!(rejected.set_target(missing, day()).is_err());
    rejected.set_target(base.clone(), day()).unwrap();
    assert!(rejected.set_target(base, day()).is_err());
    assert_eq!(rejected.targets.len(), 1);
}

fn target_for(state: &GameState, unit: TargetUnit) -> WeeklyTarget {
    WeeklyTarget {
        id: Id::new_v4(),
        week: GameState::week(day()),
        skill_id: state.skills[0].id,
        target: 25.0,
        weight: 1.0,
        unit,
    }
}

#[test]
fn attributes_follow_their_own_domain_and_level_follows_the_strongest() {
    let mut state = setup();
    assert!(attribute(&state, "Дисциплина").is_none());
    assert_eq!(attribute(&state, "Восстановление"), Some(0.0));
    state.plans.push(plan(
        day() - Duration::days(1),
        vec![(Id::new_v4(), 1.0, 25, true)],
    ));
    near(attribute(&state, "Дисциплина").unwrap(), 100.0);
    near(attribute(&state, "Самоорганизация").unwrap(), 0.0);

    state
        .verify_mastery(state.skills[0].id, "Подтверждение без квестов".into())
        .unwrap();
    near(attribute(&state, "Интеллект").unwrap(), index(10.0));
    assert_eq!(attribute(&state, "Физическая форма"), Some(0.0));
    assert_eq!(xp::rated_milli(&state), 0);
    assert_eq!(xp::level(xp::rated_milli(&state)).0, 0);

    let recovery = skill(&state, Domain::Recovery);
    let mut habit = quest(&state, QuestKind::Habit);
    habit.skill_id = recovery;
    let id = habit.id;
    state.create_quest(habit).unwrap();
    state.complete(completion(id)).unwrap();
    near(attribute(&state, "Восстановление").unwrap(), index(1.0));
    near(attribute(&state, "Интеллект").unwrap(), index(10.0));

    let mut focus = setup();
    let task = quest(&focus, QuestKind::Daily);
    let id = task.id;
    focus.create_quest(task).unwrap();
    let mut brief = completion(id);
    brief.seconds = 599;
    brief.finish_quest = false;
    focus.complete(brief).unwrap();
    assert_eq!(attribute(&focus, "Концентрация"), Some(0.0));
    let mut ten = completion(id);
    ten.seconds = 600;
    ten.finish_quest = false;
    focus.complete(ten).unwrap();
    near(
        attribute(&focus, "Концентрация").unwrap(),
        index(10.0 * 0.4),
    );

    let mut capped = setup();
    let task = quest(&capped, QuestKind::Daily);
    let id = task.id;
    capped.create_quest(task).unwrap();
    let mut hour = completion(id);
    hour.seconds = 3_600;
    hour.finish_quest = false;
    capped.complete(hour).unwrap();
    near(
        attribute(&capped, "Концентрация").unwrap(),
        index(1_875.0 / 60.0 * 0.4),
    );
    assert!(attribute(&capped, "Концентрация").unwrap() < index(24.0));

    let mut spread = setup();
    for skill in &mut spread.skills {
        skill.xp_milli = 0;
    }
    for domain in Domain::ALL {
        let id = skill(&spread, domain);
        spread
            .skills
            .iter_mut()
            .find(|skill| skill.id == id)
            .unwrap()
            .xp_milli = 20_000;
    }
    assert_eq!(xp::rated_milli(&spread), 40_000);
    assert_eq!(xp::level(40_000).0, 0);
    spread.skills[0].xp_milli = 100_000;
    for skill in spread.skills.iter_mut().skip(1) {
        skill.xp_milli = 0;
    }
    assert_eq!(xp::rated_milli(&spread), 100_000);
    assert_eq!(xp::level(100_000).0, 1);
}

#[test]
fn deleting_a_skill_preserves_progress_and_references() {
    let mut state = setup();
    let removed = state.skills[0].id;
    let dependent = state.skills[1].id;
    let task = quest(&state, QuestKind::Habit);
    let id = task.id;
    state.create_quest(task).unwrap();
    let mut child = quest(&state, QuestKind::Daily);
    child.skill_id = dependent;
    child.dependencies = vec![id];
    let child_id = child.id;
    state.create_quest(child).unwrap();
    state.complete(completion(id)).unwrap();
    let xp = state.character_xp_milli;
    let sessions = state.sessions.clone();
    state.active = Some(ActiveSession {
        id: Id::new_v4(), quest_id: id, elapsed_seconds: 5, running: true,
        strict: false, presence_confirmed: false, focus_confirmed: true, notes: String::new(),
    });
    assert!(state.remove_skill(removed).is_err());
    assert!(!state.skills[0].archived);
    state.active = None;
    state.remove_skill(removed).unwrap();
    assert!(state.skills[0].archived);
    assert_eq!(state.quests.iter().find(|q| q.id == id).unwrap().status, Status::Cancelled);
    assert_eq!(state.quests.iter().find(|q| q.id == child_id).unwrap().dependencies, vec![id]);
    assert_eq!(state.character_xp_milli, xp);
    assert_eq!(state.sessions, sessions);
    assert!(state.create_quest(quest(&state, QuestKind::Daily)).is_err());
    assert!(state.set_quest_status(id, Status::Planned).is_err());
    state.validate().unwrap();
    assert!(state.remove_skill(removed).is_err());
}

#[test]
fn overflow_and_corrupt_profiles_do_not_change_a_valid_journal() {
    for (skill_xp, character_xp) in [(u64::MAX - 1, 0), (0, u64::MAX - 1)] {
        let mut state = setup();
        let task = quest(&state, QuestKind::Daily);
        let id = task.id;
        state.create_quest(task).unwrap();
        state.skills[0].xp_milli = skill_xp;
        state.character_xp_milli = character_xp;
        let sessions = state.sessions.len();
        assert!(state.complete(completion(id)).is_err());
        assert_eq!(state.skills[0].xp_milli, skill_xp);
        assert_eq!(state.character_xp_milli, character_xp);
        assert_eq!(state.sessions.len(), sessions);
    }

    let mut legacy = setup();
    let mut habit = quest(&legacy, QuestKind::Habit);
    habit.planned_sessions = 1;
    habit.difficulty = 0.8;
    legacy.quests.push(habit);
    let mut old = quest(&legacy, QuestKind::Daily);
    old.difficulty = 1.2;
    legacy.quests.push(old);
    legacy.targets.push(WeeklyTarget {
        id: Id::new_v4(),
        week: GameState::week(day()),
        skill_id: legacy.skills[0].id,
        target: 10.0,
        weight: 50.0,
        unit: TargetUnit::Minutes,
    });
    legacy.validate().unwrap();

    let mut broken = setup();
    broken.schema_version = 2;
    assert!(broken.validate().is_err());
    broken.schema_version = 1;
    broken.character_xp_milli = 1;
    assert!(broken.validate().is_err());
    broken.character_xp_milli = 0;
    let mut task = quest(&broken, QuestKind::Daily);
    task.difficulty = 0.4;
    broken.quests.push(task);
    assert!(broken.validate().is_err());
    broken.quests.clear();
    let mut left = quest(&broken, QuestKind::Daily);
    let mut right = quest(&broken, QuestKind::Daily);
    left.dependencies = vec![right.id];
    right.dependencies = vec![left.id];
    broken.quests.push(left);
    broken.quests.push(right);
    assert!(broken.validate().is_err());

    let mut state = setup();
    let task = quest(&state, QuestKind::Daily);
    let id = task.id;
    state.create_quest(task).unwrap();
    state.complete(completion(id)).unwrap();
    state.sessions[0].credited_seconds = state.sessions[0].seconds + 1;
    assert!(state.validate().is_err());
    state.sessions[0].credited_seconds = state.sessions[0].seconds;
    state.sessions[0].skill_id = skill(&state, Domain::Body);
    assert!(state.validate().is_err());
    state.checkins.push(CheckIn {
        day: day(),
        energy: 101,
        fatigue: 0,
        focus: 0,
        available_minutes: 10,
        unwell: false,
    });
    assert!(state.validate().is_err());
    state.checkins.clear();
    state.sessions[0].skill_id = state.skills[0].id;
    state.active = Some(ActiveSession {
        id: Id::new_v4(),
        quest_id: id,
        elapsed_seconds: 86_401,
        running: false,
        strict: false,
        presence_confirmed: false,
        focus_confirmed: true,
        notes: String::new(),
    });
    assert!(state.validate().is_err());
    state.active = None;
    state.validate().unwrap();
}

#[test]
fn focus_lists_match_the_front_app_or_active_site() {
    assert_eq!(
        normalize_site("https://www.GitHub.com/rust-lang"),
        Some("github.com".into())
    );
    assert_eq!(
        normalize_site("http://docs.github.com:443/path?q=1"),
        Some("docs.github.com".into())
    );
    assert_eq!(normalize_site("localhost"), Some("localhost".into()));
    assert!(normalize_site("hello world").is_none());
    assert!(normalize_site("javascript:alert(1)").is_none());
    assert!(normalize_site("com").is_none());

    let mut rules = FocusRules::default();
    assert!(rules.allows_focus("com.apple.finder", None, false));
    rules.apps = vec!["com.apple.dt.Xcode".into(), "dev.ascend.desktop".into()];
    rules.sites = vec!["github.com".into()];
    let cases = [
        ("com.apple.dt.Xcode", None, false, true, false),
        ("com.apple.dt.Xcode", None, true, true, false),
        ("dev.ascend.desktop", None, false, true, true),
        (
            "com.apple.Safari",
            Some("https://docs.github.com/en"),
            false,
            true,
            false,
        ),
        (
            "com.apple.Safari",
            Some("notgithub.com"),
            false,
            false,
            true,
        ),
        (
            "com.apple.Safari",
            Some("github.com.evil.com"),
            false,
            false,
            true,
        ),
        ("com.apple.Safari", None, false, false, true),
        ("com.apple.Safari", None, true, false, false),
        ("com.apple.finder", None, false, false, true),
        ("", None, false, false, false),
    ];
    for (bundle, host, site_unavailable, allowed, _) in cases {
        assert_eq!(rules.allows_focus(bundle, host, site_unavailable), allowed);
    }
    rules.mode = FocusListMode::ExceptListed;
    for (bundle, host, site_unavailable, _, allowed) in cases {
        assert_eq!(rules.allows_focus(bundle, host, site_unavailable), allowed);
    }
    rules.sites.clear();
    assert!(rules.allows_focus("com.apple.Safari", None, true));
    rules.apps.clear();
    assert!(rules.allows_focus("", None, true));

    let apps: Vec<_> = (0..25).map(|index| format!("app{index}.example")).collect();
    assert!(normalize_focus_lists(&apps, Vec::<String>::new()).is_err());
    let apps: Vec<_> = (0..24).map(|index| format!("app{index}.example")).collect();
    assert!(normalize_focus_lists(apps, ["https://www.GitHub.com/rust-lang"]).is_ok());
}

#[test]
fn editing_a_skill_keeps_progress_and_rejects_a_cycle() {
    let mut state = setup();
    let rust = state.skills[0].id;
    let architecture = state.skills[1].id;
    let task = quest(&state, QuestKind::Daily);
    let quest_id = task.id;
    state.create_quest(task).unwrap();
    state.complete(completion(quest_id)).unwrap();
    let xp = state.skills[0].xp_milli;
    assert!(xp > 0);
    state
        .update_skill(
            rust,
            "  Rust  ".into(),
            Domain::Mind,
            vec![],
            FocusRules {
                apps: vec!["com.apple.dt.Xcode".into()],
                sites: vec!["https://www.GitHub.com/rust-lang".into()],
                ..Default::default()
            },
        )
        .unwrap();
    assert_eq!(state.skills[0].title, "Rust");
    assert_eq!(state.skills[0].xp_milli, xp);
    assert_eq!(state.skills[0].mastery, 0);
    assert_eq!(state.skills[0].focus_rules.sites, vec!["github.com"]);
    let before = state.skills[0].clone();
    assert!(
        state
            .update_skill(
                rust,
                "Rust".into(),
                Domain::Mind,
                vec![rust],
                FocusRules::default(),
            )
            .is_err()
    );
    assert_eq!(state.skills[0].title, before.title);
    assert!(state.skills[0].prerequisites.is_empty());
    assert!(
        state
            .update_skill(
                rust,
                "Rust".into(),
                Domain::Mind,
                vec![architecture],
                FocusRules::default(),
            )
            .is_err()
    );
    assert!(state.skills[0].prerequisites.is_empty());
    assert!(
        state
            .update_skill(
                rust,
                "  ".into(),
                Domain::Mind,
                vec![],
                FocusRules::default()
            )
            .is_err()
    );
    assert_eq!(state.skills[0].title, "Rust");
    assert!(
        state
            .update_skill(
                rust,
                "Rust".into(),
                Domain::Mind,
                vec![],
                FocusRules {
                    apps: vec!["hello world".into()],
                    ..Default::default()
                },
            )
            .is_err()
    );
    assert_eq!(state.skills[0].focus_rules.apps, vec!["com.apple.dt.Xcode"]);
}

#[test]
fn recurring_habits_keep_discipline_and_import_order_does_not_change_it() {
    let mut state = setup();
    let mut habit = quest(&state, QuestKind::Habit);
    habit.created_at = (day() - Duration::days(6)).and_hms_opt(0, 0, 0).unwrap().and_utc();
    let id = habit.id;
    state.create_quest(habit).unwrap();
    for offset in (0..7).rev() {
        let date = day() - Duration::days(offset);
        state.commit_plan(date, &[id]).unwrap();
        let mut finished = completion(id);
        finished.day = date;
        state.complete(finished).unwrap();
    }
    state.validate().unwrap();
    let result = discipline::calculate(&state, day());
    near(result.score.unwrap(), 100.0);
    // Backups need not store the ledger in chronological order.
    state.sessions.reverse();
    let result = discipline::calculate(&state, day());
    near(result.score.unwrap(), 100.0);
}

#[test]
fn imported_timer_cannot_reuse_a_completed_session_identity() {
    let mut state = setup();
    let mut task = quest(&state, QuestKind::Daily);
    task.planned_sessions = 2;
    let id = task.id;
    state.create_quest(task).unwrap();
    let mut first = completion(id);
    first.finish_quest = false;
    let saved = first.id;
    state.complete(first).unwrap();
    state.active = Some(ActiveSession {
        id: saved,
        quest_id: id,
        elapsed_seconds: 1500,
        running: false,
        strict: false,
        presence_confirmed: false,
        focus_confirmed: true,
        notes: String::new(),
    });
    assert!(state.validate().is_err());
    state.active.as_mut().unwrap().id = Id::new_v4();
    state.validate().unwrap();
}

#[test]
fn extreme_imported_target_dates_do_not_overflow_calendar_arithmetic() {
    let mut state = setup();
    let mut target = target_for(&state, TargetUnit::Minutes);
    target.week = NaiveDate::MIN;
    state.targets.push(target.clone());
    assert!(state.validate().is_err());
    let task = quest(&state, QuestKind::Daily);
    let id = task.id;
    state.create_quest(task).unwrap();
    state.complete(completion(id)).unwrap();
    target.week = NaiveDate::MAX;
    assert_eq!(balance::actual(&state, &target), 0.0);
}

#[test]
fn every_day_discipline_uses_priority_not_difficulty() {
    let mut state = setup();
    let mut important = quest(&state, QuestKind::Habit);
    important.created_at = day().and_hms_opt(0, 0, 0).unwrap().and_utc();
    important.priority = 3;
    important.difficulty = 0.5;
    let id = important.id;
    state.create_quest(important).unwrap();
    let mut minor = quest(&state, QuestKind::Habit);
    minor.created_at = day().and_hms_opt(0, 0, 0).unwrap().and_utc();
    minor.priority = 1;
    minor.difficulty = 2.0;
    state.create_quest(minor).unwrap();
    assert_eq!(state.complete(completion(id)).unwrap(), 500);
    near(discipline::calculate(&state, day()).score.unwrap(), 75.0);
    near(discipline::calculate(&state, day() + Duration::days(1)).score.unwrap(), 37.5);
}

#[test]
fn difficulty_scaled_habit_rewards_respect_shared_daily_cap() {
    let mut state = setup();
    for (difficulty, expected) in [(0.5, 500), (2.0, 2000), (2.0, 1500), (1.0, 0)] {
        let mut habit = quest(&state, QuestKind::Habit);
        habit.difficulty = difficulty;
        let id = habit.id;
        state.create_quest(habit).unwrap();
        assert_eq!(state.complete(completion(id)).unwrap(), expected);
        assert!(state.sessions.last().unwrap().completed_quest);
    }
    assert_eq!(state.character_xp_milli, 4000);
}


#[test]
fn habit_history_preserves_missed_days_across_pause_resume_and_expiration() {
    use crate::habit_history::HabitHistory;
    let mut state = setup();
    let mut q = quest(&state, QuestKind::Habit);
    q.created_at = day().and_hms_opt(12, 0, 0).unwrap().and_utc();
    let id = q.id;
    q.planned_sessions = 5;
    q.habit_duration_start = Some(day());
    let before = state.clone();
    state.create_quest(q).unwrap();
    HabitHistory::reconcile(&before, &mut state, day());
    let before = state.clone();
    state.complete(completion(id)).unwrap();
    HabitHistory::reconcile(&before, &mut state, day());
    let before = state.clone();
    state.set_quest_status(id, Status::Paused).unwrap();
    HabitHistory::reconcile(&before, &mut state, day() + Duration::days(1));
    // The second day was already due; the third day is paused.
    near(discipline::calculate(&state, day() + Duration::days(2)).score.unwrap(), 50.0);
    let before = state.clone();
    state.set_quest_status(id, Status::Planned).unwrap();
    HabitHistory::reconcile(&before, &mut state, day() + Duration::days(3));
    // Two more commitments on days 4 and 5, no commitments after the limit.
    near(discipline::calculate(&state, day() + Duration::days(5)).score.unwrap(), 25.0);
    let before = state.clone();
    state.remove_quests(&[id]).unwrap();
    HabitHistory::reconcile(&before, &mut state, day() + Duration::days(5));
    near(discipline::calculate(&state, day() + Duration::days(5)).score.unwrap(), 25.0);
    assert_eq!(discipline::calculate(&state, day() + Duration::days(32)).score, None);
    assert_eq!(state.sessions.len(), 1);
    assert_eq!(state.character_xp_milli, 1000);
    state.validate().unwrap();
}
