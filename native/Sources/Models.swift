import Foundation

struct GameState: Decodable {
  var settings: Profile
  var character_xp_milli: UInt64
  var skills: [Skill]
  var quests: [Quest]
  var sessions: [Session]
  var plans: [DailyPlan]
  var targets: [WeeklyTarget]
  var checkins: [CheckIn]
  var journal: [JournalEntry]
  var events: [GameEvent]
  var active: ActiveSession?
  var routine_versions: [RoutineVersion]?
  var routine_days: [RoutineDay]?
  var fulfilledQuestIDs: Set<String> {
    var days: [String: Set<String>] = [:]
    for session in sessions where session.completed_quest {
      days[session.quest_id, default: []].insert(session.day)
    }
    return Set(quests.compactMap { quest in
      quest.status == "Completed"
        || (quest.kind == "Habit" && (days[quest.id]?.count ?? 0) >= max(quest.sessionTarget, 7))
        ? quest.id : nil
    })
  }
  func habitDays(_ id: String) -> Int {
    Set(sessions.filter { $0.quest_id == id && $0.completed_quest }.map(\.day)).count
  }
  func questFulfilled(_ quest: Quest) -> Bool {
    if quest.status == "Completed" { return true }
    return quest.kind == "Habit" && habitDays(quest.id) >= max(quest.sessionTarget, 7)
  }
  func skillQuestsCompleted(_ id: String) -> Bool {
    quests
      .filter { $0.skill_id == id && $0.status != "Cancelled" && $0.status != "Missed" }
      .allSatisfy { questFulfilled($0) }
  }
  var closedSkillIDs: Set<String> {
    var candidates = Set(skills.lazy.filter { $0.mastery > 0 }.map(\.id))
    var habits: [Quest] = []
    for quest in quests where candidates.contains(quest.skill_id) && !quest.closed {
      if quest.kind == "Habit" { habits.append(quest) }
      else { candidates.remove(quest.skill_id) }
    }
    if !habits.isEmpty && !candidates.isEmpty {
      let fulfilled = fulfilledQuestIDs
      for quest in habits where !fulfilled.contains(quest.id) { candidates.remove(quest.skill_id) }
    }
    return candidates
  }
  func skillClosed(_ skill: Skill) -> Bool {
    skill.mastery > 0 && skillQuestsCompleted(skill.id)
  }
  func verificationCap(_ id: String) -> Int {
    let open = quests.filter {
      $0.skill_id == id && $0.status != "Cancelled" && $0.status != "Missed"
    }
    return max(1, open.filter { questFulfilled($0) }.count)
  }
  func canVerifySkill(_ id: String, summary: Summary) -> Bool {
    guard summary.unlocked_skills.contains(id), skillQuestsCompleted(id),
      let skill = skills.first(where: { $0.id == id })
    else { return false }
    return skill.mastery < verificationCap(id)
  }
  func skill(_ id: String) -> String { skills.first { $0.id == id }?.displayTitle ?? "" }
  func quest(_ id: String) -> Quest? { quests.first { $0.id == id } }
}
/// Shared ordering and session totals for the visible practice list and idle timer.
struct DashboardPractice {
  let state: GameState
  let ordered: [Quest]
  let secondsToday: Int
  let sessionsToday: Int
  private let historyCounts: [String: Int]
  private let practicedToday: Set<String>

  init(state: GameState, summary: Summary) {
    self.state = state
    var counts: [String: Int] = [:]
    var practiced = Set<String>()
    var seconds = 0
    var sessions = 0
    for session in state.sessions {
      counts[session.quest_id, default: 0] += 1
      if session.day == summary.today {
        practiced.insert(session.quest_id)
        seconds += session.seconds
        sessions += 1
      }
    }
    historyCounts = counts
    practicedToday = practiced
    secondsToday = seconds
    sessionsToday = sessions
    let unlocked = Set(summary.unlocked_quests)
    ordered = state.quests.filter { quest in
      !quest.closed && quest.status != "Paused" && unlocked.contains(quest.id)
    }.sorted { a, b in
      if a.priority != b.priority { return a.priority > b.priority }
      let comparison = a.title.localizedCaseInsensitiveCompare(b.title)
      if comparison != .orderedSame { return comparison == .orderedAscending }
      return a.id < b.id
    }
  }

  func doneToday(_ quest: Quest) -> Bool {
    quest.kind == "Habit" && practicedToday.contains(quest.id)
  }

  func savedSessions(_ quest: Quest) -> Int { historyCounts[quest.id, default: 0] }

  var firstAvailable: Quest? { ordered.first { !doneToday($0) } }

  var timerQuest: Quest? {
    if let active = state.active { return state.quest(active.quest_id) }
    return firstAvailable
  }


}

/// Use one column grid for both dashboard rows, excluding the sidebar.
enum DashboardTopSizing {
  // Reserve the full-size orb and the unscaled 60 pt clock before moving
  // the summary beside the timer. A narrow timer column is never wide mode.
  static let minimumTimerWidth: CGFloat = 700
  static let minimumSummaryWidth: CGFloat = 240
  static let wideThreshold: CGFloat = minimumTimerWidth + minimumSummaryWidth + spacing
  static let lowerThreshold: CGFloat = 760
  static let spacing: CGFloat = 20
  static func orbDiameter(compact: Bool) -> CGFloat { compact ? 208 : 270 }
  // Keep the original vertical reservation independently of the rendered orb.
  static func orbLayoutHeight(compact: Bool) -> CGFloat { compact ? 174 : 226 }
  static func isWide(_ width: CGFloat) -> Bool { width >= wideThreshold }
  static func lowerIsWide(_ width: CGFloat) -> Bool { width >= lowerThreshold }
  static func columns(_ width: CGFloat, summaryBesideTimer: Bool) -> (left: CGFloat, right: CGFloat) {
    let available = max(0, width - spacing)
    let left = summaryBesideTimer ? max(minimumTimerWidth, min(available - minimumSummaryWidth, available * 0.6)) : available * 0.5
    return (left, available - left)
  }
  static func timerWidth(_ width: CGFloat, wide: Bool? = nil) -> CGFloat {
    (wide ?? isWide(width)) ? columns(width, summaryBesideTimer: true).left : width
  }
  static func usesCompactTimer(_ width: CGFloat) -> Bool { timerWidth(width) < minimumTimerWidth }
  static func summaryWidth(_ width: CGFloat, wide: Bool? = nil) -> CGFloat {
    (wide ?? isWide(width)) ? columns(width, summaryBesideTimer: true).right : width
  }
}

struct RoutineItem: Decodable, Identifiable {
  var id: String
  var title: String
}
struct RoutineVersion: Decodable {
  var effective_from: String
  var enabled: Bool
  var items: [RoutineItem]
}
struct RoutineDay: Decodable {
  var day: String
  var completed: [String]
}
struct RoutineChecklistItem: Decodable, Identifiable {
  var id: String
  var title: String
  var completed: Bool
}
struct DailyRoutine: Decodable {
  var day: String
  var items: [RoutineChecklistItem]
}
struct RoutineDraftItem: Identifiable {
  let id = UUID()
  var title = ""
}
enum RoutineDraft {
  static let maxItems = 12
  static var blank: [RoutineDraftItem] { (0..<3).map { _ in RoutineDraftItem() } }
  static func titles(_ rows: [RoutineDraftItem]) -> [String] {
    rows.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
  }
  static func valid(_ rows: [RoutineDraftItem]) -> Bool {
    let names = titles(rows)
    return rows.count <= maxItems && !names.isEmpty && names.count <= maxItems
      && names.allSatisfy { $0.unicodeScalars.count <= 100 }
      && Set(names.map { $0.lowercased() }).count == names.count
  }
}
struct Profile: Decodable {
  var name: String
  var avatar: String?
  var bio: String?
  var dark: Bool
  var growth_percent: Int
  var daily_minutes: Int
  var onboarded: Bool
  var strict_mode: Bool? = nil
}
enum FocusListMode: String, Decodable {
  case onlyListed = "only_listed"
  case exceptListed = "except_listed"
}

struct Skill: Decodable, Identifiable, Equatable {
  var id: String
  var title: String
  var domain: String
  var xp_milli: UInt64
  var mastery: Int
  var evidence: [String]
  var prerequisites: [String]
  var focus_list_mode: FocusListMode? = nil
  var allowed_apps: [String]? = nil
  var allowed_sites: [String]? = nil
  var excluded_apps: [String]? = nil
  var excluded_sites: [String]? = nil
  var focusListMode: FocusListMode { focus_list_mode ?? .onlyListed }
  var focusApps: [String] {
    (focusListMode == .exceptListed ? excluded_apps ?? allowed_apps : allowed_apps) ?? []
  }
  var focusSites: [String] {
    (focusListMode == .exceptListed ? excluded_sites ?? allowed_sites : allowed_sites) ?? []
  }
  var restrictsFocus: Bool { !focusApps.isEmpty || !focusSites.isEmpty }
}
struct QuestStep: Decodable, Identifiable, Equatable {
  var id: String
  var title: String
  var done: Bool
}
enum QuestRepeatMode: String, CaseIterable, Sendable {
  case untilDone = "Daily"
  case oneStep = "Project"
  case everyDay = "Habit"

  var label: String {
    switch self {
    case .untilDone: "Until it's done"
    case .oneStep: "One step"
    case .everyDay: "Every day"
    }
  }
}

struct Quest: Decodable, Identifiable, Equatable {
  var id: String
  var title: String
  var outcome: String
  var skill_id: String
  var kind: String
  var priority: Int
  var estimate_minutes: Int
  var planned_sessions: Int?
  var sessionTarget: Int { planned_sessions ?? 1 }
  var difficulty: Double
  var bonus_milli: UInt64
  var deadline: String?
  var dependencies: [String]
  var steps: [QuestStep]? = nil
  var questSteps: [QuestStep] { steps ?? [] }
  var status: String
  var closed: Bool { ["Completed", "Cancelled", "Missed"].contains(status) }
  var statusName: String {
    [
      "Planned": "Planned", "Active": "In progress", "Paused": "Paused",
      "Completed": "Completed", "Cancelled": "Cancelled", "Missed": "Missed",
    ][status].map { L($0) } ?? status
  }
  var kindName: String {
    L(QuestRepeatMode(rawValue: kind)?.label ?? kind)
  }
}
struct Session: Decodable, Identifiable {
  var id: String
  var quest_id: String
  var skill_id: String
  var day: String
  var seconds: Int
  var reward_milli: UInt64
  var explanation: String
  var result: String
  var completed_quest: Bool
  var strict: Bool?
  var completed_at: String? = nil
  var utc_offset_seconds: Int? = nil
}
// Saved sessions carry a completion instant and elapsed practice, not individual pause intervals.
// Reconstruct a contiguous interval ending at completion in the recorded local UTC offset.
struct HourlyPractice {
  var seconds = Array(repeating: 0.0, count: 24)
  var bySkill: [String: Double] = [:]
  var minutes: Double { seconds.reduce(0, +) / 60 }

  static func totals(day: String, sessions: [Session]) -> HourlyPractice {
    var result = HourlyPractice()
    let dayFormat = DateFormatter()
    dayFormat.locale = Locale(identifier: "en_US_POSIX")
    dayFormat.calendar = Calendar(identifier: .gregorian)
    dayFormat.timeZone = TimeZone(secondsFromGMT: 0)
    dayFormat.dateFormat = "yyyy-MM-dd"
    guard let midnight = dayFormat.date(from: day) else { return result }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let plain = ISO8601DateFormatter()
    for session in sessions where session.seconds > 0 {
      guard let stamp = session.completed_at,
            let end = fractional.date(from: stamp) ?? plain.date(from: stamp) else { continue }
      let localEnd = end.timeIntervalSince(midnight) + Double(session.utc_offset_seconds ?? 0)
      let localStart = localEnd - Double(session.seconds)
      guard localStart < 86400, localEnd > 0 else { continue }
      for hour in 0..<24 {
        let lower = max(localStart, Double(hour * 3600))
        let upper = min(localEnd, Double((hour + 1) * 3600))
        let overlap = max(0, upper - lower)
        result.seconds[hour] += overlap
        result.bySkill[session.skill_id, default: 0] += overlap / 60
      }
    }
    return result
  }
}

struct QuestPractice {
  var sessions = 0
  var seconds = 0
  static func totals(_ sessions: [Session]) -> [String: QuestPractice] {
    var totals: [String: QuestPractice] = [:]
    for session in sessions {
      totals[session.quest_id, default: QuestPractice()].sessions += 1
      totals[session.quest_id, default: QuestPractice()].seconds += session.seconds
    }
    return totals
  }
}
struct ActiveSession: Decodable, Equatable {
  var id: String
  var quest_id: String
  var elapsed_seconds: Int
  var running: Bool
  var strict: Bool?
  var presence_confirmed: Bool?
  var focus_confirmed: Bool? = nil
  var isStrict: Bool { strict == true }
  var isCounting: Bool {
    running && (!isStrict || presence_confirmed == true) && focus_confirmed != false
  }
  var notes: String
}
struct PlanItem: Decodable, Identifiable {
  var quest_id: String
  var completed: Bool
  var excused: Bool
  var estimate_minutes: Int
  var id: String { quest_id }
}
struct DailyPlan: Decodable {
  var day: String
  var items: [PlanItem]
  var rest: Bool
  var reason: String
}
struct WeeklyTarget: Decodable, Identifiable {
  var id: String
  var week: String
  var skill_id: String
  var target: Double
  var weight: Double
  var unit: String
  var unitName: String {
    L(
      ["Minutes": "min", "Sessions": "sessions", "Days": "days", "Milestones": "milestones"][unit]
        ?? unit)
  }
}
struct CheckIn: Decodable {
  var day: String
  var energy: Int
  var fatigue: Int
  var focus: Int
  var available_minutes: Int
  var unwell: Bool
}
struct JournalEntry: Decodable, Identifiable {
  var id: String
  var day: String
  var text: String
}
struct GameEvent: Decodable, Identifiable {
  var id: String
  var at: String
  var kind: String
  var description: String
}
struct Attribute: Decodable, Identifiable {
  var name: String
  var value: Double
  var id: String { name }
}
struct HistoryDay: Decodable, Identifiable {
  var day: String
  var minutes: Double
  var xp: Double
  var fatigue: Double?
  var discipline: Double?
  var id: String { day }
}
struct TargetActual: Decodable {
  var id: String
  var actual: Double
}
struct Summary: Decodable {
  var routine_today: DailyRoutine?
  var today: String
  var week: String
  var level: Int
  var level_xp: Double
  var next_xp: Double
  var discipline: Double?
  var preliminary: Bool
  var balance: Double?
  var suggested_minutes: Int
  var recommendation: String
  var recommendation_detail: String
  var proposed: [String]
  var unlocked_skills: [String]
  var unlocked_quests: [String]
  var attributes: [Attribute]
  var history: [HistoryDay]
  var targets: [TargetActual]
  var directory: String
  func actual(_ id: String) -> Double { targets.first { $0.id == id }?.actual ?? 0 }
}
struct ImportPreview: Decodable {
  var name: String
  var skills: Int
  var quests: Int
  var sessions: Int
}
struct AIWorkspace: Codable, Equatable, Sendable {
  let scope: UUID
  let revision: Int64
}

struct AIPlanResult: Codable, Equatable, Sendable {
  struct CreatedQuest: Codable, Equatable, Sendable {
    let ref: String
    let id: String
  }
  let created: Int
  let updated: Int
  let deleted: Int
  let retained: Int
  let quest_ids: [CreatedQuest]
}

struct Extra: Decodable {
  var file: String?
  var preview: ImportPreview?
  var ai_result: AIPlanResult?
}
struct TimerSnapshot: Decodable {
  var active: ActiveSession?
}
struct EngineMetadata: Decodable {
  var product_version: String
  var engine_version: String
  var protocol_version: Int
  var build: String
}
struct Response: Decodable {
  var metadata: EngineMetadata?
  var backup_warning: String?
  var ai_workspace: AIWorkspace?
  var timer: TimerSnapshot?
  var ok: Bool
  var error: String?
  var state: GameState?
  var summary: Summary?
  var extra: Extra?
}

enum Page: String, CaseIterable, Identifiable {
  case dashboard = "Today"
  case character = "Character"
  case skills = "Skills"
  case skillTree = "Skill tree"
  case quests = "Quests"
  case balance = "Balance"
  case analytics = "Analytics"
  case journal = "Journal"
  case settings = "Settings"
  var id: Self { self }
  /// Sidebar entries. Character sits in the profile row; Settings opens from that page.
  static var menu: [Page] {
    allCases.filter { $0 != .character && $0 != .settings && $0 != .skillTree }
  }
  var symbol: String {
    switch self {
    case .dashboard: "sun.max"
    case .character: "person.crop.circle"
    case .skills: "point.3.connected.trianglepath.dotted"
    case .skillTree: "point.3.filled.connected.trianglepath.dotted"
    case .quests: "checklist"
    case .balance: "scale.3d"
    case .analytics: "chart.bar"
    case .journal: "book.closed"
    case .settings: "gearshape"
    }
  }
}
enum SettingsTab: String, CaseIterable, Identifiable {
  case general = "General"
  case notifications = "Notifications"
  case shortcuts = "Shortcuts"
  case data = "Data"
  case rules = "Rules"
  var id: Self { self }
}
enum Sheet: Identifiable {
  case quest, skill, target
  case editSkill(String)
  case editQuest(String)
  case editJournal(String)
  case startSession(String)
  case mastery(String)
  case finish(String, String, Int, String)
  case plan
  case excuse(String?)
  case checkin, journal, milestones
  var id: String {
    switch self {
    case .quest: "quest"
    case .editQuest(let id): "edit-quest-" + id
    case .editJournal(let id): "edit-journal-" + id
    case .startSession(let id): "start-session-" + id
    case .skill: "skill"
    case .editSkill(let id): "edit-skill-" + id
    case .target: "target"
    case .mastery: "mastery"
    case .finish: "finish"
    case .plan: "plan"
    case .excuse: "excuse"
    case .checkin: "checkin"
    case .journal: "journal"
    case .milestones: "milestones"
    }
  }
}
func duration(minutes: Double) -> String {
  let rounded = minutes.isFinite ? max(0, minutes.rounded(.down)) : 0
  guard let total = Int64(exactly: rounded) else {
    return String(format: "%.2eh", rounded / 60)
  }
  return String(format: "%02lldh %02lldm", total / 60, total % 60)
}
// Only planned durations in Practice omit the zero-hour field.
func practicePlannedDuration(_ minutes: Int) -> String {
  let total = max(0, minutes)
  return total < 60 ? String(format: "%02d", total) : duration(minutes: Double(total))
}
func clock(_ seconds: Int) -> String { duration(minutes: Double(seconds) / 60) }

func number(_ value: Double) -> String {
  value.formatted(.number.locale(AppLanguage.current.locale).precision(.fractionLength(0...1)))
}
private let dateTextLock = NSLock()
private let dateTextParser: DateFormatter = {
  let formatter = DateFormatter()
  formatter.locale = Locale(identifier: "en_US_POSIX")
  formatter.calendar = Calendar(identifier: .gregorian)
  formatter.dateFormat = "yyyy-MM-dd"
  return formatter
}()
private let dateTextFormatters: [AppLanguage: DateFormatter] = Dictionary(
  uniqueKeysWithValues: AppLanguage.allCases.map { language in
    let formatter = DateFormatter()
    formatter.locale = language.locale
    formatter.dateStyle = .medium
    return (language, formatter)
  })
func dateText(_ text: String) -> String {
  dateTextLock.lock()
  defer { dateTextLock.unlock() }
  guard let date = dateTextParser.date(from: String(text.prefix(10))) else { return text }
  return dateTextFormatters[AppLanguage.current]?.string(from: date) ?? text
}
