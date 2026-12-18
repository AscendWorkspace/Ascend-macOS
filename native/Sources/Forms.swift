import AppKit
import SwiftUI

extension Notification.Name { static let ascendSave = Notification.Name("dev.ascend.save") }

// Views may remain mounted briefly during the dismissal transition. Bind their
// keyboard actions to their own presentation, never to a subsequently opened form.
private struct SheetPresentationKey: EnvironmentKey {
  static let defaultValue: Int? = nil
}
extension EnvironmentValues {
  var sheetPresentation: Int? {
    get { self[SheetPresentationKey.self] }
    set { self[SheetPresentationKey.self] = newValue }
  }
}

struct SheetView: View {
  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  let sheet: Sheet
  let viewportHeight: CGFloat
  var body: some View {
    let _ = locale
    Group {
      switch sheet {
      case .quest: QuestForm(viewportHeight: viewportHeight)
      case .editQuest(let id): QuestForm(viewportHeight: viewportHeight, questID: id)
      case .startSession(let id): SessionStartView(questID: id)
      case .skill: SkillForm(viewportHeight: viewportHeight)
      case .editSkill(let id): SkillForm(viewportHeight: viewportHeight, skillID: id)
      case .target: TargetForm()
      case .mastery(let id):
        TextEntryForm(
          title: "Verify mastery", label: "Outcome", command: "verify", id: id)
      case .journal: JournalEntryForm(entryID: nil, viewportHeight: viewportHeight)
      case .editJournal(let id): JournalEntryForm(entryID: id, viewportHeight: viewportHeight)
      case .finish(let id, let quest, let seconds, let notes):
        FinishForm(id: id, quest: quest, seconds: seconds, notes: notes, viewportHeight: viewportHeight)
      case .plan: PlanForm()
      case .excuse(let id): ExcuseForm(id: id)
      case .checkin: CheckInForm(viewportHeight: viewportHeight)
      case .milestones:
        if let state = store.state {
          MilestonesSheet(state: state)
        }
      }
    }
    .alert(
      L("Unable to save"),
      isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })
    ) {
      Button(L("OK")) { store.error = nil }
    } message: {
      Text(englishText(store.error ?? ""))
    }
  }
}

struct SheetShell<Content: View>: View {
  @Environment(\.sheetPresentation) private var presentation
  @Environment(\.colorScheme) private var scheme
  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  let title: String
  var actionTitle = "Save"
  var valid = true
  var height: CGFloat = 320
  let save: () -> Void
  @ViewBuilder let content: () -> Content
  var body: some View {
    let _ = locale
    VStack(alignment: .leading, spacing: 0) {
      WorkspaceDialogHeader(
        title: LocalizedStringKey(title), actionTitle: LocalizedStringKey(actionTitle),
        confirmDisabled: !valid || store.busy, confirm: save
      )
      .padding(.horizontal, 22).padding(.vertical, 16)
      RowDivider()
      WorkspaceDialogBody(maxHeight: height) {
        WorkspaceFormSection {
          content()
        }
        .toggleStyle(TrailingSwitchStyle()).controlSize(.large)
      }
      .environment(\.workspaceSubmit, submit)
      .onSubmit(submit)
    }
    .frame(width: 530)
    .background { if scheme == .light { AppChrome.canvas(scheme: scheme) } }
    .onExitCommand {
      if presentation == store.sheetGeneration { store.sheet = nil }
    }
    .onReceive(NotificationCenter.default.publisher(for: .ascendSave)) { _ in
      submit()
    }
  }

  private func submit() {
    if presentation == store.sheetGeneration && store.sheet != nil && valid && !store.busy { save() }
  }
}

struct DurationInput: View {
  let title: LocalizedStringKey
  @Binding private var minutes: Int

  init(title: LocalizedStringKey, minutes: Binding<Double>) {
    self.title = title
    _minutes = Binding(
      get: { Int(exactly: minutes.wrappedValue.rounded(.towardZero)) ?? 0 },
      set: { minutes.wrappedValue = Double($0) }
    )
  }

  init(title: LocalizedStringKey, minutes: Binding<Int>) {
    self.title = title
    _minutes = minutes
  }

  var body: some View {
    LabeledContent(title) { workspaceFields }
  }

  var workspaceFields: some View {
    WorkspaceTimeInput(title: title, minutes: $minutes)
  }
}

private struct StepTextField: View {
  let prompt: LocalizedStringKey
  @Binding var text: String
  var active = false
  var onSubmit: () -> Void = {}
  var body: some View {
    TextField(prompt, text: $text)
      .textFieldStyle(.plain)
      .font(.system(size: 13))
      .padding(.horizontal, 10)
      .frame(height: 34)
      .frame(maxWidth: .infinity, alignment: .leading)
      .modifier(WorkspaceInputChrome(active: active))
      .onSubmit(onSubmit)
      .submitScope()
  }
}

private struct DraftStep: Identifiable, Equatable {
  var id = UUID().uuidString
  var title = ""
  var done = false
}

struct QuestForm: View {
  let viewportHeight: CGFloat
  var questID: String? = nil
  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  @State private var title = ""
  @State private var outcome = ""
  @State private var skill = ""
  @State private var kind = "Daily"
  @State private var minutes = 25
  @State private var sessions = 1
  @State private var steps: [DraftStep] = []
  @FocusState private var focusedStep: String?
  @State private var limitedHabit = false
  private var sessionMinimum: Int { 1 }
  private var sessionMaximum: Int { kind == "Habit" ? 365 : 10000 }
  @State private var priority = 2
  @State private var difficulty = 1.0
  @State private var bonus = 0
  @State private var originalBonus: UInt64?
  @State private var deadline = Date()
  @State private var hasDeadline = false
  @State private var dependencies: Set<String> = []
  @State private var dependencyPickerPresented = false
  @State private var loaded = false
  @State private var advanced = false
  @State private var keepLoadedSessions = false
  var body: some View {
    let _ = locale
    WorkspaceDialog(
      title: questID == nil ? "New quest" : "Edit quest",
      subtitle: questID.flatMap { store.state?.quest($0)?.title },
      symbol: "checklist",
      actionTitle: questID == nil ? "Create" : "Save",
      valid: !title.trimmingCharacters(in: .whitespaces).isEmpty && !skill.isEmpty
        && (1...1440).contains(minutes)
        && (sessionMinimum...sessionMaximum).contains(sessions) && !hasLongStep,
      viewportHeight: viewportHeight, save: save
    ) {
      WorkspaceFormSection {
        WorkspaceTextField(title: "Title", text: $title, initiallyFocused: true)
        WorkspaceTextField(title: "Outcome", text: $outcome)
      }
      WorkspaceFormSection {
        HStack(spacing: 8) {
          Text("Steps").font(.system(size: 16, weight: .medium)).accessibilityAddTraits(.isHeader)
          Spacer(minLength: 0)
          Button(action: appendStep) {
            Label("Add a step", systemImage: "plus").modifier(WorkspaceActionLabel())
          }
          .buttonStyle(DashboardOutlineButton()).pointingHandCursor()
          .modifier(FormCreateShortcut())
          .disabled(steps.count >= 24)
        }
        ForEach($steps) { $step in
          let number = (steps.firstIndex { $0.id == step.id } ?? 0) + 1
          HStack(spacing: 8) {
            Toggle(L("Step %d completed", number), isOn: $step.done)
              .toggleStyle(.checkbox).labelsHidden()
            StepTextField(prompt: "Step", text: $step.title, active: focusedStep == step.id) { appendStep() }
              .focused($focusedStep, equals: step.id)
            WorkspaceRemoveButton(title: Text("Remove step")) {
              let id = step.id
              steps.removeAll { $0.id == id }
            }
          }
        }
        if hasLongStep {
          Text("Step must be at most 120 characters.").font(.system(size: 12))
            .foregroundStyle(AppStyle.amber)
        }
      }
      WorkspaceFormSection(title: "Plan") {
        if skillLocked {
          WorkspaceRow(title: "Skill", symbol: "circle.hexagongrid") {
            HStack(spacing: 6) {
              Text(verbatim: selectedSkillTitle).font(.system(size: 13))
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
              HintButton(text: "Saved sessions keep this skill.")
            }
          }
        } else {
          WorkspaceRow(title: "Skill", symbol: "circle.hexagongrid") {
            WorkspacePicker(
              title: "Skill", selection: $skill,
              choices: (store.state?.activeSkills ?? []).map { WorkspaceChoice($0.id, Text(verbatim: $0.displayTitle)) })
          }
        }
        RowDivider()
        WorkspaceRow(title: "How it repeats", symbol: "repeat") {
          WorkspacePicker(title: "How it repeats", selection: $kind, choices: QuestRepeatMode.allCases.map {
            WorkspaceChoice($0.rawValue, Text(verbatim: L($0.label)))
          })
        }
        Text(kindHint).font(.system(size: 12)).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        dependencyRow
        RowDivider()
        WorkspaceRow(title: "Time per session", symbol: "clock") {
          DurationInput(title: "Time per session", minutes: $minutes).workspaceFields
        }
        if kind == "Habit" {
          Toggle(isOn: Binding(get: { limitedHabit }, set: { enabled in
            limitedHabit = enabled; sessions = 1
          })) {
            WorkspaceFormLabel(title: "Limit duration", symbol: "calendar")
          }.toggleStyle(TrailingSwitchStyle()).frame(minHeight: 32)
          if limitedHabit {
            PlannedSessionInput(title: "Duration in days", value: $sessions, minimum: 1, maximum: sessionMaximum)
          } else {
            WorkspaceRow(title: "Duration in days", symbol: "calendar") {
              Text("∞").font(.system(size: 17, weight: .medium)).frame(width: 100, height: 32)
                .modifier(WorkspaceInputChrome()).accessibilityLabel("Unlimited")
            }
          }
        } else {
          PlannedSessionInput(title: "Planned sessions", value: $sessions, minimum: sessionMinimum, maximum: sessionMaximum)
        }
        WorkspaceRow(title: "Priority", symbol: "flag") {
          WorkspacePicker(title: "Priority", selection: $priority, choices: [
            WorkspaceChoice(1, Text("Low")), WorkspaceChoice(2, Text("Normal")), WorkspaceChoice(3, Text("High")),
          ], fallback: Text("Normal"))
        }
      }
      WorkspaceFormSection {
        Button {
          advanced.toggle()
        } label: {
          HStack(spacing: 8) {
            Text("Advanced options").font(.system(size: 16, weight: .medium))
            Spacer(minLength: 0)
            Image(systemName: advanced ? "chevron.down" : "chevron.right")
              .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
              .accessibilityHidden(true)
          }
          .frame(minHeight: 24)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(advanced ? Text("Expanded") : Text("Collapsed")).pointingHandCursor()
        if advanced {
          RowDivider()
          WorkspaceRow(title: "Difficulty", symbol: "gauge.with.dots.needle.67percent") {
            WorkspacePicker(title: "Difficulty", selection: $difficulty, choices: [
              WorkspaceChoice(0.5, Text("Easy")), WorkspaceChoice(1, Text("Standard")),
              WorkspaceChoice(1.5, Text("Hard")), WorkspaceChoice(2, Text("Demanding")),
            ], fallback: Text("Standard"))
          }
          if kind == "Project" {
            HStack(spacing: 6) {
              WorkspaceFormLabel(title: "Bonus XP", symbol: "bolt")
              HintButton(
                text: "Paid when every planned session is done, and never more than the practice XP earned on this milestone."
              )
              Spacer(minLength: 0)
              TextField("Bonus XP", value: $bonus, format: .number)
                .labelsHidden().textFieldStyle(.plain).multilineTextAlignment(.trailing)
                .font(.system(size: 13).monospacedDigit())
                .padding(.horizontal, 10).frame(width: 74, height: 32)
                .modifier(WorkspaceInputChrome())
            }
          }
          Toggle(isOn: $hasDeadline) {
            WorkspaceFormLabel(title: "Due date", symbol: "calendar")
          }
          .toggleStyle(TrailingSwitchStyle()).frame(minHeight: 32)
          if hasDeadline {
            WorkspaceRow(title: "Date") {
              WorkspaceDatePicker(title: "Date", selection: $deadline)
            }
          }
        }
      }
    }
    .onAppear(perform: load)
    .onChange(of: skill) { id in
      if store.state?.skills.first(where: { $0.id == id })?.domain == "Recovery" { kind = "Habit" }
    }
    .onChange(of: kind) { value in
      if keepLoadedSessions {
        keepLoadedSessions = false
        return
      }
      if value == "Habit" { limitedHabit = false; sessions = 1 }
      else { limitedHabit = false; sessions = min(10000, max(1, sessions)) }
    }
  }
  private func appendStep() {
    guard steps.count < 24 else { return }
    let step = DraftStep()
    steps.append(step)
    focusedStep = step.id
  }
  private var hasLongStep: Bool {
    steps.contains { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count > 120 }
  }
  private var skillLocked: Bool {
    guard let questID else { return false }
    return store.state?.sessions.contains { $0.quest_id == questID } == true
  }
  private func load() {
    guard !loaded else { return }
    loaded = true
    if let questID, let quest = store.state?.quests.first(where: { $0.id == questID }) {
      title = quest.title
      outcome = quest.outcome
      skill = quest.skill_id
      limitedHabit = quest.kind == "Habit" && quest.habitDuration > 0
      sessions = quest.kind == "Habit" ? max(1, quest.habitDuration) : max(1, quest.sessionTarget)
      if quest.kind != kind { keepLoadedSessions = true }
      kind = quest.kind
      minutes = quest.estimate_minutes
      priority = quest.priority
      difficulty = quest.difficulty
      bonus = Int(quest.bonus_milli / 1000)
      originalBonus = quest.bonus_milli
      dependencies = Set(quest.dependencies)
      steps = quest.questSteps.map { DraftStep(id: $0.id, title: $0.title, done: $0.done) }
      if let raw = quest.deadline {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        if let date = formatter.date(from: raw) {
          deadline = date
          hasDeadline = true
        }
      }
      advanced = hasDeadline || quest.difficulty != 1 || quest.bonus_milli > 0
      return
    }
    skill =
      store.questDraftSkill.flatMap { id in
        store.state?.activeSkills.contains(where: { $0.id == id }) == true ? id : nil
      }
      ?? store.state?.activeSkills.first?.id ?? ""
    dependencies = Set([store.questDraftPrerequisite].compactMap { $0 })
    store.questDraftSkill = nil
    store.questDraftPrerequisite = nil
  }
  private var selectedSkillTitle: String {
    store.state?.skills.first { $0.id == skill }?.displayTitle ?? L("None")
  }
  private var kindHint: LocalizedStringKey {
    switch kind {
    case "Project": "A larger goal. Bonus XP, if you set any, arrives when every session is done."
    case "Habit": "Start it once today. Tomorrow it is ready again."
    default: "Each start counts as one session toward the plan."
    }
  }
  private var dependencyLabel: Text {
    let names = (store.state?.quests ?? []).filter { dependencies.contains($0.id) }.map(\.title)
    return dependencies.isEmpty ? Text("None") : Text(verbatim: names.joined(separator: ", "))
  }
  private func dependencyBinding(_ id: String) -> Binding<Bool> {
    Binding(get: { dependencies.contains(id) }, set: { selected in
      if selected { dependencies.insert(id) } else { dependencies.remove(id) }
    })
  }
  private func dependencyQuests(sameSkill: Bool) -> [Quest] {
    (store.state?.quests ?? []).filter {
      $0.id != questID && ($0.skill_id == skill) == sameSkill
    }
  }
  private var dependencyRow: some View {
    WorkspaceRow(title: "Depends on", symbol: "arrow.turn.down.right") {
      Button { dependencyPickerPresented = true } label: {
        WorkspaceMenuLabel(value: dependencyLabel)
      }
      .buttonStyle(DashboardOutlineButton())
      .accessibilityLabel("Depends on")
      .accessibilityValue(dependencyLabel)
      .help(dependencyLabel).pointingHandCursor()
      .workspacePopover(isPresented: $dependencyPickerPresented) {
        let same = dependencyQuests(sameSkill: true)
        let other = dependencyQuests(sameSkill: false)
        WorkspaceSelectionPanel(
          title: "Depends on", emptyMessage: "No other quests yet",
          rowCount: same.count + other.count,
          groupCount: [same, other].filter { !$0.isEmpty }.count,
          selectionIsEmpty: dependencies.isEmpty,
          clear: { dependencies.removeAll() }, finish: { dependencyPickerPresented = false }
        ) {
          dependencyGroup("This skill", quests: same, showSkill: false)
          dependencyGroup("Other skills", quests: other, showSkill: true)
        }
      }
    }
  }
  @ViewBuilder private func dependencyGroup(
    _ title: LocalizedStringKey, quests: [Quest], showSkill: Bool
  ) -> some View {
    if !quests.isEmpty {
      Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
        .padding(.vertical, 3).accessibilityAddTraits(.isHeader)
      ForEach(quests) { quest in
        WorkspaceSelectionRow(
          title: showSkill ? "\(quest.title) · \(store.state?.skill(quest.skill_id) ?? "")" : quest.title,
          selected: dependencyBinding(quest.id))
      }
    }
  }
  private func save() {
    let presentation = store.sheetGeneration
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    let payload: [[String: any Sendable]] = steps.compactMap { step in
      let name = step.title.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty else { return nil }
      return ["id": step.id, "title": name, "done": step.done]
    }
    store.saveQuest(
      id: questID, title: title, outcome: outcome, skillID: skill, kind: kind, priority: priority,
      minutes: minutes, sessions: kind == "Habit" && !limitedHabit ? 0 : sessions, difficulty: difficulty, bonus: bonus,
      deadline: hasDeadline ? formatter.string(from: deadline) : nil,
      dependencies: dependencies.sorted(), steps: payload,
      preservedBonus: originalBonus.flatMap { Int($0 / 1000) == bonus ? $0 : nil }
    ) { store.dismissSheet(ifGeneration: presentation) }
  }
}

struct QuestDependenciesButton: View {
  @EnvironmentObject private var store: Store
  let quest: Quest
  var dashboardStyle = false
  @State private var presented = false
  @State private var selected: Set<String> = []
  private var candidates: [Quest] { (store.state?.quests ?? []).filter { $0.id != quest.id } }

  private var trigger: some View {
    Button {
      selected = Set(quest.dependencies)
      presented = true
    } label: {
      if dashboardStyle {
        Text("Edit dependencies").font(.system(size: 12, weight: .medium))
          .padding(.horizontal, 10).padding(.vertical, 6)
      } else {
        Text("Edit dependencies")
      }
    }.pointingHandCursor()
  }

  var body: some View {
    Group {
      if dashboardStyle { trigger.buttonStyle(DashboardOutlineButton()) }
      else { trigger.buttonStyle(.borderless) }
    }
    .disabled(store.busy)
    .workspacePopover(isPresented: $presented) {
      WorkspaceSelectionPanel(
        title: "Edit dependencies", subtitle: quest.title, emptyMessage: "No other quests yet",
        rowCount: candidates.count, selectionIsEmpty: selected.isEmpty, busy: store.busy,
        actionTitle: "Save", clear: { selected.removeAll() },
        finish: {
          guard let current = store.state?.quest(quest.id) else { return }
          store.replaceQuestDependencies(current, dependencies: selected.sorted()) { presented = false }
        }
      ) {
        ForEach(candidates) { parent in
          WorkspaceSelectionRow(title: parent.title, selected: Binding(
            get: { selected.contains(parent.id) },
            set: { checked in
              if checked { selected.insert(parent.id) } else { selected.remove(parent.id) }
            }))
        }
      }
    }
  }
}

struct QuestStepsEditor: View {
  @EnvironmentObject private var store: Store
  let quest: Quest
  var showsHeading = true
  @State private var steps: [QuestStep] = []
  @State private var draft = ""
  @FocusState private var stepInputFocused: Bool
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if showsHeading {
        Text("Steps").font(.system(size: 13, weight: .semibold))
      }
      ForEach(steps) { step in
        HStack(spacing: 8) {
          Toggle(
            isOn: Binding(
              get: { step.done },
              set: { done in
                guard let index = steps.firstIndex(where: { $0.id == step.id }) else { return }
                var next = steps
                next[index].done = done
                commit(next)
              })
          ) {
            Text(verbatim: step.title)
              .font(.system(size: 13))
              .strikethrough(step.done, color: .secondary)
              .foregroundStyle(step.done ? Color.secondary : Color.primary)
          }
          .toggleStyle(.checkbox)
          .disabled(store.busy)
          Spacer(minLength: 8)
          WorkspaceRemoveButton(title: Text("Remove step")) {
            commit(steps.filter { $0.id != step.id })
          }
          .disabled(store.busy)
        }
      }
      HStack(spacing: 8) {
        StepTextField(prompt: "Add a step", text: $draft, active: stepInputFocused, onSubmit: add)
          .focused($stepInputFocused)
          .disabled(store.busy || steps.count >= 24)
        Button(action: add) {
          Image(systemName: "plus").font(.system(size: 13, weight: .medium))
            .frame(width: 32, height: 32)
        }
        .buttonStyle(DashboardOutlineButton())
        .help("Add a step").pointingHandCursor()
        .disabled(
          store.busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || steps.count >= 24)
      }
    }
    .onAppear { steps = quest.questSteps }
    .onChange(of: quest.questSteps) { steps = $0 }
    .onChange(of: store.error) { if $0 != nil { steps = quest.questSteps } }
  }
  private func add() {
    let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, steps.count < 24, !store.busy else { return }
    if title.unicodeScalars.count > 120 {
      store.error = L("Step must be at most 120 characters.")
      return
    }
    var next = steps
    next.append(QuestStep(id: UUID().uuidString.lowercased(), title: title, done: false))
    let submitted = draft
    commit(next) { if draft == submitted { draft = "" } }
  }
  private func commit(_ next: [QuestStep], then: (() -> Void)? = nil) {
    guard !store.busy else { return }
    store.error = nil
    store.replaceQuestSteps(quest, steps: next, then: then)
  }
}

private struct PlannedSessionInput: View {
  var title: LocalizedStringKey
  @Binding var value: Int
  var minimum: Int
  var maximum: Int
  var body: some View {
    WorkspaceRow(title: title, symbol: "checklist") {
      HStack(spacing: 0) {
        Button {
          value = min(maximum, max(minimum, value - 1))
        } label: {
          Image(systemName: "minus").frame(width: 26, height: 26)
        }.pointingHandCursor().disabled(value <= minimum).accessibilityLabel("Fewer sessions")
        TextField(title, value: $value, format: .number.grouping(.never))
          .labelsHidden().textFieldStyle(.plain).multilineTextAlignment(.center)
          .font(.system(size: 13).monospacedDigit()).frame(width: 48)
        Button {
          value = min(maximum, max(minimum, value + 1))
        } label: {
          Image(systemName: "plus").frame(width: 26, height: 26)
        }.pointingHandCursor().disabled(value >= maximum).accessibilityLabel("More sessions")
      }
      .buttonStyle(.borderless).padding(3)
      .modifier(WorkspaceInputChrome())
    }
  }
}

struct SkillForm: View {
  let viewportHeight: CGFloat

  private enum FocusSection: Hashable {
    case applications, websites
  }

  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  var skillID: String? = nil
  @State private var title = ""
  @State private var domain = "Mind"
  @State private var dependencies: Set<String> = []
  @State private var dependencyPickerPresented = false
  @State private var focusMode = FocusListMode.onlyListed
  @State private var focusSection = FocusSection.applications
  @State private var apps: [String] = []
  @State private var sites: [String] = []
  @State private var site = ""
  @State private var showSiteEditor = false
  @State private var appError = false
  @State private var siteError = false
  private var editing: Skill? { store.state?.skills.first { $0.id == skillID } }
  private var siteDraftIsEmpty: Bool { site.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  var body: some View {
    let _ = locale
    WorkspaceDialog(
      title: skillID == nil ? "New skill" : "Edit skill",
      subtitle: editing?.displayTitle,
      symbol: "point.3.connected.trianglepath.dotted",
      actionTitle: skillID == nil ? "Create" : "Save",
      valid: !title.trimmingCharacters(in: .whitespaces).isEmpty,
      viewportHeight: viewportHeight,
      save: {
        let presentation = store.sheetGeneration
        var prerequisites = dependencies.sorted()
        if let skillID { prerequisites.removeAll { $0 == skillID } }
        let storedTitle = editing.flatMap { title == $0.displayTitle ? $0.title : nil } ?? title
        var values: [String: any Sendable] = [
          "title": storedTitle, "domain": domain,
          "prerequisites": prerequisites,
          "focus_list_mode": focusMode.rawValue,
          focusMode == .exceptListed ? "excluded_apps" : "allowed_apps": apps,
          focusMode == .exceptListed ? "excluded_sites" : "allowed_sites": sites,
        ]
        if let skillID { values["id"] = skillID }
        store.send(skillID == nil ? "create_skill" : "update_skill", values) {
          store.dismissSheet(ifGeneration: presentation)
        }
      }
    ) {
      WorkspaceFormSection {
        WorkspaceTextField(title: "Title", text: $title, initiallyFocused: true)
        RowDivider()
        WorkspaceRow(title: "Category", symbol: "circle.hexagongrid") {
          WorkspacePicker(title: "Category", selection: $domain, choices: [
            WorkspaceChoice("Mind", Text("Learning")), WorkspaceChoice("Body", Text("Physical fitness")),
            WorkspaceChoice("Organization", Text("Organization")), WorkspaceChoice("Social", Text("Social")),
            WorkspaceChoice("Recovery", Text("Recovery")),
          ], fallback: Text(LocalizedStringKey(domain)))
        }
        prerequisitesRow
      }
      WorkspaceFormSection(
        title: "Timer rules",
        hint: "ASCEND always counts. Website rules check the active tab in supported browsers. In exclusion mode the timer waits for that check, which may require macOS Automation permission."
      ) {
        CanvasTabs(
          options: [("Only listed", .onlyListed), ("Everything except listed", .exceptListed)],
          selection: $focusMode, label: "Timer rules")
        if apps.isEmpty && sites.isEmpty {
          Text("An empty list lets the timer run anywhere.")
            .font(.system(size: 12)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        RowDivider()
        HStack(spacing: 12) {
          CanvasTabs(
            options: [("Applications", .applications), ("Websites", .websites)],
            selection: $focusSection, label: "Applications and websites")
            .frame(width: 234)
          Spacer(minLength: 0)
          addFocusEntryButton
        }
        if focusSection == .applications {
          if appError { focusError("This application has no bundle identifier.") }
          ForEach(apps, id: \.self) { bundle in
            focusEntry(FocusList.applicationName(bundle)) { LibraryApplication(bundle: bundle) } remove: {
              apps.removeAll { $0 == bundle }
            }
          }
        } else {
          ForEach(sites, id: \.self) { host in
            focusEntry(host) {
              Label { Text(verbatim: host) } icon: {
                Image(systemName: "globe").foregroundStyle(.secondary)
              }
              .font(.system(size: 13)).lineLimit(1)
            } remove: {
              sites.removeAll { $0 == host }
            }
          }
        }
      }
    }
    .onChange(of: focusSection) { _ in showSiteEditor = false }
    .onChange(of: showSiteEditor) { shown in
      if !shown {
        site = ""
        siteError = false
      }
    }
    .onAppear {
      guard let skill = editing else { return }
      title = skill.displayTitle
      domain = skill.domain
      dependencies = Set(skill.prerequisites)
      focusMode = skill.focusListMode
      apps = skill.focusApps
      sites = skill.focusSites
    }
  }
  private var prerequisitesRow: some View {
    let skills = store.state?.skills ?? []
    let names = skills.filter { dependencies.contains($0.id) }.map(\.displayTitle)
    let candidates = skills.filter { $0.id != skillID }
    let value = names.isEmpty ? Text("None") : Text(verbatim: names.joined(separator: ", "))
    return WorkspaceRow(title: "Prerequisites", symbol: "arrow.turn.down.right") {
      Button { dependencyPickerPresented = true } label: {
        WorkspaceMenuLabel(value: value)
      }
      .buttonStyle(DashboardOutlineButton())
      .accessibilityLabel("Prerequisites")
      .accessibilityValue(value)
      .help(value).pointingHandCursor()
      .workspacePopover(isPresented: $dependencyPickerPresented) {
        WorkspaceSelectionPanel(
          title: "Prerequisites", emptyMessage: "No other skills yet", rowCount: candidates.count,
          selectionIsEmpty: dependencies.isEmpty, clear: { dependencies.removeAll() },
          finish: { dependencyPickerPresented = false }
        ) {
          ForEach(candidates) { item in
            WorkspaceSelectionRow(title: item.displayTitle, selected: Binding(
              get: { dependencies.contains(item.id) },
              set: { selected in
                if selected { dependencies.insert(item.id) } else { dependencies.remove(item.id) }
              }))
          }
        }
      }
    }
  }
  private var addFocusEntryButton: some View {
    Button {
      switch focusSection {
      case .applications:
        addApplication()
      case .websites:
        site = ""
        siteError = false
        showSiteEditor = true
      }
    } label: {
      Label("Add", systemImage: "plus").modifier(WorkspaceActionLabel())
    }
    .buttonStyle(DashboardOutlineButton()).pointingHandCursor()
    .modifier(FormCreateShortcut())
    .disabled((focusSection == .applications ? apps.count : sites.count) >= FocusList.limit)
    .workspacePopover(isPresented: $showSiteEditor) { siteEditor }
  }
  private var siteEditor: some View {
    VStack(alignment: .leading, spacing: 12) {
      WorkspaceDialogHeader(
        title: "Add a website", titleSize: 16, actionTitle: "Add",
        confirmDisabled: siteDraftIsEmpty || sites.count >= FocusList.limit, confirm: confirmSite
      )
      WorkspaceTextField(title: "Website domain", text: $site, showsLabel: false, initiallyFocused: true)
        .onChange(of: site) { _ in siteError = false }
        .onSubmit(confirmSite)
        .submitScope()
      if siteError { focusError("Enter a domain such as github.com.") }
    }
    .padding(16).frame(width: 320)
  }
  private func confirmSite() {
    if addSite() { showSiteEditor = false }
  }
  private func addApplication() {
    guard let url = FocusList.chooseApplication() else { return }
    guard let bundle = Bundle(url: url)?.bundleIdentifier, !bundle.isEmpty else {
      appError = true
      return
    }
    appError = false
    if !apps.contains(bundle) { apps.append(bundle) }
  }
  private func addSite() -> Bool {
    guard !siteDraftIsEmpty else { return false }
    guard let host = FocusList.site(site) else {
      siteError = true
      return false
    }
    if !sites.contains(host) {
      guard sites.count < FocusList.limit else { return false }
      sites.append(host)
    }
    site = ""
    siteError = false
    return true
  }
  private func focusError(_ text: LocalizedStringKey) -> some View {
    Text(text).font(.system(size: 11)).foregroundStyle(AppStyle.amber)
      .fixedSize(horizontal: false, vertical: true)
  }
  private func focusEntry(
    _ title: String, @ViewBuilder label: () -> some View, remove: @escaping () -> Void
  ) -> some View {
    HStack(spacing: 8) {
      label()
      Spacer(minLength: 0)
      WorkspaceRemoveButton(title: Text(L("Remove %@", title)), action: remove)
    }
  }
}

struct TargetForm: View {
  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  @State private var skill = ""
  @State private var value = 150.0
  @State private var unit = "Minutes"
  @State private var weight = 1.0
  @State private var next = false
  @FocusState private var firstFieldFocused: Bool
  var body: some View {
    let _ = locale
    SheetShell(
      title: "Weekly goal", valid: !skill.isEmpty && value > 0 && weight > 0 && weight <= 10, height: 280,
      save: {
        let presentation = store.sheetGeneration
        store.send(
          "target",
          ["skill_id": skill, "target": value, "weight": weight, "unit": unit, "next_week": next]
        ) { store.dismissSheet(ifGeneration: presentation) }
      }
    ) {
      Picker("Skill", selection: $skill) {
        ForEach(store.state?.activeSkills ?? []) { Text($0.displayTitle).tag($0.id) }
      }.focused($firstFieldFocused)
      if unit == "Minutes" {
        DurationInput(title: "Target", minutes: $value)
      } else {
        TextField("Target", value: $value, format: .number)
      }
      Picker("Unit", selection: $unit) {
        Text("Time").tag("Minutes")
        Text("Sessions").tag("Sessions")
        Text("Days").tag("Days")
        Text("Milestones").tag("Milestones")
      }
      LabeledContent {
        TextField("Weight", value: $weight, format: .number).labelsHidden()
      } label: {
        HStack(spacing: 5) {
          Text("Weight")
          HintButton(
            text: "Weight is above 0 and at most 10. Sessions and days count after 5 credited minutes."
          )
        }
      }
      Toggle("Next week", isOn: $next)
    }.onAppear { skill = store.state?.activeSkills.first?.id ?? ""; firstFieldFocused = true }
  }
}

struct FinishForm: View {
  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  let id: String
  let quest: String
  let seconds: Int
  let notes: String
  let viewportHeight: CGFloat
  @State private var minutes = 0.0
  @State private var result = ""
  @State private var finish = false
  private var strict: Bool { store.state?.active?.id == id && store.state?.active?.isStrict == true }
  private var manualBlocked: Bool { store.state?.settings.strict_mode == true && !strict }
  private var savedSessions: Int {
    store.state?.sessions.filter { $0.quest_id == quest }.count ?? 0
  }
  private var canCloseQuest: Bool {
    let target = store.state?.quest(quest)?.sessionTarget ?? 1
    return savedSessions + 1 >= target
  }
  var body: some View {
    let _ = locale
    WorkspaceDialog(
      title: "Finish session", symbol: "checkmark.circle",
      valid: !manualBlocked && minutes > 0 && minutes <= 1440
        && !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      viewportHeight: viewportHeight, preferredBodyHeight: 440,
      save: {
        let presentation = store.sheetGeneration
        store.send(
          "complete",
          [
            "id": id, "quest_id": quest, "seconds": strict ? (store.state?.active?.elapsed_seconds ?? seconds) : Int((minutes * 60).rounded()), "result": result,
            "finish": finish && (store.state?.quest(quest)?.kind == "Habit" || canCloseQuest),
          ]
        ) { store.dismissSheet(ifGeneration: presentation) }
      }
    ) {
      HStack(spacing: 6) {
        Text(store.state?.quest(quest)?.title ?? L("Session")).font(.headline)
        if manualBlocked {
          HintButton(
            text: "Strict mode records only a camera session. Start the session to save time.")
        }
      }
      if let item = store.state?.quest(quest), item.kind != "Habit" {
        Text(
          L(
            "Saved sessions: %d · planned: %d",
            savedSessions, item.sessionTarget)
        )
        .font(.system(size: 12)).foregroundStyle(.secondary)
      }
      HStack(spacing: 8) {
        DurationInput(title: "Active time", minutes: $minutes)
          .disabled(strict || manualBlocked)
        if strict {
          HintButton(text: "Strict time is counted by presence detection and cannot be edited.")
        }
      }
      WorkspaceMultilineEditor(text: $result, label: L("Outcome"), initiallyFocused: true)
        .frame(height: 250).modifier(WorkspaceInputChrome()).accessibilityLabel("Outcome")
      if store.state?.quest(quest)?.kind != "Habit" {
        Toggle(isOn: $finish) {
          HStack(spacing: 5) {
            Text("Quest completed")
            if !canCloseQuest {
              HintButton(text: "The quest closes on the last planned session.")
            }
          }
        }.toggleStyle(TrailingSwitchStyle()).disabled(!canCloseQuest)
      }
    }.onAppear {
      minutes = Double(seconds) / 60
      result = notes
      finish = store.state?.quest(quest)?.kind == "Habit"
    }
  }
}

struct PlanForm: View {
  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  @State private var selected = Set<String>()
  var body: some View {
    let _ = locale
    SheetShell(
      title: "Today's plan", actionTitle: "Accept plan",
      valid: !selected.isEmpty && selected.count <= 3, height: 340,
      save: {
        let presentation = store.sheetGeneration
        store.send("plan", ["ids": Array(selected)]) {
          store.dismissSheet(ifGeneration: presentation)
        }
      }
    ) {
      ForEach(
        (store.state?.quests ?? []).filter { quest in
          store.available(quest)
            && !(store.state?.sessions.contains {
              $0.quest_id == quest.id && $0.day == store.summary?.today
            } ?? false)
        }
      ) { quest in
        Toggle(
          isOn: Binding(
            get: { selected.contains(quest.id) },
            set: { on in if on { selected.insert(quest.id) } else { selected.remove(quest.id) } })
        ) {
          HStack {
            Text(quest.title)
            Spacer()
            Text(duration(minutes: Double(quest.estimate_minutes))).foregroundStyle(.secondary)
          }
        }.disabled(!selected.contains(quest.id) && selected.count >= 3)
      }
    }.onAppear { selected = Set(store.summary?.proposed ?? []) }
  }
}

struct ExcuseForm: View {
  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  let id: String?
  @State private var reason = ""
  var body: some View {
    let _ = locale
    SheetShell(
      title: id == nil ? "Rest day" : "Reschedule",
      valid: !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, height: 150,
      save: {
        let presentation = store.sheetGeneration
        store.send("excuse", ["id": id as (any Sendable)? ?? NSNull(), "reason": reason]) {
          store.dismissSheet(ifGeneration: presentation)
        }
      }
    ) {
      Text("Reason").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
      WorkspaceMultilineEditor(text: $reason, label: L("Reason"), initiallyFocused: true)
        .frame(height: 76).modifier(WorkspaceInputChrome())
    }
  }
}

enum CheckInMetric: CaseIterable, Identifiable {
  case energy, fatigue, focus

  var id: Self { self }
  var title: LocalizedStringKey { LocalizedStringKey(rawTitle) }
  var rawTitle: String {
    switch self {
    case .energy: "Energy"
    case .fatigue: "Fatigue"
    case .focus: "Focus"
    }
  }
  var symbol: String {
    switch self {
    case .energy: "bolt"
    case .fatigue: "moon"
    case .focus: "scope"
    }
  }
  var color: Color {
    switch self {
    case .energy: AppStyle.mint
    case .fatigue: AppStyle.amber
    case .focus: .white
    }
  }
  func value(in checkIn: CheckIn) -> Int {
    switch self {
    case .energy: checkIn.energy
    case .fatigue: checkIn.fatigue
    case .focus: checkIn.focus
    }
  }
}

struct CheckInForm: View {
  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  let viewportHeight: CGFloat
  @State private var energy = 65.0
  @State private var fatigue = 30.0
  @State private var focus = 70.0
  @State private var minutes = 90
  @State private var unwell = false
  var body: some View {
    let _ = locale
    WorkspaceDialog(
      title: "Check-in", subtitle: store.summary.map { dateText($0.today) },
      symbol: "sun.horizon", viewportHeight: viewportHeight, preferredBodyHeight: 376,
      save: {
        let presentation = store.sheetGeneration
        store.send(
          "checkin",
          [
            "energy": Int(energy), "fatigue": Int(fatigue), "focus": Int(focus), "minutes": minutes,
            "unwell": unwell,
          ]
        ) { store.dismissSheet(ifGeneration: presentation) }
      }
    ) {
      WorkspaceFormSection {
        scale(.energy, value: $energy)
        RowDivider()
        scale(.fatigue, value: $fatigue)
        RowDivider()
        scale(.focus, value: $focus)
      }
      WorkspaceFormSection {
        WorkspaceRow(title: "Available time", symbol: "clock") {
          DurationInput(title: "Available time", minutes: $minutes).workspaceFields
        }
        RowDivider()
        Toggle(isOn: $unwell) {
          WorkspaceFormLabel(title: "Feeling unwell", symbol: "cross.case")
        }
        .toggleStyle(TrailingSwitchStyle()).frame(minHeight: 32)
      }
    }.onAppear {
      if let c = store.state?.checkins.first(where: { $0.day == store.summary?.today }) {
        energy = Double(c.energy)
        fatigue = Double(c.fatigue)
        focus = Double(c.focus)
        minutes = c.available_minutes
        unwell = c.unwell
      } else {
        minutes = store.state?.settings.daily_minutes ?? 90
      }
    }
  }
  private func scale(_ metric: CheckInMetric, value: Binding<Double>) -> some View {
    VStack(spacing: 5) {
      WorkspaceRow(title: metric.title, symbol: metric.symbol) {
        Text(Int(value.wrappedValue), format: .number)
          .font(.system(size: 23, weight: .medium)).monospacedDigit()
          .accessibilityHidden(true)
      }
      CheckInSlider(metric: metric, value: value).frame(height: 22)
    }
  }
}

private struct CheckInSlider: NSViewRepresentable {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.locale) private var locale
  let metric: CheckInMetric
  @Binding var value: Double

  func makeCoordinator() -> Coordinator { Coordinator(value: $value) }

  func makeNSView(context: Context) -> NSSlider {
    let slider = NSSlider(
      value: value, minValue: 0, maxValue: 100,
      target: context.coordinator, action: #selector(Coordinator.update(_:)))
    slider.isContinuous = true
    slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
    return slider
  }

  func updateNSView(_ slider: NSSlider, context: Context) {
    let _ = locale
    context.coordinator.value = $value
    if slider.doubleValue != value { slider.doubleValue = value }
    let fill = NSColor(metric == .focus ? AppStyle.progressInk(scheme: scheme) : metric.color)
    if slider.trackFillColor != fill { slider.trackFillColor = fill }
    slider.setAccessibilityLabel(L(metric.rawTitle))
    slider.setAccessibilityValueDescription(L("%d out of 100", Int(value)))
    if metric == .energy && !context.coordinator.didFocus {
      context.coordinator.didFocus = true
      DispatchQueue.main.async { [weak slider] in
        guard let slider, let window = slider.window else { return }
        window.makeFirstResponder(slider)
      }
    }
  }

  final class Coordinator: NSObject {
    var didFocus = false
    var value: Binding<Double>

    init(value: Binding<Double>) { self.value = value }

    @MainActor @objc func update(_ slider: NSSlider) {
      value.wrappedValue = slider.doubleValue.rounded()
    }
  }
}

struct TextEntryForm: View {
  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  let title: String
  let label: String
  let command: String
  let id: String?
  @State private var text = ""
  var body: some View {
    let _ = locale
    SheetShell(
      title: title,
      valid: text.trimmingCharacters(in: .whitespacesAndNewlines).count
        >= (command == "verify" ? 8 : 1)
        && (command != "verify"
          || (id.flatMap { id in
            store.summary.map { store.state?.canVerifySkill(id, summary: $0) == true }
          } ?? false)),
      height: 260,
      save: {
        let presentation = store.sheetGeneration
        var values: [String: any Sendable] = command == "verify" ? ["evidence": text] : ["text": text]
        if let id { values["id"] = id }
        store.send(command, values) { store.dismissSheet(ifGeneration: presentation) }
      }
    ) {
      if let id { Text(store.state?.skill(id) ?? "").font(.headline) }
      if command == "verify", let id, store.state?.skillQuestsCompleted(id) == false {
        HintButton(text: "Complete all quests to verify this skill.")
      }
      WorkspaceMultilineEditor(text: $text, label: L(label), initiallyFocused: true).frame(height: 180).accessibilityLabel(L(label))
    }
  }
}

struct JournalEntryForm: View {
  @EnvironmentObject private var store: Store
  let entryID: String?
  let viewportHeight: CGFloat
  @State private var text = ""
  @State private var draftFile: JournalDraftFile?
  @State private var draftError: String?
  @State private var restored = false
  private var valid: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  var body: some View {
    WorkspaceDialog(title: entryID == nil ? "Journal entry" : "Edit journal entry",
      symbol: "square.and.pencil", valid: valid && draftFile != nil,
      viewportHeight: viewportHeight, preferredBodyHeight: 350, save: save) {
      WorkspaceMultilineEditor(text: $text, label: L("Text"), initiallyFocused: true)
        .frame(height: 250).modifier(WorkspaceInputChrome()).accessibilityLabel("Text")
      if let draftError { Text(verbatim: draftError).font(.caption).foregroundStyle(.red) }
      HStack(spacing: 8) {
        Button { store.sheet = nil } label: {
          Text("Cancel").modifier(WorkspaceActionLabel())
        }.buttonStyle(DashboardOutlineButton()).pointingHandCursor()
        Spacer(minLength: 8)
        Button(role: .destructive) {
          do { try draftFile?.clear(); restored = false; text = ""; store.sheet = nil }
          catch { draftError = error.localizedDescription }
        } label: {
          Text("Discard draft").modifier(WorkspaceActionLabel())
        }.buttonStyle(.borderless).pointingHandCursor().disabled(store.busy)
        Button(action: save) {
          Text("Save").modifier(WorkspaceActionLabel())
        }.buttonStyle(DashboardOutlineButton()).pointingHandCursor().disabled(!valid || store.busy || draftFile == nil)
      }
    }
    .onAppear {
      guard !restored else { return }
      draftFile = JournalDraftFile(directory: store.summary?.directory, profile: store.aiWorkspace?.scope, entryID: entryID)
      do { text = try draftFile?.load() ?? entryID.flatMap { id in store.state?.journal.first { $0.id == id }?.text } ?? "" }
      catch { draftError = error.localizedDescription; draftFile = nil }
      restored = true
    }
    .onChange(of: text) { value in
      guard restored else { return }
      do { try draftFile?.save(value) } catch { draftError = error.localizedDescription }
    }
  }
  private func save() {
    guard valid, !store.busy, let file = draftFile else { return }
    let savedText = text
    do { try file.save(savedText) }
    catch { draftError = error.localizedDescription; return }
    let presentation = store.sheetGeneration
    var values: [String: any Sendable] = ["text": savedText]
    if let entryID { values["id"] = entryID }
    store.send(entryID == nil ? "journal" : "update_journal", values) {
      do { try file.clear(ifMatching: savedText) }
      catch { store.error = error.localizedDescription }
      store.dismissSheet(ifGeneration: presentation)
    }
  }
}


/// Form-local add actions use the same shortcut preference as the workspace.
private struct FormCreateShortcut: ViewModifier {
  @AppStorage("shortcutsEnabled") private var enabled = true
  func body(content: Content) -> some View {
    content.keyboardShortcut(enabled ? KeyboardShortcut("t", modifiers: .command) : nil)
  }
}
