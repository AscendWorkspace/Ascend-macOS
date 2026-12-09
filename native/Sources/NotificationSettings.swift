import SwiftUI
import UserNotifications

struct SettingsTabPicker: View {
  @EnvironmentObject private var store: Store
  @EnvironmentObject private var notifications: Notifications

  var body: some View {
    let tabs = SettingsTab.allCases
    WorkspaceTabs(
      options: tabs.enumerated().map { ($0.element.rawValue, $0.offset) },
      selection: Binding(
        get: { tabs.firstIndex(of: store.settingsTab) ?? 0 },
        set: { index in
          guard tabs.indices.contains(index) else { return }
          store.settingsTab = tabs[index]
        }),
      label: "Settings",
      attentionValue: notifications.needsAttention ? tabs.firstIndex(of: .notifications) : nil
    )
    .frame(height: WorkspaceHeaderLayout.controlSize)
  }
}

struct SettingsLabel: View {
  let title: String
  let symbol: String
  init(_ title: String, symbol: String) {
    self.title = title
    self.symbol = symbol
  }
  var body: some View {
    WorkspaceFormLabel(title: LocalizedStringKey(title), symbol: symbol)
  }
}

struct NotificationSettings: View {
  @EnvironmentObject var notifications: Notifications
  @Environment(\.locale) private var locale
  private var preferences: NotificationPreferences { notifications.preferences }
  private var enabled: Bool { preferences.enabled }
  private func binding<Value>(_ path: WritableKeyPath<NotificationPreferences, Value>) -> Binding<
    Value
  > {
    Binding(
      get: { notifications.preferences[keyPath: path] },
      set: { notifications.preferences[keyPath: path] = $0 })
  }
  var body: some View {
    let _ = locale
    SettingsPage {
      SettingsGroup {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 12) {
            permissionStatus
            Spacer(minLength: 4)
            permissionAction
          }
          VStack(alignment: .leading, spacing: 10) {
            permissionStatus
            permissionAction
          }
        }
        RowDivider()
        Toggle(isOn: Binding(get: { enabled }, set: { notifications.setEnabled($0) })) {
          HStack(spacing: 6) {
            SettingsLabel("Enable notifications", symbol: "bell")
            HintButton(
              text: "Daily reminders are scheduled for the next seven days and refreshed while ASCEND runs. Changes apply immediately."
            )
            Spacer(minLength: 0)
          }
        }
        RowDivider()
        Toggle(isOn: binding(\.sound)) {
          SettingsLabel("Notification sound", symbol: "speaker.wave.2")
        }
        .disabled(!enabled)
      }
      SettingsGroup {
        Toggle(isOn: binding(\.focus)) {
          HStack(spacing: 6) {
            SettingsLabel("Focus session", symbol: "timer")
            HintButton(
              text: "One alert when your planned session time ends. Pausing cancels it; resuming recalculates it."
            )
            Spacer(minLength: 0)
          }
        }
        RowDivider()
        timedToggle("Daily plan", symbol: "checklist", enabled: \.dailyPlan, time: \.planTime)
        RowDivider()
        timedToggle(
          "Quest deadlines", symbol: "calendar.badge.exclamationmark", enabled: \.deadlines,
          time: \.deadlineTime)
        RowDivider()
        timedToggle(
          "Evening reflection", symbol: "book.closed", enabled: \.dailyReview, time: \.reviewTime)
      }.disabled(!enabled)
      SettingsGroup {
        Toggle(isOn: binding(\.quietHours)) {
          HStack(spacing: 6) {
            SettingsLabel("Quiet hours", symbol: "moon.zzz")
            HintButton(
              text: "Reminders during quiet hours are skipped. Test notifications are sent on request."
            )
            Spacer(minLength: 0)
          }
        }
        if preferences.quietHours {
          HStack(spacing: 12) {
            SettingsLabel("From", symbol: "moon")
            timePicker("From", \.quietStart)
            Spacer()
            SettingsLabel("Until", symbol: "sunrise")
            timePicker("Until", \.quietEnd)
          }.padding(.top, 12)
        }
      }.disabled(!enabled)
      SettingsGroup {
        Button {
          notifications.sendTest()
        } label: {
          HStack {
            SettingsLabel(
              notifications.testing ? "Sending…" : "Send test notification",
              symbol: "paperplane")
            Spacer()
            Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(
              .secondary)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain).pointingHandCursor()
          .disabled(!enabled || !notifications.canDeliver || notifications.testing)
        RowDivider()
        Button {
          notifications.refreshAuthorization()
        } label: {
          HStack {
            SettingsLabel("Check permission", symbol: "arrow.clockwise")
            Spacer()
            Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(
              .secondary)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain).pointingHandCursor()
      }
    }
    .onAppear { notifications.refreshAuthorization() }
    .alert(
      "Unable to update notifications",
      isPresented: Binding(
        get: { notifications.error != nil }, set: { if !$0 { notifications.clearError() } })
    ) {
      Button("OK") { notifications.clearError() }
    } message: {
      Text(notifications.error ?? "")
    }
  }
  private var permissionStatus: some View {
    HStack(spacing: 12) {
      Image(systemName: notifications.needsAttention ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
        .font(.system(size: 23))
        .foregroundStyle(notifications.needsAttention ? AppStyle.amber : AppStyle.mint)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(notifications.status).font(.system(size: 14, weight: .semibold))
        Text(statusDetail).font(.system(size: 12)).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
  @ViewBuilder private var permissionAction: some View {
    if enabled, !notifications.canDeliver {
      if notifications.authorization == .notDetermined {
        Button { notifications.refreshAuthorization(requestIfNeeded: true) } label: {
          Text("Allow…").modifier(WorkspaceActionLabel())
        }
        .buttonStyle(DashboardOutlineButton()).pointingHandCursor().disabled(notifications.requesting)
      } else {
        Button { notifications.openSystemSettings() } label: {
          Text("Open macOS Settings…").modifier(WorkspaceActionLabel())
        }
        .buttonStyle(DashboardOutlineButton()).pointingHandCursor()
      }
    }
  }
  private var statusDetail: LocalizedStringKey {
    if !enabled { return "Turn on the reminders you want to receive." }
    if notifications.requesting { return "Respond to the macOS notification permission prompt." }
    if notifications.authorization == .denied {
      return "Allow ASCEND in System Settings → Notifications."
    }
    if !notifications.canDeliver { return "macOS permission is required to deliver reminders." }
    if !notifications.bannersEnabled {
      return "Delivered to Notification Center. Banners are off in macOS."
    }
    return "macOS Focus settings can silence notification banners."
  }
  private func timedToggle(
    _ title: String, symbol: String,
    enabled path: WritableKeyPath<NotificationPreferences, Bool>,
    time: WritableKeyPath<NotificationPreferences, Int>
  ) -> some View {
    HStack(spacing: 16) {
      SettingsLabel(title, symbol: symbol)
        .frame(maxWidth: .infinity, alignment: .leading)
      timePicker(LocalizedStringKey(title), time).disabled(!preferences[keyPath: path])
      Toggle(LocalizedStringKey(title), isOn: binding(path))
        .labelsHidden().toggleStyle(.switch).fixedSize()
    }
  }
  private func timePicker(_ title: LocalizedStringKey, _ path: WritableKeyPath<NotificationPreferences, Int>) -> some View {
    WorkspaceTimeInput(title: title, minutes: binding(path), hourLimit: 23)
  }
}
