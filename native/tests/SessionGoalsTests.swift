import Foundation

@main struct SessionGoalsTests {
  static func main() throws {
    SessionMotionTests.run()
    precondition(OrbTips.all.count == 91)
    let tipCount = OrbTips.all.count
    precondition(OrbTips.normalized(-1) == tipCount - 1)
    precondition(OrbTips.normalized(tipCount) == 0)
    precondition(OrbTips.normalized(tipCount + 37) == 37)
    for language in AppLanguage.allCases {
      let titles = OrbTips.all.map { $0.title(in: language) }
      let bodies = OrbTips.all.map { $0.body(in: language) }
      precondition(Set(titles).count == tipCount && Set(bodies).count == tipCount)
      precondition(titles.allSatisfy { !$0.isEmpty } && bodies.allSatisfy { !$0.isEmpty })
    }
    for index in 0..<OrbTips.all.count {
      let next = OrbTips.step(from: index, forward: true)
      let previous = OrbTips.step(from: index, forward: false)
      precondition(next == (index + 1) % tipCount && previous == (index + tipCount - 1) % tipCount)
      precondition(OrbTips.step(from: next, forward: false) == index)
    }
    print("Orb tips OK: unique bilingual tips, circular navigation")
    try dashboardTests()
    try hourlyPracticeTests()
    precondition(clock(0) == "00h 00m")
    precondition(clock(3599) == "00h 59m")
    precondition(clock(3600) == "01h 00m")
    precondition(duration(minutes: 150) == "02h 30m")
    precondition(duration(minutes: Double(Int32.max) * 60) == "2147483647h 00m")
    precondition(duration(minutes: 1e30).contains("e+"))
    precondition(duration(minutes: .infinity) == "00h 00m")
    precondition(practicePlannedDuration(-1) == "00")
    precondition(practicePlannedDuration(0) == "00")
    precondition(practicePlannedDuration(5) == "05")
    precondition(practicePlannedDuration(45) == "45")
    precondition(practicePlannedDuration(59) == "59")
    precondition(practicePlannedDuration(60) == "01h 00m")
    precondition(practicePlannedDuration(90) == "01h 30m")
    precondition(formattedDurationText("90 мин, 150 minutes") == "01h 30m, 02h 30m")
    precondition(formattedDurationText("Учтено 60.00 из 90.00 мин") == "Учтено 01h 00m из 01h 30m")
    let data = Data(
      """
      {"id":"q","title":"Study","outcome":"Finish exercises","skill_id":"skill",
       "kind":"Daily","priority":2,"estimate_minutes":25,"difficulty":1,
       "bonus_milli":0,"deadline":null,"dependencies":[],"status":"Active"}
      """.utf8)
    let legacy = try JSONDecoder().decode(Quest.self, from: data)
    precondition(legacy.sessionTarget == 1 && !legacy.closed)
    var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    object["planned_sessions"] = 5
    let current = try JSONDecoder().decode(
      Quest.self, from: JSONSerialization.data(withJSONObject: object))
    precondition(current.sessionTarget == 5)
    let sessions = (0..<8).map { index in
      Session(
        id: "s\(index)", quest_id: "q", skill_id: "skill",
        day: index < 5 ? "2026-11-15" : "2026-11-16", seconds: 1500,
        reward_milli: 10000, explanation: "Practice", result: "Exercises", completed_quest: false)
    }
    let totals = QuestPractice.totals(sessions)
    precondition(totals["q"]?.sessions == 8 && totals["q"]?.seconds == 12000)
    precondition(QuestPractice.totals([]).isEmpty)
    precondition(!current.closed, "Reaching the session plan must not complete a task")
    print(
      "Session models OK: legacy defaults, planned counts, 5 + 3 sessions across days, total time, no automatic completion"
    )
  }

  static func hourlyPracticeTests() throws {
    let data = Data("""
      {"id":"a","quest_id":"q","skill_id":"skill","day":"2026-12-05","seconds":5400,
       "reward_milli":0,"explanation":"","result":"","completed_quest":false,
       "completed_at":"2026-12-04T22:30:00.000Z","utc_offset_seconds":7200}
      """.utf8)
    let session = try JSONDecoder().decode(Session.self, from: data)
    let yesterday = HourlyPractice.totals(day: "2026-12-04", sessions: [session])
    let today = HourlyPractice.totals(day: "2026-12-05", sessions: [session])
    precondition(yesterday.seconds.count == 24 && today.seconds.count == 24)
    precondition(yesterday.seconds[23] == 3600 && today.seconds[0] == 1800)
    precondition(yesterday.minutes + today.minutes == 90)
    precondition(today.bySkill["skill"] == 30)
    var next = session
    next.id = "b"
    next.completed_at = "2026-12-05T10:15:00Z"
    next.seconds = 2700
    next.skill_id = "other"
    let combined = HourlyPractice.totals(day: "2026-12-05", sessions: [session, next])
    precondition(combined.seconds[11] == 1800 && combined.seconds[12] == 900)
    precondition(combined.minutes == 75 && combined.bySkill["other"] == 45)
    precondition(HourlyPractice.totals(day: "2026-12-06", sessions: [session, next]).minutes == 0)
    print("Hourly practice OK: 24 bins, saved offset, fractional ISO timestamp, midnight, per-skill totals")
  }

  static func dashboardTests() throws {
    func quest(_ id: String, kind: String = "Daily", priority: Int = 2, status: String = "Planned") -> Quest {
      Quest(id: id, title: id, outcome: "", skill_id: "skill", kind: kind, priority: priority,
            estimate_minutes: 25, planned_sessions: 1, difficulty: 1, bonus_milli: 0,
            deadline: nil, dependencies: [], status: status)
    }
    let summary = try JSONDecoder().decode(Summary.self, from: Data("""
      {"today":"2026-12-04","week":"2026-W49","level":1,"level_xp":0,"next_xp":100,
       "preliminary":false,"suggested_minutes":25,"recommendation":"","recommendation_detail":"",
       "proposed":[],"unlocked_skills":[],"unlocked_quests":["daily","habit","done","paused","closed","low"],
       "attributes":[],"history":[],"targets":[],"directory":""}
      """.utf8))
    var state = GameState(settings: Profile(name: "Test", avatar: nil, bio: nil, dark: true,
      growth_percent: 10, daily_minutes: 90, onboarded: true), character_xp_milli: 0,
      skills: [], quests: [quest("daily", priority: 5), quest("habit", kind: "Habit"),
        quest("done", kind: "Habit", priority: 9), quest("paused", kind: "Habit", status: "Paused"),
        quest("closed", status: "Completed"), quest("locked", priority: 10), quest("low", priority: 1)],
      sessions: [Session(id: "s", quest_id: "done", skill_id: "skill", day: summary.today,
        seconds: 60, reward_milli: 0, explanation: "", result: "", completed_quest: true)],
      plans: [], targets: [], checkins: [], journal: [], events: [], active: nil)
    func practice() -> DashboardPractice { DashboardPractice(state: state, summary: summary) }
    precondition(practice().ordered.map(\.id) == ["done", "daily", "habit", "low"])
    precondition(practice().timerQuest?.id == "daily")
    precondition(practice().secondsToday == 60 && practice().sessionsToday == 1)
    precondition(practice().savedSessions(state.quests[2]) == 1)
    state.quests.removeAll { $0.id == "habit" }
    precondition(practice().timerQuest?.id == "daily", "Skip habits already done today")
    state.active = ActiveSession(id: "active", quest_id: "low", elapsed_seconds: 30,
      running: true, strict: false, presence_confirmed: nil, notes: "")
    precondition(practice().timerQuest?.id == "low", "Active session takes precedence")
    state.active = nil
    state.quests.removeAll { ["daily", "low"].contains($0.id) }
    precondition(practice().timerQuest == nil)
    // Enlarging the rendered orb must not enlarge the timer’s nominal row height.
    precondition(DashboardTopSizing.orbDiameter(compact: true) == 208)
    precondition(DashboardTopSizing.orbDiameter(compact: false) == 270)
    precondition(DashboardTopSizing.orbLayoutHeight(compact: true) == 174)
    precondition(DashboardTopSizing.orbLayoutHeight(compact: false) == 226)
    precondition(WorkspaceWindowSizing.minimumWidth(sidebarWidth: 204) == 944)
    precondition(WorkspaceWindowSizing.minimumWidth(sidebarWidth: 180) == 920)
    precondition(WorkspaceWindowSizing.minimumWidth(sidebarWidth: 250) == 990)
    for sidebar: CGFloat in [180, 204, 250] {
      let minimum = WorkspaceWindowSizing.minimumWidth(sidebarWidth: sidebar)
      let content = minimum - sidebar - WorkspaceWindowSizing.horizontalInsets
      precondition(!DashboardTopSizing.usesCompactTimer(content))
      precondition(DashboardTopSizing.usesCompactTimer(content - 1))
      precondition(WorkspaceWindowSizing.maximumSidebarWidth(in: minimum) == sidebar)
    }
    precondition(!DashboardTopSizing.isWide(959) && DashboardTopSizing.isWide(960))
    precondition(DashboardTopSizing.usesCompactTimer(699) && !DashboardTopSizing.usesCompactTimer(700))
    precondition(!DashboardTopSizing.usesCompactTimer(959) && !DashboardTopSizing.usesCompactTimer(960))
    precondition(DashboardTopSizing.timerWidth(960) == 700 && DashboardTopSizing.summaryWidth(960) == 240)
    precondition(!DashboardTopSizing.lowerIsWide(759) && DashboardTopSizing.lowerIsWide(760))
    for width: CGFloat in [699, 700, 760, 867, 868, 900, 959, 960, 961, 1000, 1186, 1187, 1199, 1200, 1440, 2000] {
      let timer = DashboardTopSizing.timerWidth(width)
      let summaryWidth = DashboardTopSizing.summaryWidth(width)
      if DashboardTopSizing.isWide(width) {
        let columns = DashboardTopSizing.columns(width, summaryBesideTimer: true)
        precondition(timer == columns.left && summaryWidth == columns.right)
        precondition(timer >= DashboardTopSizing.minimumTimerWidth && summaryWidth >= DashboardTopSizing.minimumSummaryWidth)
        precondition(!DashboardTopSizing.usesCompactTimer(width))
        // Card inset (20 each side), full-size orb (270), and gap (20)
        // leave the clock its full 340 pt text column at every wide width.
        precondition(timer - 40 - DashboardTopSizing.orbDiameter(compact: false) - 20 >= 340)
        if width >= 1187 { precondition(abs(timer / (width - DashboardTopSizing.spacing) - 0.6) < 0.001) }
        precondition(abs(timer + summaryWidth + DashboardTopSizing.spacing - width) < 0.001)
      } else {
        precondition(timer == width && summaryWidth == width)
      }
    }
    for width: CGFloat in [760, 900, 1199] {
      let columns = DashboardTopSizing.columns(width, summaryBesideTimer: false)
      precondition(columns.left == columns.right && columns.left == (width - 20) / 2)
    }
    let wideColumns = DashboardTopSizing.columns(1200, summaryBesideTimer: true)
    precondition(wideColumns.left == 708 && wideColumns.right == 472)
    precondition(abs(DashboardTopSizing.timerWidth(1185, wide: true) + DashboardTopSizing.summaryWidth(1185, wide: true) + DashboardTopSizing.spacing - 1185) < 0.001)
    for titles in [["Zebra", "alpha", "ALPHA"], ["Яблоко", "атом", "АТОМ"]] {
      var orderedState = state
      var candidates = [quest("z"), quest("b"), quest("a")]
      for index in candidates.indices { candidates[index].title = titles[index] }
      orderedState.quests = candidates
      var orderedSummary = summary
      orderedSummary.unlocked_quests = ["z", "b", "a"]
      precondition(DashboardPractice(state: orderedState, summary: orderedSummary).ordered.map(\.id) == ["a", "b", "z"], "Alphabet/case/ID ties must be stable")
    }
    print("Dashboard OK: default quest, completed/locked/paused filtering, active precedence, empty state, responsive widths")
  }

}
