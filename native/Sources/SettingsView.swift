import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class ProfileDraft: ObservableObject {
  @Published var name = ""
  @Published var bio = ""
  @Published var avatar: String?
  @Published var minutes = 90
  @Published var growth = 10
  private var loaded = false

  @discardableResult
  func load(_ profile: Profile?, replacing: Bool = false) -> Bool {
    guard replacing || !loaded, let profile else { return false }
    loaded = true
    name = String(profile.name.prefix(64))
    bio = String((profile.bio ?? "").prefix(140))
    avatar = profile.avatar
    minutes = profile.daily_minutes
    growth = profile.growth_percent
    return true
  }

  func canSave(busy: Bool) -> Bool {
    !busy && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && (1...1440).contains(minutes)
  }

  func save(store: Store, strict: Bool, then: (() -> Void)? = nil) {
    guard canSave(busy: store.busy) else { return }
    store.send(
      "settings",
      [
        "name": name, "avatar": avatar ?? "", "bio": bio, "minutes": minutes, "growth": growth,
        "strict": strict,
      ],
      then: then)
  }
}

struct SettingsView: View {
  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme
  @EnvironmentObject var store: Store
  @AppStorage("strictModeEnabled") private var strictModeEnabled = false
  @StateObject private var draft = ProfileDraft()
  var workspaceControls: WorkspaceControls? = nil

  var body: some View {
    let _ = locale
    VStack(spacing: 0) {
      WorkspaceHeader {
        if let workspaceControls {
          workspaceControls
        } else {
          Color.clear.frame(width: WorkspaceHeaderLayout.controlSize).accessibilityHidden(true)
        }
        Spacer(minLength: 0)
        SettingsTabPicker()
          .frame(maxWidth: 520)
          .layoutPriority(1)
        Spacer(minLength: 0)
        doneButton
      }
      .zIndex(1)
      settingsPage
    }
    .background {
      if workspaceControls == nil {
        AppChrome.canvas(scheme: scheme).ignoresSafeArea()
      }
    }
    .onAppear(perform: adoptProfile)
    .onChange(of: store.state?.settings.name) { _ in adoptProfile() }
    .onChange(of: store.profileGeneration) { _ in
      if draft.load(store.state?.settings, replacing: true) {
        strictModeEnabled = store.state?.settings.strict_mode == true
      }
    }
  }
  private func finishSettings() {
    draft.save(store: store, strict: strictModeEnabled) {
      store.navigate(.character)
    }
  }
  private func adoptProfile() {
    guard draft.load(store.state?.settings) else { return }
    strictModeEnabled = store.state?.settings.strict_mode == true
  }
  private var doneButton: some View {
    WorkspaceGlassAction(symbol: "checkmark", title: "Done", action: finishSettings)
      .disabled(!draft.canSave(busy: store.busy))
  }
  private var settingsPage: some View {
    Group {
      switch store.settingsTab {
      case .general: GeneralSettings(draft: draft)
      case .notifications: NotificationSettings()
      case .shortcuts: ShortcutSettings()
      case .data: DataSettings()
      case .rules: RulesSettings()
      }
    }
    .id(store.settingsTab)
    .animation(nil, value: store.settingsTab)
    .padding(.leading, WorkspaceHeaderLayout.sideInset)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}

struct GeneralSettings: View {
  @EnvironmentObject var notifications: Notifications
  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  @ObservedObject var draft: ProfileDraft
  @AppStorage("motionEffects") private var motion = MotionPreference.system
  @AppStorage("language") private var language = "system"
  @State private var imageError: String?
  @State private var systemError: String?
  @AppStorage("launchAtLogin") private var launchAtLogin = false
  @AppStorage("runInBackground") private var runInBackground = true
  @AppStorage("strictModeEnabled") private var strictModeEnabled = false
  var body: some View {
    let _ = locale
    SettingsPage {
      SettingsGroup(title: "Profile") {
        HStack(alignment: .center, spacing: 16) {
          Button(action: pickPhoto) {
            SettingsAvatar(encodedImage: draft.avatar, name: draft.name)
          }
          .buttonStyle(.plain)
          .help("Change photo…")
          .accessibilityLabel("Change photo…").pointingHandCursor()
          .contextMenu {
            Button("Change photo…", action: pickPhoto)
            if draft.avatar != nil {
              Button("Remove photo", role: .destructive) { draft.avatar = nil }
            }
          }
          VStack(alignment: .leading, spacing: 8) {
            WorkspaceTextField(title: "Nickname", text: $draft.name, limit: 64)
            WorkspaceTextField(title: "Bio", text: $draft.bio, limit: 140)
          }
          .onSubmit(save)
        }
      }
      SettingsGroup {
        WorkspaceRow(title: "Daily time", symbol: "clock") {
          DurationInput(title: "Daily time", minutes: $draft.minutes).workspaceFields.onSubmit(save)
        }
        RowDivider()
        WorkspaceRow(title: "Workload increase", symbol: "chart.line.uptrend.xyaxis") {
          PercentageControl(value: $draft.growth)
        }
      }
      SettingsGroup(title: "Appearance") {
        ThemeChooser()
        RowDivider()
        WorkspaceRow(title: "Motion effects", symbol: "waveform") {
          WorkspacePicker(
            title: "Motion effects", selection: $motion,
            choices: MotionPreference.allCases.map { WorkspaceChoice($0, Text(LocalizedStringKey($0.rawValue))) })
        }
        RowDivider()
        WorkspaceRow(title: "Language", symbol: "globe") {
          WorkspacePicker(
            title: "Language", selection: $language,
            choices: [WorkspaceChoice("system", Text("System"))]
              + AppLanguage.allCases.map { WorkspaceChoice($0.rawValue, Text(verbatim: $0.title)) },
            fallback: Text("System"))
        }
      }
      SettingsGroup {
        Toggle(isOn: launchAtLoginBinding) { SettingsLabel("Launch at login", symbol: "power") }
        RowDivider()
        Toggle(isOn: $runInBackground) {
          SettingsLabel("Run in background", symbol: "menubar.rectangle")
        }
        RowDivider()
        Toggle(isOn: strictModeBinding) {
          HStack(spacing: 6) {
            SettingsLabel("Strict mode", symbol: "camera")
            HintButton(
              text: "Sessions count only while the camera confirms you are present. Manual time entry is turned off. Video is processed on this Mac and is not recorded."
            )
          }
        }.disabled(!draft.canSave(busy: store.busy))
      }
      SettingsGroup {
        Button {
          store.settingsTab = .notifications
        } label: {
          HStack(spacing: 8) {
            SettingsLabel("Notifications", symbol: "bell")
            if notifications.needsAttention {
              Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(AppStyle.amber)
                .accessibilityHidden(true)
            }
            Spacer(minLength: 12)
            Text(notifications.status).font(.system(size: 12)).foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.secondary)
              .accessibilityHidden(true)
          }
          .frame(minHeight: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).pointingHandCursor()
      }
      AISettingsSection()
    }
    .onAppear(perform: refreshLaunchAtLogin)
    .onChange(of: store.error) { error in
      if error != nil { strictModeEnabled = store.state?.settings.strict_mode == true }
    }
    .alert(
      "Unable to open photo",
      isPresented: Binding(
        get: { imageError != nil }, set: { if !$0 { imageError = nil } }
      )
    ) {
      Button("OK") { imageError = nil }
    } message: {
      Text(imageError ?? "")
    }
    .alert(
      "Unable to change login item",
      isPresented: Binding(
        get: { systemError != nil }, set: { if !$0 { systemError = nil } })
    ) {
      Button("OK") { systemError = nil }
    } message: {
      Text(systemError ?? "")
    }
  }
  private var launchAtLoginBinding: Binding<Bool> {
    Binding(get: { launchAtLogin }, set: { updateLaunchAtLogin($0) })
  }
  private func refreshLaunchAtLogin() {
    switch SMAppService.mainApp.status {
    case .enabled, .requiresApproval: launchAtLogin = true
    default: launchAtLogin = false
    }
  }
  private func updateLaunchAtLogin(_ enabled: Bool) {
    do {
      if enabled {
        if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
      } else if [.enabled, .requiresApproval].contains(SMAppService.mainApp.status) {
        try SMAppService.mainApp.unregister()
      }
      launchAtLogin = enabled
      if SMAppService.mainApp.status == .requiresApproval {
        SMAppService.openSystemSettingsLoginItems()
      }
    } catch {
      refreshLaunchAtLogin()
      systemError = error.localizedDescription
    }
  }
  private var strictModeBinding: Binding<Bool> {
    Binding(
      get: { strictModeEnabled },
      set: { value in
        guard draft.canSave(busy: store.busy) else { return }
        strictModeEnabled = value
        persist(strict: value)
      })
  }
  private func save() { persist(strict: nil) }
  private func persist(strict: Bool?) {
    draft.save(store: store, strict: strict ?? strictModeEnabled)
  }
  private func pickPhoto() {
    AvatarPicker.choose { result in
      switch result {
      case .success(let selected): if let selected { draft.avatar = selected }
      case .failure(let error): imageError = error.localizedDescription
      }
    }
  }
}

private struct PercentageControl: View {
  @Binding var value: Int
  var body: some View {
    HStack(spacing: 0) {
      adjustment("minus", label: "Decrease workload", disabled: value <= 0) { value = max(0, value - 5) }
      Text("\(value)%")
        .font(.system(size: 13, weight: .medium).monospacedDigit())
        .frame(width: 46)
        .accessibilityLabel("Workload increase")
        .accessibilityValue("\(value)%")
      adjustment("plus", label: "Increase workload", disabled: value >= 15) { value = min(15, value + 5) }
    }
    .padding(3)
    .modifier(WorkspaceInputChrome())
    .fixedSize()
  }
  private func adjustment(
    _ symbol: String, label: LocalizedStringKey, disabled: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
        .frame(width: 26, height: 26).contentShape(RoundedRectangle(cornerRadius: 5))
    }
    .buttonStyle(.borderless).foregroundStyle(AppStyle.accent).pointingHandCursor()
    .disabled(disabled).accessibilityLabel(label).help(label)
  }
}

struct SettingsPage<Content: View>: View {
  @ViewBuilder let content: () -> Content
  var body: some View {
    ScreenLayout(topPadding: 12, trailingPadding: WorkspaceHeaderLayout.sideInset) {
      VStack(alignment: .leading, spacing: 12, content: content)
        .frame(maxWidth: 900, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

struct SettingsGroup<Content: View>: View {
  var title: LocalizedStringKey? = nil
  @ViewBuilder let content: () -> Content
  var body: some View {
    WorkspaceFormSection(title: title, content: content)
  }
}

private struct SettingsAvatar: View {
  let encodedImage: String?
  var name: String
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    ProfileAvatar(encodedImage: encodedImage, name: name, size: 64, circular: true)
      .accessibilityHidden(true)
      .overlay(alignment: .bottomTrailing) {
        Image(systemName: "camera.fill")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.primary)
          .frame(width: 24, height: 24)
          .background(AppChrome.sessionSurface(scheme: scheme), in: Circle())
          .overlay { Circle().strokeBorder(Color.primary.opacity(0.15)) }
          .offset(x: 2, y: 2)
          .accessibilityHidden(true)
      }
      .contentShape(Circle())
  }
}

struct ShortcutSettings: View {
  @Environment(\.locale) private var locale
  @AppStorage("shortcutsEnabled") private var enabled = true
  private let shortcuts = [
    ("Today", "⌘1", "sun.max"),
    ("Skills", "⌘2", "point.3.connected.trianglepath.dotted"),
    ("Quests", "⌘3", "checklist"), ("Balance", "⌘4", "scale.3d"),
    ("New quest", "⌘N", "plus.circle"),
    ("Create for current page", "⌘T", "plus"),
    ("Journal", "⌘J", "book.closed"), ("Search", "⌘F", "magnifyingglass"),
    ("Pause / resume", "⌘↩", "playpause"),
    ("Save form", "⌘S", "square.and.arrow.down"), ("Confirm", "↩", "checkmark.circle"),
    ("Close dialog", "Esc", "xmark.circle"),
  ]
  var body: some View {
    let _ = locale
    SettingsPage {
      SettingsGroup {
        Toggle(isOn: $enabled) { SettingsLabel("Enable ASCEND shortcuts", symbol: "keyboard") }
      }
      SettingsGroup {
        shortcutRows(Array(shortcuts.prefix(4)))
      }
      SettingsGroup {
        shortcutRows(Array(shortcuts.dropFirst(4)))
      }
    }
  }
  private func shortcutRows(_ rows: [(String, String, String)]) -> some View {
    ForEach(Array(rows.enumerated()), id: \.element.0) { index, row in
      if index > 0 { RowDivider() }
      HStack {
        SettingsLabel(row.0, symbol: row.2)
        Spacer(minLength: 12)
        Text(row.1).font(.system(size: 12, weight: .medium, design: .monospaced))
          .foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 4)
          .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 5))
      }
    }
  }
}

struct DataSettings: View {
  @Environment(\.locale) private var locale
  @EnvironmentObject var store: Store
  var body: some View {
    let _ = locale
    SettingsPage {
      SettingsGroup(title: "Import & export") {
        settingsButton("Export JSON…") { store.export(csv: false) }
        RowDivider()
        settingsButton("Export CSV…") { store.export(csv: true) }
        RowDivider()
        settingsButton("Import…") { store.importFile() }
      }
      SettingsGroup(title: "Local storage") {
        settingsButton("Create backup") { store.send("backup") }
        RowDivider()
        settingsButton("Show data in Finder") {
          if let path = store.summary?.directory {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
          }
        }
      }
    }
  }
  private func settingsButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack {
        SettingsLabel(
          title,
          symbol: [
            "Export JSON…": "curlybraces", "Export CSV…": "tablecells",
            "Import…": "square.and.arrow.down", "Create backup": "externaldrive.badge.timemachine",
            "Show data in Finder": "folder",
          ][title] ?? "doc"
        )
        Spacer(minLength: 12)
        Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.secondary)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).pointingHandCursor()
  }
}

struct RulesSettings: View {
  @Environment(\.locale) private var locale
  var body: some View {
    let _ = locale
    SettingsPage {
      rule(
        "Experience",
        [
          "XP = 10 × minutes / 25 × difficulty × R",
          "XP credits up to 125% of the estimate. R decreases after 180 and 300 minutes of all practice in a day.",
          "Habits earn 1 XP, up to 4 XP per day, and that time counts toward R. A habit establishes a skill after its planned number of completed days, with a minimum of 7 distinct days.",
          "Linked milestones share a 40 XP bonus. It is paid when every planned session is done, and never exceeds the practice XP earned on that milestone.",
          "A skill can count time only in the listed apps and sites or pause the timer in those places. An empty list lets the timer run anywhere. ASCEND always counts.",
        ])
      rule(
        "Discipline",
        ["70% commitment completion + 20% consistency + 10% estimate accuracy over 28 days. Finishing within the estimate is accurate; only extra time lowers accuracy.",
         "Plans can reach 100 on their own. A routine then counts for up to 40 points and plans for 60. Four or more items fill the routine share; one item fills a quarter of it.",
         "Routine points come from finished days. Today is not judged yet, and a day you never open is skipped rather than failed."])
      rule(
        "Balance",
        [
          "Weighted completion of weekly goals. Each weight counts up to 10, and exceeding one goal does not compensate for another.",
          "Minutes use credited time. A session or a day counts only after at least 5 credited minutes.",
        ]
      )
      rule(
        "Progress",
        [
          "Mastery confirms each finished quest once. A skill with no quests can be confirmed once, to open what depends on it. Level follows your strongest area; other areas count at a quarter. Earned experience is kept after a break."
        ])
    }
  }
  private func rule(_ title: String, _ lines: [String]) -> some View {
    SettingsGroup(title: LocalizedStringKey(title)) {
      ForEach(lines, id: \.self) { line in
        Text(LocalizedStringKey(line)).font(.system(size: 13)).foregroundStyle(.secondary)
          .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
