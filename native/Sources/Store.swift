import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Only the timer surfaces observe elapsed seconds. The rest of the app receives
// a Store update when session identity, notes, gates, or other profile data change.
@MainActor final class SessionClockState: ObservableObject {
  @Published private(set) var elapsedSeconds = 0
  func update(_ seconds: Int) {
    if elapsedSeconds != seconds { elapsedSeconds = seconds }
  }
}

@MainActor final class Store: ObservableObject {
  let orbDynamics = OrbDynamics()
  private var sessionEvents = SessionEvents()
  @Published private(set) var motionCue: MotionCue?
  @Published private(set) var engineUnavailable = false
  let presence = PresenceMonitor()
  let focusReporter = FocusReporter()
  let sessionTime = SessionClockState()
  @Published private(set) var stateSnapshot: GameState?
  // All commands and callers still see the authoritative engine time, even
  // when the snapshot has not been republished for a clock-only change.
  var state: GameState? {
    var current = stateSnapshot
    if current?.active != nil { current?.active?.elapsed_seconds = sessionTime.elapsedSeconds }
    return current
  }
  @Published private(set) var profileGeneration = 0
  @Published private(set) var aiWorkspace: AIWorkspace?
  @Published var summary: Summary?
  @Published var page: Page? = .dashboard
  @Published var questTreeSkill: String?
  var questDraftSkill: String?
  var questDraftPrerequisite: String?
  @Published var settingsFrom: Page = .character
  @Published var settingsTab: SettingsTab = .general
  @Published var sheet: Sheet?
  @Published var error: String?
  @Published var preview: ImportPreview?
  @Published var skillEditing = false
  @Published var skillSelection: Set<String> = []
  @Published var confirmSkillDelete = false
  @Published var busy = false
  private var tickPending = false
  private var lastRefresh = Date()
  private var engine: EngineProcess?
  private var timer: Timer?
  private var monitor: Any?
  private struct Operation {
    var command: String
    var values: [String: any Sendable]
    var then: (() -> Void)?
    var result: ((String?, AIPlanResult?) -> Void)?
  }
  private var pending: [Operation] = []
  private var inFlight: Operation?
  private var stopped = false
  private var terminating = false
  init(engine suppliedEngine: EngineProcess? = nil, startMonitoring: Bool = true) {
    presence.onPresence = { [weak self] id, present, time in
      self?.send("presence", ["id": id, "present": present, "observed_at_ms": time])
    }
    focusReporter.onReport = { [weak self] bundle, host in
      self?.sendFocus(bundle, host)
    }
    focusReporter.onActivate = { [weak self] in self?.reportFocus() }
    if let suppliedEngine {
      engine = suppliedEngine
      send("load")
    } else {
      // Launch Services may construct scene state before the AppKit run loop is ready.
      // Defer subprocess setup and errors until the observable store is installed in the window.
      DispatchQueue.main.async { [weak self] in self?.launchEngine() }
    }
    guard startMonitoring else { return }
    focusReporter.start()
    let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.tick() }
    }
    timer.tolerance = 0.1
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    // The headless test process is not an app bundle. Installing the monitor there
    // lets assumeIsolated trap with SIGTRAP when AppKit delivers a stray event.
    guard Bundle.main.bundleURL.pathExtension == "app" else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      let handled = MainActor.assumeIsolated { self?.handleShortcut(event) == true }
      return handled ? nil : event
    }
  }
  private func launchEngine() {
    guard !stopped, engine == nil else { return }
    do {
      engine = try EngineProcess()
      send("load")
    } catch { self.error = error.localizedDescription }
  }
  func send(_ command: String, _ values: [String: any Sendable] = [:], then: (() -> Void)? = nil) {
    enqueue(command, values, then: then, result: nil)
  }
  private func enqueue(_ command: String, _ values: [String: any Sendable], then: (() -> Void)? = nil, result: ((String?, AIPlanResult?) -> Void)?) {
    guard !stopped, !terminating || command != "apply_ai_quest_plan", engine != nil else { result?(L("The local engine is unavailable."), nil); return }
    if command == "pause", inFlight?.command == "pause" || pending.contains(where: { $0.command == "pause" }) { return }
    var values = values
    if command == "notes", values["id"] == nil, let activeID = state?.active?.id {
      values["id"] = activeID
    }
    let operation = Operation(command: command, values: values, then: then, result: result)
    // Preserve ordering across user actions, but never retain every intermediate keystroke.
    if command == "presence", let index = pending.lastIndex(where: { $0.command == "presence" }) {
      pending[index] = operation
    } else if command == "focus", let index = pending.lastIndex(where: { $0.command == "focus" }) {
      pending[index] = operation
    } else if command == "notes", pending.last?.command == "notes", pending.last?.then == nil, then == nil,
      pending.last?.values["id"] as? String == values["id"] as? String
    {
      pending[pending.count - 1] = operation
    } else {
      guard pending.count < 256 else {
        if command == "tick" { tickPending = false }
        error = L("The local engine is busy. Wait for the current action to finish.")
        result?(error, nil)
        return
      }
      pending.append(operation)
    }
    refreshBusy()
    runNext()
  }
  private func refreshBusy() {
    let quiet = ["tick", "notes", "cancel_import", "presence", "focus", "validate_ai_quest_plan", "ai_quest_receipt"]
    let next = inFlight.map { !quiet.contains($0.command) } == true
      || pending.contains { !quiet.contains($0.command) }
    if busy != next { busy = next }
  }
  private func runNext() {
    guard !stopped, inFlight == nil, !pending.isEmpty, let engine else { return }
    let operation = pending.removeFirst()
    inFlight = operation
    var payload = operation.values
    payload["command"] = operation.command
    if ["tick", "notes"].contains(operation.command) { payload["compact"] = true }
    engine.send(payload) { [weak self] result in
      guard let self, !self.stopped else { return }
      // Release the completed callback before invoking it or dispatching more work.
      self.inFlight = nil
      if operation.command == "tick" { self.tickPending = false }
      self.refreshBusy()
      switch result {
      case .failure(let error):
        self.presence.end()
        self.engineUnavailable = true
        let abandoned = self.pending
        self.pending.removeAll()
        self.tickPending = false
        self.refreshBusy()
        self.error = error.localizedDescription
        operation.result?(error.localizedDescription, nil)
        for item in abandoned { item.result?(error.localizedDescription, nil) }
      case .success(let response):
        if response.ok {
          if self.engineUnavailable && (response.state != nil || response.timer != nil) {
            self.engineUnavailable = false
          }
          let previous = self.state?.active
          let completionID = operation.command == "complete" ? operation.values["id"] as? String : nil
          let newSessionID = completionID.flatMap { id in
            self.state?.sessions.contains(where: { $0.id == id }) == false &&
              response.state?.sessions.contains(where: { $0.id == id }) == true ? id : nil
          }
          if var state = response.state {
            if let timer = response.timer { state.active = timer.active }
            self.sessionTime.update(state.active?.elapsed_seconds ?? 0)
            self.stateSnapshot = state
          } else if let timer = response.timer {
            self.applyTimer(timer.active)
          }
          if let workspace = response.ai_workspace, self.aiWorkspace != workspace { self.aiWorkspace = workspace }
          if operation.command == "confirm_import" { self.profileGeneration += 1 }
          if let summary = response.summary { self.summary = summary }
          self.updateMotion(after: operation.command, previous: previous, savedID: newSessionID)
          if !self.terminating { self.presence.sync(active: self.state?.active) }
          if ["start", "pause", "update_skill", "update_quest"].contains(operation.command) {
            self.reportFocus()
          }
          if let preview = response.extra?.preview { self.preview = preview }
          operation.then?()
          operation.result?(nil, response.extra?.ai_result)
        } else {
          if operation.command == "tick" { self.engineUnavailable = true }
          if operation.command == "presence" { self.presence.end() }
          if operation.command == "start" {
            self.presence.end()
            if case .startSession = self.sheet { self.presence.beginPreparation() }
          }
          self.error = response.error ?? "Не удалось сохранить изменения"
          operation.result?(self.error, nil)
          if operation.command == "routine_check" { self.send("load") }
        }
      }
      self.runNext()
    }
  }
  private func applyTimer(_ active: ActiveSession?) {
    guard stateSnapshot != nil else { return }
    var comparable = active
    if comparable != nil { comparable?.elapsed_seconds = stateSnapshot?.active?.elapsed_seconds ?? 0 }
    sessionTime.update(active?.elapsed_seconds ?? 0)
    if comparable != stateSnapshot?.active {
      stateSnapshot?.active = active
    }
  }

  private func updateMotion(after command: String, previous: ActiveSession?, savedID: String?) {
    let active = state?.active
    let plan = active.flatMap { state?.quest($0.quest_id) }.map { Double($0.estimate_minutes) * 60 } ?? 0
    if let cue = sessionEvents.confirm(command, previous: previous, active: active,
      plan: plan, savedID: savedID, now: ProcessInfo.processInfo.systemUptime) {
      motionCue = cue
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
        if self?.motionCue == cue { self?.motionCue = nil }
      }
    } else if motionCue != nil && (command == "load" || command == "confirm_import") {
      motionCue = nil
    }
  }

  func latestNotes(for active: ActiveSession) -> String {
    func matches(_ operation: Operation) -> Bool {
      operation.command == "notes" && operation.values["id"] as? String == active.id
    }
    let latest = pending.last(where: matches) ?? inFlight.flatMap { matches($0) ? $0 : nil }
    return latest?.values["text"] as? String ?? active.notes
  }

  private func tick() {
    guard state != nil, !tickPending, error == nil else { return }
    guard state?.active?.running == true || Date().timeIntervalSince(lastRefresh) >= 30 else {
      return
    }
    lastRefresh = Date()
    tickPending = true
    if state?.active?.running == true { reportFocus() }
    send("tick")
  }
  private func reportFocus() {
    guard let active = state?.active, active.running,
      let quest = state?.quest(active.quest_id),
      let skill = state?.skills.first(where: { $0.id == quest.skill_id }),
      skill.restrictsFocus
    else { return }
    focusReporter.sample(readSite: !skill.focusSites.isEmpty, skipSiteFor: skill.focusApps)
  }
  private func sendFocus(_ bundle: String, _ site: FocusSiteObservation) {
    var values: [String: any Sendable] = ["bundle_id": bundle]
    switch site {
    case .observed(let host?): values["host"] = host
    case .observed(nil): break
    case .unavailable: values["site_unavailable"] = true
    }
    send("focus", values)
  }
  func prepareToTerminate(_ completion: @escaping () -> Void) {
    terminating = true
    timer?.invalidate()
    // Save the latest coalesced draft before EOF; never keep termination waiting indefinitely.
    let notes = pending.last { $0.command == "notes" }
    presence.end()
    pending.removeAll()
    if let active = state?.active, active.isStrict {
      send("presence", ["id": active.id, "present": false, "observed_at_ms": UInt64(max(0, Date().timeIntervalSince1970 * 1000))])
    }
    var finished = false
    let finish = { [weak self] in
      guard !finished else { return }
      finished = true
      self?.shutdown()
      completion()
    }
    if let notes {
      send("notes", notes.values, then: finish)
    } else if inFlight != nil {
      send("tick", then: finish)
    } else {
      finish()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { finish() }
  }
  func shutdown() {
    guard !stopped else { return }
    stopped = true
    presence.end()
    presence.onPresence = nil
    focusReporter.onReport = nil
    focusReporter.onActivate = nil
    focusReporter.stop()
    timer?.invalidate()
    timer = nil
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    pending.removeAll()
    inFlight = nil
    tickPending = false
    busy = false
    engine?.shutdown()
  }
  isolated deinit {
    timer?.invalidate()
    if let monitor { NSEvent.removeMonitor(monitor) }
    engine?.shutdown()
  }
  func startSession(_ id: String) {
    guard canStart, !busy, let quest = state?.quest(id), available(quest) else { return }
    if strictLogging {
      sheet = .startSession(id)
    } else {
      send("start", ["id": id, "strict": false])
    }
  }
  func confirmSessionStart(_ id: String, useCamera: Bool) {
    guard canStart, !busy, let quest = state?.quest(id), available(quest) else { return }
    if useCamera {
      guard presence.commitPreparation() else { return }
    } else { presence.end() }
    send("start", ["id": id, "strict": useCamera]) { [weak self] in self?.sheet = nil }
  }
  func cancelImport() {
    preview = nil
    // AppKit may dismiss the confirmation before invoking its Replace action.
    DispatchQueue.main.async { [weak self] in
      guard let self, self.preview == nil else { return }
      let importing = ["confirm_import", "preview_import"]
      guard !importing.contains(self.inFlight?.command ?? ""),
        !self.pending.contains(where: { importing.contains($0.command) })
      else { return }
      self.send("cancel_import")
    }
  }
  func navigate(_ page: Page) {
    self.page = page
    if page != .skillTree && page != .settings { questTreeSkill = nil }
    if page != .skills { endSkillEditing() }
  }
  func openQuestTree(_ skillID: String) {
    endSkillEditing()
    questTreeSkill = skillID
    page = .skillTree
  }
  func newQuest(skillID: String? = nil, prerequisiteID: String? = nil) {
    questDraftSkill = skillID ?? (page == .skillTree ? questTreeSkill : nil)
    questDraftPrerequisite = prerequisiteID
    sheet = .quest
  }
  func applyAIQuestPlan(_ plan: AIPendingPlan) async throws -> AIPlanResult {
    guard !busy, !engineUnavailable, !terminating else {
      throw AIProblem("The local engine is busy. Wait for the current action to finish.")
    }
    guard let result = try await requestAI("apply_ai_quest_plan", [
      "scope": plan.workspace.scope.uuidString, "revision": plan.workspace.revision,
      "operation_id": plan.id.uuidString, "plan": EngineJSONValue(value: plan.enginePlan)
    ]) else { throw AIProblem("Invalid AI operation result.") }
    return result
  }

  func validateAIQuestPlan(_ plan: AIPendingPlan) async throws {
    _ = try await requestAI("validate_ai_quest_plan", [
      "scope": plan.workspace.scope.uuidString, "revision": plan.workspace.revision, "plan": EngineJSONValue(value: plan.enginePlan)
    ])
  }

  func aiReceipt(for plan: AIPendingPlan) async throws -> AIPlanResult? {
    try await requestAI("ai_quest_receipt", ["scope": plan.workspace.scope.uuidString, "operation_id": plan.id.uuidString])
  }

  private func requestAI(_ command: String, _ values: [String: any Sendable]) async throws -> AIPlanResult? {
    try await withCheckedThrowingContinuation { continuation in
      enqueue(command, values) { failure, result in
        if let failure { continuation.resume(throwing: AIProblem(failure)) }
        else { continuation.resume(returning: result) }
      }
    }
  }

  func saveQuest(
    id: String? = nil, title: String, outcome: String, skillID: String, kind: String,
    priority: Int, minutes: Int, sessions: Int, difficulty: Double, bonus: Int,
    deadline: String?, dependencies: [String], steps: [[String: any Sendable]], preservedBonus: UInt64? = nil,
    then: (() -> Void)? = nil
  ) {
    var values: [String: any Sendable] = [
      "title": title, "outcome": outcome, "skill_id": skillID, "kind": kind, "priority": priority,
      "minutes": minutes, "planned_sessions": sessions, "difficulty": difficulty,
      "bonus": kind == "Project" ? bonus : 0,
      "deadline": deadline.map { $0 as any Sendable } ?? NSNull(),
      "dependencies": dependencies, "steps": steps,
    ]
    if let id {
      values["id"] = id
      if kind == "Project", let preservedBonus { values["bonus_milli"] = preservedBonus }
    }
    send(id == nil ? "create_quest" : "update_quest", values, then: then)
  }
  func replaceQuestSteps(_ quest: Quest, steps: [QuestStep], then: (() -> Void)? = nil) {
    replaceQuestDetails(quest, dependencies: quest.dependencies, steps: steps, then: then)
  }
  func replaceQuestDependencies(_ quest: Quest, dependencies: [String], then: (() -> Void)? = nil) {
    replaceQuestDetails(quest, dependencies: dependencies, steps: quest.questSteps, then: then)
  }
  private func replaceQuestDetails(
    _ quest: Quest, dependencies: [String], steps: [QuestStep], then: (() -> Void)?
  ) {
    saveQuest(
      id: quest.id, title: quest.title, outcome: quest.outcome, skillID: quest.skill_id,
      kind: quest.kind, priority: quest.priority, minutes: quest.estimate_minutes,
      sessions: quest.sessionTarget, difficulty: quest.difficulty,
      bonus: Int(quest.bonus_milli / 1000), deadline: quest.deadline, dependencies: dependencies,
      steps: steps.map { ["id": $0.id, "title": $0.title, "done": $0.done] },
      preservedBonus: quest.bonus_milli, then: then
    )
  }
  func openSettings() {
    if page != .settings { settingsFrom = page ?? .character }
    page = .settings
  }
  func closeSettings() {
    page = settingsFrom == .settings ? .character : settingsFrom
  }
  func endSkillEditing() {
    skillEditing = false
    skillSelection = []
    confirmSkillDelete = false
  }
  func deleteSelectedSkills() {
    let ids = Array(skillSelection)
    guard !ids.isEmpty else { return }
    deleteSkills(ids[...])
  }
  private func deleteSkills(_ remaining: ArraySlice<String>) {
    guard let id = remaining.first else {
      endSkillEditing()
      return
    }
    send("delete_skill", ["id": id]) { [weak self] in
      self?.deleteSkills(remaining.dropFirst())
    }
  }
  func finish(_ quest: Quest? = nil) {
    if let active = state?.active {
      let show = { [weak self] in
        guard let self, let current = self.state?.active, current.id == active.id else { return }
        self.sheet = .finish(
          current.id, current.quest_id, current.elapsed_seconds, current.notes)
      }
      if active.running { send("pause", then: show) } else { show() }
    } else if let quest {
      sheet = .finish(UUID().uuidString.lowercased(), quest.id, quest.estimate_minutes * 60, "")
    }
  }
  func export(csv: Bool) {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [csv ? .commaSeparatedText : .json]
    panel.nameFieldStringValue = csv ? "ASCEND.csv" : "ASCEND.json"
    if panel.runModal() == .OK, let url = panel.url {
      send("export", ["path": url.path, "csv": csv])
    }
  }
  func importFile() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json, .commaSeparatedText]
    panel.allowsMultipleSelection = false
    if panel.runModal() == .OK, let url = panel.url { send("preview_import", ["path": url.path]) }
  }
  var canStart: Bool { state?.active == nil }
  var strictLogging: Bool { state?.settings.strict_mode == true }
  func available(_ quest: Quest) -> Bool {
    guard let state, let summary else { return false }
    return !quest.closed && summary.unlocked_quests.contains(quest.id)
      && !(quest.kind == "Habit"
        && state.sessions.contains { $0.quest_id == quest.id && $0.day == summary.today })
  }
  private func handleShortcut(_ event: NSEvent) -> Bool {
    guard UserDefaults.standard.object(forKey: "shortcutsEnabled") as? Bool ?? true else {
      return false
    }
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    guard modifiers == .command else { return false }
    switch event.keyCode {
    case 18: navigate(.dashboard)
    case 19: navigate(.skills)
    case 20: navigate(.quests)
    case 21: navigate(.balance)
    case 45: newQuest()
    case 38: navigate(.journal)
    case 1:
      guard sheet != nil else { return false }
      NotificationCenter.default.post(name: .ascendSave, object: nil)
    case 36:
      guard state?.active != nil, sheet == nil else { return false }
      if !busy && !event.isARepeat { send("pause") }
    default: return false
    }
    return true
  }
}
