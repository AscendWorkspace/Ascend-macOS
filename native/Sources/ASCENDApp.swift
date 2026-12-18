import AppKit
import Combine
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  fileprivate var tray: TrayController?
  static weak var store: Store?
  static weak var ai: AIService?
  static weak var notifications: Notifications?
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    guard UserDefaults.standard.object(forKey: "runInBackground") != nil else { return false }
    return !UserDefaults.standard.bool(forKey: "runInBackground")
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let store = Self.store else { return .terminateNow }
    DispatchQueue.main.async {
      // Draining may cancel Quit. Keep the AI and notification services usable
      // until accepted profile writes have finished successfully.
      store.prepareToTerminate { success in
        guard success else {
          sender.reply(toApplicationShouldTerminate: false)
          return
        }
        let flushAI: () -> Void = {
          Task { @MainActor in
            await Self.ai?.prepareToTerminate()
            sender.reply(toApplicationShouldTerminate: true)
          }
        }
        if let notifications = Self.notifications {
          notifications.prepareToTerminate(completion: flushAI)
        } else {
          flushAI()
        }
      }
    }
    return .terminateLater
  }
  func applicationWillTerminate(_ notification: Notification) {
    MainActor.assumeIsolated {
      tray?.shutdown()
      Self.store?.shutdown()
    }
  }
}

@main struct ASCENDApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
  @StateObject private var store = Store()
  @StateObject private var ai = AIService()
  @StateObject private var notifications = Notifications()
  @StateObject private var systemAppearance = SystemAppearance()
  @AppStorage("appearance") private var appearance = "system"
  @AppStorage("language") private var language = "system"
  private var colorScheme: ColorScheme { systemAppearance.resolved(appearance) }
  var body: some Scene {
    Window("ASCEND", id: "main") {
      RootView().environmentObject(ai).environmentObject(store).environmentObject(notifications).environmentObject(store.presence)
        .environmentObject(store.sessionTime)
        .modifier(WorkspaceAppearance(scheme: colorScheme))
        .background(TrayInstallation { open in
          if delegate.tray == nil { delegate.tray = TrayController(store: store, openMain: open) }
          delegate.tray?.updateIcon(colorScheme)
        })
        .onChange(of: colorScheme) { delegate.tray?.updateIcon($0) }
        .toggleStyle(TrailingSwitchStyle())
        .onAppear {
          UserDefaults.standard.removeObject(forKey: "style")
          AppDelegate.store = store
          AppDelegate.ai = ai
          AppDelegate.notifications = notifications
          ai.onResponseReady = { [weak notifications = notifications] needsConfirmation in
            notifications?.sendAIResponse(needsConfirmation: needsConfirmation)
          }
        }
        .onReceive(store.$aiWorkspace) { ai.attach(to: store, workspace: $0) }
        .onOpenURL { notifications.openRoute($0) }
        .environment(\.locale, AppLanguage.resolved(language).locale)
    }
    .defaultSize(width: 1120, height: 760)
    .windowResizability(.contentMinSize)
    .commands {
      CommandGroup(after: .newItem) {
        Button(L("New quest…")) { store.newQuest() }
        Button(L("New skill…")) { store.sheet = .skill }
        Button(L("New journal entry…")) { store.sheet = .journal }
          .disabled(store.state?.settings.onboarded != true || store.sheet != nil)
      }
      WorkspaceSearchCommands(store: store)
    }
    Settings {
      SettingsView().environmentObject(ai).environmentObject(store).environmentObject(notifications).environmentObject(store.presence)
        .modifier(WorkspaceAppearance(scheme: colorScheme))
        .toggleStyle(TrailingSwitchStyle())
        .environment(\.locale, AppLanguage.resolved(language).locale)
        .frame(width: 680, height: 700)
    }

  }
}

private struct WorkspaceSearchKey: FocusedValueKey {
  typealias Value = () -> Void
}

private extension FocusedValues {
  var workspaceSearch: (() -> Void)? {
    get { self[WorkspaceSearchKey.self] }
    set { self[WorkspaceSearchKey.self] = newValue }
  }
}

private struct WorkspaceSearchCommands: Commands {
  @FocusedValue(\.workspaceSearch) private var search
  @AppStorage("shortcutsEnabled") private var shortcutsEnabled = true
  @ObservedObject var store: Store

  var body: some Commands {
    CommandGroup(after: .textEditing) {
      Button(L("Search")) { search?() }
        .keyboardShortcut("f", modifiers: .command)
        .disabled(!shortcutsEnabled || search == nil || store.sheet != nil
          || store.preview != nil || store.error != nil)
    }
  }
}

private struct TrayInstallation: View {
  @Environment(\.openWindow) private var openWindow
  let install: (@escaping () -> Void) -> Void
  var body: some View {
    Color.clear.onAppear { install { openWindow(id: "main") } }
  }
}

// An arrowless nonactivating window, rather than a popover whose material
// changes between inactive and key appearances.
@MainActor private final class TrayPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}

@MainActor private final class TrayController: NSObject {
  private static let panelSize = NSSize(width: 300, height: 166)
  // Keep the same icon and clock visible whether the panel is open or closed.
  private static let compactStatusWidth: CGFloat = 84
  private let item = NSStatusBar.system.statusItem(withLength: TrayController.compactStatusWidth)
  private let panel = TrayPanel(contentRect: NSRect(origin: .zero, size: TrayController.panelSize),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  private weak var store: Store?
  private var localMonitor: Any?
  private var globalMonitor: Any?
  private var subscription: AnyCancellable?
  private let openMain: () -> Void
  private let presentation = TrayPresentation()
  private var compactIcon: NSImage?
  private var clockTitle = "00:00"
  private var phaseTitle = L("Ready")
  private var isExpanded = false
  private var transitionID = 0
  private var clickRouting = MenuBarClickRouting()

  init(store: Store, openMain: @escaping () -> Void) {
    self.openMain = openMain
    self.store = store
    super.init()
    panel.appearance = NSAppearance(named: .darkAqua)
    panel.animationBehavior = .none
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .popUpMenu
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.isMovable = false
    let content = TrayContent { [weak self] in
      self?.showMain()
    }.environmentObject(store).environmentObject(store.sessionTime).environmentObject(presentation)
    let host = NSHostingController(rootView: content)
    // The hosting controller must not resize the window as its content changes.
    host.sizingOptions = []
    panel.contentViewController = host
    panel.setContentSize(Self.panelSize)
    host.view.layoutSubtreeIfNeeded()
    item.button?.target = self
    item.button?.action = #selector(toggle)
    _ = item.button?.sendAction(on: [.leftMouseDown, .rightMouseUp])
    item.button?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    if let url = Bundle.main.url(forResource: "ASCEND-MenuBar", withExtension: "png"),
       let image = NSImage(contentsOf: url) {
      image.size = NSSize(width: 20, height: 20)
      image.isTemplate = false
      compactIcon = image
    }
    subscription = store.$stateSnapshot.combineLatest(store.sessionTime.$elapsedSeconds, store.$engineUnavailable)
      .sink { [weak self] snapshot, seconds, unavailable in
        guard let self else { return }
        let clock = menuBarClock(snapshot?.active, seconds: seconds)
        let phase = L(unavailable ? "Engine unavailable" : SessionMotionState(snapshot?.active).rawValue)
        guard clock != self.clockTitle || phase != self.phaseTitle else { return }
        self.clockTitle = clock
        self.phaseTitle = phase
        self.updateStatusButton()
      }
    updateStatusButton()
  }

  func showMain() {
    closePanel(immediate: true)
    openMain()
    NSApp.activate(ignoringOtherApps: true)
  }

  func shutdown() {
    closePanel(immediate: true)
    NSStatusBar.system.removeStatusItem(item)
  }

  func updateIcon(_ scheme: ColorScheme) {
    let name = scheme == .dark ? "ASCEND-AppIcon" : "ASCEND-Light"
    guard let url = Bundle.main.url(forResource: name, withExtension: "icns"),
          let image = NSImage(contentsOf: url) else { return }
    image.size = NSSize(width: 20, height: 20)
    image.isTemplate = false
    compactIcon = image
    updateStatusButton()
  }

  private func updateStatusButton() {
    guard let button = item.button else { return }
    let selected = isExpanded || panel.isVisible
    let width = max(Self.compactStatusWidth, 36 + CGFloat(clockTitle.count) * 8)
    if item.length != width { item.length = width }
    button.image = compactIcon
    button.imagePosition = .imageLeading
    button.title = clockTitle
    button.setAccessibilityLabel("ASCEND · " + clockTitle)
    button.toolTip = selected ? L("Hide session controls") : "ASCEND · " + phaseTitle
  }

  private var allowsMotion: Bool {
    let preference = UserDefaults.standard.string(forKey: "motionEffects")
      .flatMap(MotionPreference.init(rawValue:)) ?? .system
    return preference.allowsAnimation(systemReduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
  }

  @objc private func toggle() {
    guard let button = item.button else { return }
    let event = NSApp.currentEvent
    if let event, event.type == .leftMouseDown || event.type == .rightMouseUp {
      guard clickRouting.acceptStatusAction(at: event.timestamp) else { return }
    }
    if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
      closePanel(immediate: true)
      showContextMenu(button)
    } else if isExpanded {
      closePanel()
    } else {
      showPanel(button)
    }
  }

  // Use the event's position rather than the current cursor position: global
  // monitors may deliver asynchronously, after the cursor has moved.
  private func screenPoint(for event: NSEvent) -> NSPoint {
    if let window = event.window {
      return window.convertPoint(toScreen: event.locationInWindow)
    }
    return event.locationInWindow
  }

  private func statusButtonContains(_ event: NSEvent, at point: NSPoint) -> Bool {
    guard let button = item.button, let window = button.window else { return false }
    if event.window === window { return true }
    let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
    // Include the screen's top edge above the actual button bounds. AppKit
    // can route clicks there to the status item even if its view is inset.
    return menuBarStatusHit(point, button: rect, screenTop: window.screen?.frame.maxY ?? rect.maxY)
  }

  private func dismissForOutsideClick(_ event: NSEvent) {
    guard isExpanded, clickRouting.acceptOutsideDismissal(at: event.timestamp) else { return }
    closePanel()
  }

  private func showPanel(_ button: NSStatusBarButton) {
    guard let window = button.window, let screen = window.screen ?? NSScreen.main else { return }
    // Refresh the status item before measuring its animation anchor.
    transitionID += 1
    let openingID = transitionID
    let wasVisible = panel.isVisible
    isExpanded = true
    presentation.expanded = true
    updateStatusButton()
    window.contentView?.layoutSubtreeIfNeeded()
    let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
    let visible = screen.visibleFrame
    let size = Self.panelSize
    let x = min(max(anchor.midX - size.width / 2, visible.minX + 6),
                max(visible.minX + 6, visible.maxX - size.width - 6))
    let y = min(anchor.minY, visible.maxY) - size.height - 2
    let destination = NSRect(origin: NSPoint(x: x, y: max(visible.minY, y)), size: size)
    panel.ignoresMouseEvents = false
    if !wasVisible {
      // The window retains its full layout size. Only the rendered surface
      // stretches, avoiding repeated text/particle layout during animation.
      presentation.anchorX = min(1, max(0, (anchor.midX - destination.minX) / size.width))
      presentation.reveal = 0
      panel.setFrame(destination, display: true)
      panel.contentView?.layoutSubtreeIfNeeded()
    }
    panel.makeKeyAndOrderFront(nil)
    panel.contentView?.layoutSubtreeIfNeeded()
    if allowsMotion {
      // Present the initial collapsed state before starting its expansion.
      DispatchQueue.main.async { [weak self] in
        guard let self, self.transitionID == openingID, self.isExpanded else { return }
        withAnimation(.easeInOut(duration: 0.43)) {
          self.presentation.reveal = 1
        }
      }
    } else {
      presentation.reveal = 1
    }
    installDismissMonitors()
  }

  private func closePanel(immediate: Bool = false) {
    guard isExpanded || (immediate && panel.isVisible) else { return }
    transitionID += 1
    let closingID = transitionID
    isExpanded = false
    presentation.expanded = false
    if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
    localMonitor = nil
    globalMonitor = nil
    panel.ignoresMouseEvents = true
    let finish: () -> Void = { [weak self] in
      guard let self, self.transitionID == closingID, !self.isExpanded else { return }
      self.panel.orderOut(nil)
      self.presentation.reveal = 0
      self.updateStatusButton()
    }
    if immediate || !allowsMotion {
      finish()
      return
    }
    let duration = 0.37
    let animation = Animation.easeInOut(duration: duration)
    if #available(macOS 14.0, *) {
      withAnimation(animation, completionCriteria: .logicallyComplete) {
        presentation.reveal = 0
      } completion: {
        finish()
      }
    } else {
      withAnimation(animation) { presentation.reveal = 0 }
      DispatchQueue.main.asyncAfter(deadline: .now() + duration) { finish() }
    }
  }

  private func installDismissMonitors() {
    guard localMonitor == nil, globalMonitor == nil else { return }
    localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
      guard let self else { return event }
      if event.type == .keyDown {
        if event.keyCode == 53, event.window === self.panel {
          self.closePanel()
          return nil
        }
        return event
      }
      // Let the status button handle its own second click. Also keep the
      // panel open while interacting with its session-notes popover.
      let point = self.screenPoint(for: event)
      if self.statusButtonContains(event, at: point) { return event }
      var eventWindow = event.window
      while let window = eventWindow {
        if window === self.panel { return event }
        eventWindow = window.parent
      }
      if self.panel.frame.contains(point) { return event }
      self.dismissForOutsideClick(event)
      return event
    }
    globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
      // Global mouse monitors are delivered on the main thread.
      MainActor.assumeIsolated {
        guard let self else { return }
        let point = self.screenPoint(for: event)
        guard !self.statusButtonContains(event, at: point) else { return }
        self.dismissForOutsideClick(event)
      }
    }
  }

  private func showContextMenu(_ button: NSStatusBarButton) {
    let menu = NSMenu()
    menu.autoenablesItems = false
    func add(_ title: String, _ action: Selector, enabled: Bool = true) {
      let entry = NSMenuItem(title: L(title), action: action, keyEquivalent: "")
      entry.target = self
      entry.isEnabled = enabled
      menu.addItem(entry)
    }
    add("Open ASCEND", #selector(openFromMenu))
    add("New quest…", #selector(newQuestFromMenu),
        enabled: store?.state?.settings.onboarded == true && store?.sheet == nil)
    if let store, store.stateSnapshot?.active != nil {
      let enabled = !store.busy && !store.engineUnavailable && store.sheet == nil
      menu.addItem(.separator())
      add("Reset timer", #selector(resetFromMenu), enabled: enabled)
      add("Cancel session", #selector(cancelFromMenu), enabled: enabled)
    }
    menu.addItem(.separator())
    add("Quit ASCEND", #selector(quitFromMenu))
    let y = button.isFlipped ? button.bounds.maxY : button.bounds.minY
    _ = menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: y), in: button)
  }

  @objc private func openFromMenu() { showMain() }
  @objc private func newQuestFromMenu() {
    guard let store, store.state?.settings.onboarded == true, store.sheet == nil else { return }
    store.newQuest()
    showMain()
  }
  @objc private func quitFromMenu() { NSApp.terminate(nil) }
  @objc private func resetFromMenu() { confirmSessionAction(reset: true) }
  @objc private func cancelFromMenu() { confirmSessionAction(reset: false) }

  private func confirmSessionAction(reset: Bool) {
    guard let store, let active = store.stateSnapshot?.active,
          !store.busy, !store.engineUnavailable, store.sheet == nil else { return }
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = L(reset ? "Reset the timer?" : "Cancel this session?")
    alert.informativeText = L(reset ? "Counted time for this session returns to zero."
                                    : "This session's time and notes will not be saved.")
    alert.addButton(withTitle: L(reset ? "Cancel" : "Keep session"))
    alert.addButton(withTitle: L(reset ? "Reset timer" : "Cancel session"))
    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertSecondButtonReturn,
          store.stateSnapshot?.active?.id == active.id, !store.busy,
          !store.engineUnavailable, store.sheet == nil else { return }
    if reset { store.send("reset_timer") }
    else { store.send("discard_session", ["id": active.id]) }
  }
}

private final class TrayPresentation: ObservableObject {
  @Published var expanded = false
  @Published var reveal: CGFloat = 0
  @Published var anchorX: CGFloat = 0.5
}

private struct TrayContent: View {
  @EnvironmentObject private var presentation: TrayPresentation
  @AppStorage("language") private var language = "system"
  let showMain: () -> Void

  var body: some View {
    TrayMenu(showMain: showMain)
      .environment(\.colorScheme, .dark)
      .tint(.white)
      .foregroundStyle(.white)
      .background(Color(white: 0.34), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
      .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
      .ignoresSafeArea()
      .modifier(TrayReveal(progress: presentation.reveal, anchorX: presentation.anchorX))
      .allowsHitTesting(presentation.expanded)
      .environment(\.locale, AppLanguage.resolved(language).locale)
  }
}

// A top-anchored stretch rather than a window translation or a center zoom.
// The panel becomes narrow first on closing, then contracts into the arrow.
private struct TrayReveal: AnimatableModifier {
  var progress: CGFloat
  let anchorX: CGFloat
  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  func body(content: Content) -> some View {
    let p = min(1, max(0, progress))
    // The timing curve already eases both ends; avoid compounding it with
    // aggressive easing here. A small vertical lead preserves the stretch.
    let width = p * (0.85 + 0.15 * p)
    let height = p * (1.15 - 0.15 * p)
    return content
      .scaleEffect(x: 0.10 + 0.90 * width, y: 0.025 + 0.975 * height,
                   anchor: UnitPoint(x: anchorX, y: 0))
      .opacity(Double(p * (2 - p)))
  }
}

struct TrayMenu: View {
  @EnvironmentObject var store: Store
  let showMain: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let state = store.stateSnapshot, let summary = store.summary {
        TraySession(quest: DashboardPractice(state: state, summary: summary).timerQuest,
                    active: state.active, showMain: showMain)
      } else if store.engineUnavailable || store.error != nil {
        Text("Engine unavailable")
      } else {
        ProgressView().controlSize(.small)
      }
    }
    .padding(16)
    .frame(width: 300, height: 166)
  }
}

private struct TraySession: View {
  @EnvironmentObject private var store: Store
  @EnvironmentObject private var sessionTime: SessionClockState
  @EnvironmentObject private var presentation: TrayPresentation
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage("motionEffects") private var motion = MotionPreference.system
  @State private var notesShown = false
  let quest: Quest?
  let active: ActiveSession?
  let showMain: () -> Void

  var body: some View {
    let elapsed = active == nil ? 0 : sessionTime.elapsedSeconds
    let phase = SessionMotionState(active)
    let planned = max(0, (quest?.estimate_minutes ?? 0) * 60)
    let progress = sessionFraction(elapsed, plan: Double(planned))
    let animate = presentation.expanded && motion.allowsAnimation(systemReduced: reduceMotion)
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 10) {
        TrayOrb(state: phase, progress: progress, animate: animate && !store.engineUnavailable)
          .frame(width: 46, height: 46)
          .accessibilityHidden(true).allowsHitTesting(false)
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: quest?.title ?? L("Nothing to practice yet"))
            .font(.system(size: 14, weight: .semibold)).lineLimit(1)
          if store.engineUnavailable || active != nil {
            Text(verbatim: L(store.engineUnavailable ? "Engine unavailable" : phase.rawValue))
              .font(.system(size: 12)).foregroundStyle(.secondary)
          } else if let quest {
            Text(verbatim: L("%d min planned", quest.estimate_minutes))
              .font(.system(size: 12)).foregroundStyle(.secondary)
          }
        }
        Spacer(minLength: 0)
      }
      .frame(height: 46)
      HStack(spacing: 6) {
        // Reserve both clock slots even when idle, so the track and controls
        // never reflow as the session changes or the first minute arrives.
        Text(verbatim: menuBarClock(active, seconds: elapsed))
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          .lineLimit(1).minimumScaleFactor(0.65)
          .frame(width: 34, alignment: .leading)
          .opacity(active == nil ? 0 : 1)
          .accessibilityHidden(active == nil)
        SessionParticleTrack(sessionID: active?.id, progress: progress,
                             cue: store.motionCue,
                             isCounting: phase == .running && !store.engineUnavailable, animate: animate)
        Text(verbatim: menuBarDuration(planned))
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          .lineLimit(1).minimumScaleFactor(0.65)
          .frame(width: 34, alignment: .trailing)
      }
      .frame(height: 16)
      Group {
        if let active {
          HStack(spacing: 22) {
            Button { notesShown.toggle() } label: {
              Image(systemName: "note.text").font(.system(size: 22, weight: .medium))
                .frame(width: 42, height: 40)
            }
            .frame(width: 42, height: 40)
            .accessibilityLabel("Session notes").help("Session notes")
            .popover(isPresented: $notesShown) {
              SessionNotes(active: active, text: store.latestNotes(for: active), onSubmit: { notesShown = false })
            }
            Button { store.send("pause") } label: {
              Image(systemName: active.running ? "pause.fill" : "play.fill")
                .font(.system(size: 29, weight: .medium))
                .frame(width: 48, height: 40, alignment: .center)
                .contentTransition(.identity)
                .animation(nil, value: active.running)
            }
            .frame(width: 48, height: 40)
            .accessibilityLabel(Text(L(active.running ? "Pause" : "Resume")))
            Button { store.finish(); showMain() } label: {
              Image(systemName: "checkmark.circle").font(.system(size: 24, weight: .medium))
                .frame(width: 42, height: 40)
            }
            .frame(width: 42, height: 40)
            .accessibilityLabel("Finish session").help("Finish session")
          }
          .buttonStyle(TrayControlButtonStyle()).pointingHandCursor()
          .frame(width: 176, height: 40)
        } else if let quest {
          Button {
            store.startSession(quest.id)
            if store.strictLogging { showMain() }
          } label: {
            Image(systemName: "play.fill").font(.system(size: 29, weight: .medium))
              .frame(width: 48, height: 40)
          }
          .buttonStyle(TrayControlButtonStyle()).pointingHandCursor()
          .accessibilityLabel("Start").help("Start")
          .disabled(!store.available(quest) || !store.canStart)
          .frame(width: 48, height: 40)
        } else if store.state?.settings.onboarded == true {
          Button("New quest…") { store.newQuest(); showMain() }
            .buttonStyle(TrayControlButtonStyle()).pointingHandCursor()
            .frame(maxWidth: .infinity)
        }
      }
      .frame(width: 268, height: 40, alignment: .center)
      .disabled(store.busy || store.engineUnavailable || store.sheet != nil)
    }
    .frame(width: 268, height: 126, alignment: .center)
    .onChange(of: active?.id) { _ in notesShown = false }
    .onChange(of: presentation.expanded) { expanded in if !expanded { notesShown = false } }
  }

}

// Keep the control's layout and hit area identical in every press state.
// The system borderless style may apply its own pressed-state appearance;
// the menu panel needs only opacity feedback, with no translation or scaling.
private struct TrayControlButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .contentShape(Rectangle())
      .opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1) : 0.4)
      .animation(nil, value: configuration.isPressed)
      .animation(nil, value: isEnabled)
  }
}

/// A small, noninteractive projection of the dashboard particles. Drawing
/// directly into the menu window also works when it has no Metal drawable.
private struct TrayOrb: View {
  let state: SessionMotionState
  let progress: Double
  let animate: Bool
  @State private var appeared = Date()

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !animate)) { frame in
      let parameters = OrbParameters(state)
      let age = animate ? max(0, frame.date.timeIntervalSince(appeared)) : 0
      let phase = 0.37 + age * parameters.velocity
      Canvas { context, size in
        let projection = OrbProjection(phase: phase, cosine: cos(phase), sine: sin(phase),
          parameters: parameters, pulse: 0, wavePhase: 0, progress: progress, deformation: .neutral)
        let scale = min(size.width, size.height) * 0.40
        for index in stride(from: 0, to: OrbParticle.cloud.count, by: 3) {
          let point = OrbParticle.cloud[index].project(projection)
          let radius = max(0.44, point.radius * 0.85)
          let dot = CGRect(x: size.width / 2 + point.x * scale - radius,
                           y: size.height / 2 - point.y * scale - radius,
                           width: 2 * radius, height: 2 * radius)
          context.opacity = 0.20 + 0.80 * point.alpha
          context.fill(Path(ellipseIn: dot), with: .foreground)
        }
      }
    }
    .onAppear { appeared = Date() }
  }
}

private enum WindowTool: String, Identifiable {
  case newQuest, newSkill, deleteSkills, deleteQuests, deleteEntries, cancelEdit, selectSkills, selectQuests, selectEntries,
    settings, skillTree, milestones
  var id: String { rawValue }
  var symbol: String {
    switch self {
    case .newQuest, .newSkill: "plus"
    case .deleteSkills, .deleteQuests, .deleteEntries: "trash"
    case .cancelEdit: "xmark"
    case .selectSkills, .selectQuests, .selectEntries: "checkmark"
    case .settings: "gearshape"
    case .skillTree: "point.3.filled.connected.trianglepath.dotted"
    case .milestones: "checkmark.seal"
    }
  }
  var help: String {
    switch self {
    case .newQuest: "New quest"
    case .newSkill: "New skill"
    case .deleteSkills: "Delete skill"
    case .cancelEdit: "Cancel"
    case .selectSkills: "Select skills"
    case .selectQuests: "Select quests"
    case .selectEntries: "Select entries"
    case .deleteQuests: "Delete quests"
    case .deleteEntries: "Delete entries"
    case .settings: "Settings"
    case .skillTree: "Skill tree"
    case .milestones: "Milestones"
    }
  }
}

@MainActor private func windowTools(_ store: Store) -> [WindowTool] {
  switch store.page ?? .dashboard {
  case .quests: store.questEditing ? [.deleteQuests, .cancelEdit] : [.newQuest, .selectQuests]
  case .skills:
    store.skillEditing ? [.deleteSkills, .cancelEdit] : [.skillTree, .newSkill, .selectSkills]
  case .character: [.milestones, .settings]
  case .journal:
    store.journalTab != 0 ? [] : (store.entryEditing ? [.deleteEntries, .cancelEdit] : [.selectEntries])
  case .dashboard, .balance, .analytics, .settings: []
  case .skillTree: store.questTreeSkill == nil ? [.newSkill] : [.newQuest]
  }
}

struct WindowToolbar: View {
  @EnvironmentObject var store: Store

  var body: some View {
    let tools = windowTools(store)
    if #available(macOS 26, *) {
      LiquidWindowToolbar(tools: tools)
    } else if [.skills, .quests, .journal].contains(store.page ?? .dashboard) {
      if !tools.isEmpty {
        HStack(spacing: 0) {
          ForEach(tools) { tool in
            WindowToolButton(tool: tool)
          }
        }
        .padding(.horizontal, tools.count > 1 ? 4 : 0)
        .background(.regularMaterial, in: Capsule())
      }
    } else {
      HStack(spacing: 8) {
        ForEach(tools) { tool in
          WindowToolButton(tool: tool)
        }
      }
    }
  }
}

@available(macOS 26, *)
struct GlassIconButton: View {
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorScheme) private var scheme
  let symbol: String
  let title: LocalizedStringKey
  var shortcut: KeyboardShortcut? = nil
  let action: () -> Void

  var body: some View {
    LiquidGlassPlate(circular: true, leadingPad: 0, verticalPad: 0, allowsDrag: enabled) { dragged in
      Button {
        if !dragged { action() }
      } label: {
        Image(systemName: symbol)
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(AppChrome.controlInk(scheme: scheme).opacity(enabled ? 1 : 0.36))
          .frame(width: WorkspaceHeaderLayout.controlSize, height: WorkspaceHeaderLayout.controlSize)
          .background {
            if scheme == .light {
              Circle().fill(AppChrome.inputSurface(scheme: scheme).opacity(0.86))
                .overlay { Circle().strokeBorder(AppChrome.controlStroke(scheme: scheme)).allowsHitTesting(false) }
            }
          }
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .keyboardShortcut(shortcut)
      .help(title)
      .accessibilityLabel(title).pointingHandCursor()
    }
  }
}

@available(macOS 26, *)
private struct LiquidWindowToolbar: View {
  @AppStorage("motionEffects") private var motion = MotionPreference.system
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let tools: [WindowTool]
  var body: some View {
    if tools.isEmpty {
      EmptyView()
    } else {
      glass
    }
  }
  private var glass: some View {
    LiquidGlassPlate(circular: tools.count <= 1, leadingPad: 0, verticalPad: 0) { dragged in
      HStack(spacing: 0) {
        ForEach(Array(tools.enumerated()), id: \.element.id) { index, tool in
          WindowToolButton(
            tool: tool,
            acceptClick: !dragged,
            leading: tools.count > 1 && index == 0 ? 4 : 0,
            trailing: tools.count > 1 && index == tools.count - 1 ? 4 : 0,
            circular: tools.count == 1
          )
        }
      }
    }
    .animation(motion.allowsAnimation(systemReduced: reduceMotion) ? .smooth(duration: 0.35) : nil, value: tools.map(\.id))
  }
}

@available(macOS 26, *)
struct LiquidGlassPlate<Content: View>: View {
  @AppStorage("motionEffects") private var motion = MotionPreference.system
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var circular: Bool
  var leadingPad: CGFloat = 28
  var trailingPad: CGFloat = 0
  var verticalPad: CGFloat = 28
  var allowsDrag = true
  @ViewBuilder var content: (Bool) -> Content
  @State private var stretch = CGSize.zero
  @State private var lift: CGFloat = 0
  @State private var touch = CGPoint.zero
  @State private var highlight: CGFloat = 0
  @State private var glassSize = CGSize(
    width: WorkspaceHeaderLayout.controlSize, height: WorkspaceHeaderLayout.controlSize)
  @State private var dragged = false
  private var hitShape: AnyShape {
    circular ? AnyShape(Circle()) : AnyShape(Capsule())
  }
  private static var liftOn: Animation {
    .spring(Spring(mass: 1.36, stiffness: 568, damping: 39.7))
  }
  private static var liftOff: Animation {
    .spring(Spring(mass: 2, stiffness: 460, damping: 21.8))
  }
  var body: some View {
    let shape = glassTransform(size: glassSize, stretch: stretch)
    let side = WorkspaceHeaderLayout.controlSize
    let cluster = content(dragged)
      .frame(width: circular ? side : nil, height: side)
      .fixedSize()
      .background { hitShape.fill(Color.primary.opacity(0.001)) }
      .contentShape(hitShape)
      .overlay {
        Circle()
          .fill(
            RadialGradient(
              colors: [Color.white.opacity(0.5), Color.white.opacity(0)],
              center: .center, startRadius: 0, endRadius: 150
            )
          )
          .frame(width: 300, height: 300)
          .position(touch)
          .opacity(highlight * 0.1)
          .allowsHitTesting(false)
      }
      .simultaneousGesture(pullGesture, including: allowsDrag ? .all : .subviews)
    Group {
      if circular {
        cluster.glassEffect(.regular.interactive(), in: Circle())
      } else {
        cluster.glassEffect(.regular.interactive(), in: Capsule())
      }
    }
    .onGeometryChange(for: CGSize.self, of: \.size) { glassSize = $0 }
    .onChange(of: allowsDrag) { enabled in
      guard !enabled else { return }
      stretch = .zero
      lift = 0
      highlight = 0
      dragged = false
    }
    .scaleEffect(x: shape.sx, y: shape.sy)
    .offset(x: shape.tx, y: shape.ty)
    .padding(.leading, leadingPad)
    .padding(.trailing, trailingPad)
    .padding(.vertical, verticalPad)
  }
  private var pullGesture: some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { value in
        let dx = value.translation.width
        let dy = value.translation.height
        if hypot(dx, dy) > 6 { dragged = true }
        touch = value.location
        if lift == 0 {
          withAnimation(motion.allowsAnimation(systemReduced: reduceMotion) ? Self.liftOn : nil) { lift = 1 }
          withAnimation(motion.allowsAnimation(systemReduced: reduceMotion) ? .easeOut(duration: 0.12) : nil) { highlight = 1 }
        } else if hypot(dx, dy) > 1 {
          var transaction = Transaction()
          transaction.disablesAnimations = true
          withTransaction(transaction) { lift = 1 }
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
          stretch = CGSize(width: dx, height: dy)
        }
      }
      .onEnded { _ in
        withAnimation(motion.allowsAnimation(systemReduced: reduceMotion) ? Self.liftOff : nil) {
          lift = 0
          stretch = .zero
        }
        withAnimation(motion.allowsAnimation(systemReduced: reduceMotion) ? .easeInOut(duration: 0.22) : nil) { highlight = 0 }
        DispatchQueue.main.async { dragged = false }
      }
  }
}

/// Telegram `TouchEffect` drag curve, without the press scale that grows the control.
private func glassTransform(size: CGSize, stretch: CGSize) -> (
  sx: CGFloat, sy: CGFloat, tx: CGFloat, ty: CGFloat
) {
  let viewWidth = max(1, size.width)
  let viewHeight = max(1, size.height)
  let aspectRatio = viewWidth / viewHeight
  let adjustedX = stretch.width / aspectRatio
  let length = hypot(adjustedX, stretch.height)
  guard length > 0.001 else { return (1, 1, 0, 0) }
  let normalX = adjustedX / length
  let normalY = stretch.height / length
  let k = -1 / ((length / viewHeight) / (5 * aspectRatio) + 1) + 1
  let additionalMaxScale = (viewHeight + 16 / aspectRatio) / viewHeight - 1
  let t = additionalMaxScale * k * aspectRatio
  let tx = normalX * 24 * k
  let ty = normalY * 24 * k
  if abs(normalX) > abs(normalY) {
    let diff = abs(normalX) - abs(normalY)
    return (1 + t * diff, 1 / (1 + t * diff), tx, ty)
  } else {
    let diff = abs(normalY) - abs(normalX)
    return (1 / (1 + t * diff), 1 + t * diff, tx, ty)
  }
}

private struct WindowToolButton: View {
  @EnvironmentObject var store: Store
  @EnvironmentObject var notifications: Notifications
  @Environment(\.colorScheme) private var scheme
  let tool: WindowTool
  var acceptClick = true
  var leading: CGFloat = 0
  var trailing: CGFloat = 0
  var circular = false
  private var disabled: Bool {
    switch tool {
    case .deleteSkills: store.busy || store.skillSelection.isEmpty
    case .deleteQuests: store.busy || store.questSelection.isEmpty
    case .deleteEntries: store.busy || store.entrySelection.isEmpty
    default: false
    }
  }
  var body: some View {
    Button { if acceptClick { run() } } label: {
      Image(systemName: tool.symbol)
      .font(.system(size: tool.symbol == "checkmark" ? 20 : 15,
                    weight: tool.symbol == "checkmark" ? .semibold : .medium))
      .foregroundStyle(AppChrome.controlInk(scheme: scheme))
      .frame(width: WorkspaceHeaderLayout.controlSize, height: WorkspaceHeaderLayout.controlSize)
      .padding(.leading, leading)
      .padding(.trailing, trailing)
      .background(Color.primary.opacity(0.001))
      .contentShape(circular ? AnyShape(Circle()) : AnyShape(Rectangle()))
    }.buttonStyle(.plain).pointingHandCursor().disabled(disabled)
      .overlay(alignment: .topTrailing) {
        if tool == .settings, notifications.needsAttention {
          Image(systemName: "exclamationmark.circle.fill").font(.system(size: 9, weight: .semibold))
            .foregroundStyle(AppStyle.amber).padding(3).allowsHitTesting(false)
        }
      }
      .help(LocalizedStringKey(tool.help))
      .accessibilityAddTraits(.isButton)
      .accessibilityLabel(LocalizedStringKey(tool.help))
      .opacity(disabled ? 0.4 : 1)
      .allowsHitTesting(!disabled)
  }
  private func run() {
    switch tool {
    case .newQuest: store.newQuest()
    case .newSkill: store.sheet = .skill
    case .deleteSkills: store.confirmSkillDelete = true
    case .deleteQuests: store.confirmQuestDelete = true
    case .deleteEntries: store.confirmEntryDelete = true
    case .cancelEdit: store.endSelectionEditing()
    case .selectQuests: store.questEditing = true
    case .selectEntries:
      store.entrySelection = []
      store.entryEditing = true
    case .selectSkills:
      store.skillSelection = []
      store.skillEditing = true
    case .settings: store.openSettings()
    case .skillTree: store.navigate(.skillTree)
    case .milestones: store.sheet = .milestones
    }
  }
}

private struct WorkspaceSearch: View {
  @AppStorage("motionEffects") private var motion = MotionPreference.system
  let title: LocalizedStringKey
  @Binding var text: String
  @Binding var expanded: Bool
  let submit: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @FocusState private var focused: Bool

  var body: some View {
    Group {
      if #available(macOS 26, *) {
        LiquidGlassPlate(circular: false, leadingPad: 0, verticalPad: 0, allowsDrag: !expanded) { dragged in
          control(acceptClick: !dragged)
        }
      } else {
        control(acceptClick: true)
          .background(.regularMaterial, in: Capsule())
          .overlay { Capsule().strokeBorder(Color.primary.opacity(0.09)).allowsHitTesting(false) }
      }
    }
    .focusedSceneValue(\.workspaceSearch, open)
  }

  private func control(acceptClick: Bool) -> some View {
    let size = WorkspaceHeaderLayout.controlSize
    let actionTitle: LocalizedStringKey = expanded ? "Close search" : "Search"
    return HStack(spacing: 0) {
      if expanded {
        field.transition(.opacity)
      }
      Button {
        if acceptClick { toggle() }
      } label: {
        Image(systemName: expanded ? "xmark" : "magnifyingglass")
          .font(.system(size: 15, weight: .medium))
          .frame(width: size, height: size)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .help(actionTitle)
      .accessibilityLabel(actionTitle).pointingHandCursor()
    }
    .frame(width: expanded ? 260 : size, height: size, alignment: .trailing)
    .clipShape(Capsule())
  }

  private var field: some View {
    HStack(spacing: 8) {
      TextField(title, text: $text)
        .textFieldStyle(.plain)
        .focused($focused)
        .onSubmit(submit)
      if !text.isEmpty {
        Button {
          text = ""
          focused = true
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Clear search")
        .help("Clear search").pointingHandCursor()
      }
    }
    .font(.system(size: 13))
    .padding(.leading, 14)
    .onAppear {
      // Install the new field before asking AppKit to move focus away from the page.
      DispatchQueue.main.async { focused = true }
    }
    .onExitCommand(perform: close)
  }

  private func toggle() {
    if expanded {
      close()
    } else {
      open()
    }
  }

  private func open() {
    if expanded {
      focused = true
    } else {
      setExpanded(true)
    }
  }

  private func close() {
    focused = false
    text = ""
    setExpanded(false)
  }

  private func setExpanded(_ value: Bool) {
    withAnimation(motion.allowsAnimation(systemReduced: reduceMotion) ? .easeInOut(duration: 0.28) : nil) {
      expanded = value
    }
  }
}

struct WorkspaceTabs: View {
  @AppStorage("motionEffects") private var motion = MotionPreference.system
  let options: [(title: String, value: Int)]
  @Binding var selection: Int
  let label: String
  var attentionValue: Int? = nil
  @FocusState private var focused: Int?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @ViewBuilder
  var body: some View {
    if #available(macOS 26, *) {
      let ink = AppChrome.controlInk(scheme: scheme)
      GeometryReader { geometry in
        LiquidGlassPlate(circular: false, leadingPad: 0, verticalPad: 0) { dragged in
          let width = max(0, geometry.size.width - 8) / CGFloat(max(1, options.count))
          let index = options.firstIndex { $0.value == selection } ?? 0
          ZStack(alignment: .leading) {
            Capsule().fill(Color.primary.opacity(0.06))
              .frame(width: width, height: WorkspaceHeaderLayout.controlSize - 8)
              .glassEffect(.regular, in: Capsule())
              .offset(x: CGFloat(index) * width)
              .animation(motion.allowsAnimation(systemReduced: reduceMotion) ? .spring(response: 0.42, dampingFraction: 0.78) : nil,
                value: selection)
              .allowsHitTesting(false)

            HStack(spacing: 0) {
              ForEach(options, id: \.value) { option in
                let selected = selection == option.value
                Button {
                  if !dragged { selection = option.value }
                } label: {
                  Text(LocalizedStringKey(option.title))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ink.opacity(selected ? 1 : 0.68))
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .overlay(alignment: .topTrailing) {
                      if option.value == attentionValue {
                        Circle().fill(AppStyle.amber).frame(width: 4, height: 4)
                          .offset(x: 4, y: -2).accessibilityHidden(true)
                      }
                    }
                    .frame(width: width, height: WorkspaceHeaderLayout.controlSize - 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focused, equals: option.value)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityHint(option.value == attentionValue ? Text("Needs attention") : Text("")).pointingHandCursor()
              }
            }
            .zIndex(1)
          }
          .padding(4)
          .frame(width: geometry.size.width, height: WorkspaceHeaderLayout.controlSize)
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(Text(LocalizedStringKey(label)))
      .onMoveCommand { direction in
        guard let index = options.firstIndex(where: { $0.value == selection }) else { return }
        let next: Int
        switch direction {
        case .left: next = index - 1
        case .right: next = index + 1
        default: return
        }
        guard options.indices.contains(next) else { return }
        selection = options[next].value
        focused = selection
      }
    } else {
      CanvasTabs(options: options.map { (LocalizedStringKey($0.title), $0.value) },
                 selection: $selection, label: LocalizedStringKey(label), attentionValue: attentionValue)
    }
  }
}

struct RootView: View {
  @EnvironmentObject var notifications: Notifications
  @Environment(\.openWindow) private var openWindow
  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme
  @EnvironmentObject var store: Store
  @State private var searchVisible = false
  @State private var orbLightningTarget = OrbLightningTarget()
  @State private var orbScrollTarget = OrbScrollTarget()
  @AppStorage("ai.floatingOrb.v1") private var floatingOrb = true
  @State private var orbPanelVisible = false
  @State private var orbPanelLaunch: OrbPanelLaunch?
  @AppStorage("orb.tipIndex.v1") private var orbTipIndex = 0
  @State private var search = ""
  @State private var sheetViewportHeight: CGFloat = 760
  @AppStorage("motionEffects") private var sheetMotion = MotionPreference.system
  @Environment(\.accessibilityReduceMotion) private var reduceSheetMotion
  @State private var searchSubmission = UUID()
  @SceneStorage("mainSidebarWidth") private var sidebarWidth = Double(WorkspaceWindowSizing.defaultSidebarWidth)
  @State private var workspaceWidth: CGFloat = 1120
  @State private var mainWindowFullScreen = false
  private var minimumWindowWidth: CGFloat {
    WorkspaceWindowSizing.minimumWidth(sidebarWidth: CGFloat(sidebarWidth))
  }
  @SceneStorage("journalFilter") private var journalTab = 0
  @SceneStorage("skillStatusFilter") private var skillFilter = 0
  @SceneStorage("questStatusFilter") private var questFilter = 0
  @SceneStorage("analyticsRange") private var analyticsRange = 1
  var body: some View {
    let _ = locale
    Group {
      if let state = store.state, let summary = store.summary {
        if !state.settings.onboarded {
          OnboardingView()
        } else {
          workspace(state: state, summary: summary)
        }
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .environment(\.orbLightningTarget, orbLightningTarget)
    .environment(\.orbScrollTarget, orbScrollTarget)
    .accessibilityHidden(orbPanelVisible)
    .onAppear {
      let action = openWindow
      notifications.openMainWindow = {
        action(id: "main")
        NSApp.activate(ignoringOtherApps: true)
      }
      notifications.start(store: store)
    }
    .overlay(alignment: .top) {
      VStack {
        PresenceWarningBanner(presence: store.presence)
        if let warning = store.backupWarning { Label(L("Backup unavailable") + ": " + englishText(warning), systemImage: "exclamationmark.triangle").font(.caption).padding(8).background(.regularMaterial).textSelection(.enabled) }
      }.padding(.top, 56)
    }
    .overlay {
      OrbLightningOverlay(target: orbLightningTarget)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    .overlay {
      // Each opening owns a fresh surface, including its native text editor.
      // Never interpolate a dismissed chat into a new tip (or vice versa).
      if let launch = orbPanelLaunch {
        OrbSnapPanel(visible: orbPanelVisible, launch: launch,
                     tipIndex: $orbTipIndex, onSettings: openAISettings,
                     onDismiss: dismissOrbPanel)
          .id(launch.id)
          .transition(.identity)
          .ignoresSafeArea()
          .allowsHitTesting(orbPanelVisible)
          .accessibilityHidden(!orbPanelVisible)
          .zIndex(10)
      }
    }
    .environment(\.graphInputBlocked, orbPanelVisible || store.sheet != nil)
    .onChange(of: store.page) { _ in dismissOrbPanel() }
    .onChange(of: orbPanelVisible) { store.inputOverlayPresented = $0 }
    .onChange(of: store.sheet != nil) { shown in if shown { dismissOrbPanel() } }
    .background(AppChrome.canvas(scheme: scheme).ignoresSafeArea())
    .onAppear { paintWindow() }
    .onChange(of: scheme) { _ in paintWindow() }
    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { sheetViewportHeight = $0 }
    .disabled(store.sheet != nil)
    .allowsHitTesting(store.sheet == nil)
    .accessibilityHidden(store.sheet != nil)
    .overlay {
      // Keep the transparent outside-click target separate from the animated dialog.
      // The workspace remains disabled while a form is open, without a dimming scrim.
      ZStack {
        if store.sheet != nil {
          Color.clear.contentShape(Rectangle())
            .onTapGesture { store.sheet = nil }
            .ignoresSafeArea()
            .transition(.identity)
        }
        if let sheet = store.sheet {
          let presentation = store.sheetGeneration
          SheetView(sheet: sheet, viewportHeight: sheetViewportHeight)
            .environmentObject(store).environment(\.locale, locale)
            .environment(\.sheetPresentation, presentation)
            .background(AppChrome.canvas(scheme: scheme))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.2), radius: 24, y: 8)
            .contentShape(Rectangle()).onTapGesture {}
            .onExitCommand {
              if store.sheetGeneration == presentation { store.sheet = nil }
            }
            // A fast reopen must not revive the previous form's state or save handler.
            .id(presentation)
            .transition(.opacity.combined(with: .offset(y: 8)))
            .zIndex(Double(presentation) + 1)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .allowsHitTesting(store.sheet != nil)
      .animation(sheetMotion.allowsAnimation(systemReduced: reduceSheetMotion)
        ? .easeInOut(duration: 0.22) : nil, value: store.sheetGeneration)
    }
    .alert(
      L("Unable to complete the action"),
      isPresented: Binding(
        get: { store.error != nil && store.sheet == nil }, set: { if !$0 { store.error = nil } })
    ) {
      Button(L("OK")) { store.error = nil }
    } message: {
      Text(englishText(store.error ?? ""))
    }
    .confirmationDialog(
      L("Replace this profile?"),
      isPresented: Binding(get: { store.preview != nil }, set: { if !$0 { store.cancelImport() } }),
      titleVisibility: .visible
    ) {
      Button(L("Replace"), role: .destructive) {
        store.send("confirm_import")
        store.preview = nil
      }
    } message: {
      if let p = store.preview {
        Text(
          L(
            "%@ — skills: %d, quests: %d, sessions: %d. Your current data will be backed up first.",
            p.name, p.skills, p.quests, p.sessions)
        )
      }
    }
    .frame(minWidth: minimumWindowWidth, minHeight: WorkspaceWindowSizing.minimumHeight)
    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { workspaceWidth = $0 }
    .background {
      MainWindowConfiguration(minimumWidth: minimumWindowWidth, scheme: scheme,
                              isFullScreen: $mainWindowFullScreen)
        .allowsHitTesting(false)
    }
  }

  private func workspace(state: GameState, summary: Summary) -> some View {
    let page = store.page ?? .dashboard
    let searchTitle = searchTitle(for: page)
    let controls = controls(for: page)
    return HStack(spacing: 0) {
      SidebarIsland(profile: state.settings, savedWidth: $sidebarWidth,
                    windowWidth: workspaceWidth, isFullScreen: mainWindowFullScreen)
      VStack(spacing: 0) {
        if page == .skillTree {
          WorkspaceHeader {
            controls
            Spacer(minLength: 0)
            if let searchTitle {
              WorkspaceSearch(
                title: searchTitle, text: $search, expanded: $searchVisible,
                submit: { searchSubmission = UUID() }
              )
            }
            WindowToolbar()
          }
          .zIndex(1)
        }
        detailPage(page, state: state, summary: summary)
          .padding(.top, page == .skills || page == .quests ? WorkspaceHeaderLayout.topInset : 0)
          .padding(.leading, page == .settings ? 0 : WorkspaceHeaderLayout.sideInset)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background {
      if let goBack = controls.goBack {
        WorkspaceBackSwipe(enabled: store.sheet == nil && !orbPanelVisible, onBack: goBack)
          .allowsHitTesting(false)
      }
    }
    .ignoresSafeArea(.container, edges: .top)
    .overlayPreferenceValue(DashboardOrbAnchors.self) { anchors in
      if page == .dashboard || (page != .settings && floatingOrb) {
        WorkspaceOrbHost(anchors: anchors, dashboard: page == .dashboard,
                         floatingEnabled: floatingOrb, state: state,
                         blocked: orbPanelVisible || store.sheet != nil,
                         onSnap: showOrbPanel, onTap: showAIPanel)
      }
    }
    .onChange(of: store.page) { page in
      closeSearch()
      if page != .skills { store.endSkillEditing() }
      if page != .skillTree && page != .settings { store.questTreeSkill = nil }
    }
    .onChange(of: store.questTreeSkill) { _ in closeSearch() }
    .onDisappear {
      closeSearch()
    }
  }

  private func searchTitle(for page: Page) -> LocalizedStringKey? {
    switch page {
    case .quests: "Search quests"
    case .journal: "Search journal"
    case .skillTree: store.questTreeSkill == nil ? "Find a skill" : "Find a quest"
    default: nil
    }
  }

  private func showOrbPanel(at point: CGPoint) {
    guard !orbPanelVisible, (store.page ?? .dashboard) == .dashboard,
          store.sheet == nil else { return }
    orbTipIndex = OrbTips.normalized(orbTipIndex)
    orbPanelLaunch = OrbPanelLaunch(windowPoint: point, isAI: false)
    orbPanelVisible = true
  }

  private func showAIPanel(at point: CGPoint) {
    guard !orbPanelVisible, store.sheet == nil,
          store.page != .settings,
          (store.page ?? .dashboard) == .dashboard || floatingOrb else { return }
    orbPanelLaunch = OrbPanelLaunch(windowPoint: point, isAI: true)
    orbPanelVisible = true
  }

  private func openAISettings() {
    dismissOrbPanel()
    store.openSettings()
    store.settingsTab = .general
  }

  private func dismissOrbPanel() {
    guard orbPanelVisible else { return }
    orbPanelVisible = false
    // Retain the phase during the fade-out. The next opening replaces it.
  }

  private func closeSearch() {
    searchVisible = false
    search = ""
  }

  private func controls(for page: Page) -> WorkspaceControls {
    WorkspaceControls(
      goBack: page == .settings || page == .skillTree || ([.skills, .quests].contains(page) && !store.libraryHistory.isEmpty) ? { goBack() } : nil)
  }

  private func paintWindow() {
    if let url = Bundle.main.url(forResource: scheme == .dark ? "ASCEND-AppIcon" : "ASCEND-Light", withExtension: "icns"),
       let icon = NSImage(contentsOf: url) { NSApp.applicationIconImage = icon }
  }
  private func goBack() {
    if [.skills, .quests].contains(store.page), !store.libraryHistory.isEmpty { store.libraryBack() }
    else if store.page == .skillTree {
      if store.questTreeSkill != nil { store.questTreeSkill = nil } else { store.navigate(.skills) }
    } else {
      store.closeSettings()
    }
  }

  @ViewBuilder private func detailPage(_ page: Page, state: GameState, summary: Summary)
    -> some View
  {
    switch page {
    case .dashboard:
      DashboardView(state: state, summary: summary)
    case .character: CharacterView(state: state, summary: summary)
    case .skills: SkillsView(state: state, summary: summary, filter: $skillFilter, toolbar: AnyView(WindowToolbar()))
    case .skillTree:
      SkillTreeView(state: state, summary: summary, search: $search, searchSubmission: searchSubmission)
    case .quests:
      QuestsView(state: state, summary: summary, search: $search, filter: $questFilter,
                 toolbar: AnyView(HStack(spacing: 8) {
                   WorkspaceSearch(title: "Search quests", text: $search, expanded: $searchVisible,
                                   submit: { searchSubmission = UUID() })
                   WindowToolbar()
                 }))
    case .balance: BalanceView(state: state, summary: summary)
    case .analytics: AnalyticsView(state: state, summary: summary, range: $analyticsRange)
    case .journal: JournalView(state: state, search: $search, tab: $journalTab, toolbar: AnyView(HStack(spacing: 8) {
      WorkspaceSearch(title: "Search journal", text: $search, expanded: $searchVisible,
                      submit: { searchSubmission = UUID() })
      WindowToolbar()
    }))
    case .settings:
      SettingsView(workspaceControls: controls(for: page))
    }
  }
}

// A shared liquid outline, also used to hit-test each half of the card.
struct OrbLiquidShape: Shape {
  let age: Double
  let press: Double
  let animated: Bool
  var half: Bool? = nil

  func path(in rect: CGRect) -> Path {
    let margin = OrbPanelGeometry.margin
    var full = rect
    if let half {
      full = CGRect(x: rect.minX - (half ? rect.width : 0), y: rect.minY,
                    width: rect.width * 2, height: rect.height)
    }
    let panel = full.insetBy(dx: margin, dy: margin)
    let glass = OrbGlassFrame(panel: panel, age: age, press: press, animated: animated)
    guard let half else { return Path(glass.path()) }
    // Clip the same contour at its centre so the button hit regions never
    // steal a dismissal click in the transparent space around the glass.
    let points = glass.outline()
    let edge = full.midX
    func inside(_ p: CGPoint) -> Bool { half ? p.x >= edge : p.x <= edge }
    var clipped: [CGPoint] = []
    for i in points.indices {
      let a = points[i], b = points[(i + 1) % points.count]
      if inside(a) { clipped.append(a) }
      if inside(a) != inside(b) {
        let t = (edge - a.x) / (b.x - a.x)
        clipped.append(CGPoint(x: edge, y: a.y + (b.y - a.y) * t))
      }
    }
    var result = Path()
    result.addLines(clipped)
    result.closeSubpath()
    return result
  }
}

// Window-wide, in-place modal with a deforming glass surface and matching sparks.
struct OrbSnapPanel: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.locale) private var locale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage("motionEffects") private var motion = MotionPreference.system
  let visible: Bool
  let launch: OrbPanelLaunch
  @Binding var tipIndex: Int
  private var isAI: Bool { launch.isAI }
  @State private var presented = false
  var onSettings: () -> Void = {}
  @State private var previousPulse = 0
  @State private var nextPulse = 0
  @State private var cardPressed = false
  @State private var glassPress = OrbGlassPress()
  @State private var tipForward = true
  let onDismiss: () -> Void

  private var animated: Bool { motion.allowsAnimation(systemReduced: reduceMotion) }
  private var panelAnimation: Animation? {
    animated ? (presented ? (isAI ? .spring(response: 0.46, dampingFraction: 0.82) : .easeOut(duration: 0.22)) : .easeIn(duration: 0.20)) : nil
  }

  private var language: AppLanguage {
    locale.identifier.lowercased().hasPrefix("ru") ? .russian : .english
  }

  private func changeTip(forward: Bool) {
    guard visible else { return }
    tipForward = forward
    tipIndex = OrbTips.step(from: tipIndex, forward: forward)
    if forward { nextPulse += 1 } else { previousPulse += 1 }
  }

  private var tipNavigation: some View {
    HStack(spacing: 2) {
      OrbTipArrow(forward: false, pulse: previousPulse, animated: visible && animated,
        pressed: $cardPressed, title: language == .russian ? "Предыдущая подсказка" : "Previous tip") {
        changeTip(forward: false)
      }
      HStack(spacing: 3) {
        OrbTipNumber(number: OrbTips.normalized(tipIndex) + 1,
                     forward: tipForward, animated: visible && animated)
        Text(verbatim: "\(language == .russian ? "из" : "of") \(OrbTips.all.count)")
      }
      .font(.system(size: 12)).monospacedDigit()
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: L("%d of %d", OrbTips.normalized(tipIndex) + 1, OrbTips.all.count)))
      .allowsHitTesting(false)
      OrbTipArrow(forward: true, pulse: nextPulse, animated: visible && animated,
        pressed: $cardPressed, title: language == .russian ? "Следующая подсказка" : "Next tip") {
        changeTip(forward: true)
      }
    }
    .foregroundStyle(.secondary)
    .padding(.trailing, 15)
    .padding(.top, 14)
  }

  // Real buttons track mouse-down, release and cancellation. The arrow
  // controls sit above these hit regions and share the card's press state.
  private func tipHitRegions(age: Double, press: Double) -> some View {
    HStack(spacing: 0) {
      ForEach([false, true], id: \.self) { forward in
        Button { changeTip(forward: forward) } label: {
          Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(OrbLiquidShape(age: age, press: press, animated: animated, half: forward))
        }
        .buttonStyle(OrbTipPressStyle(pressed: $cardPressed))
        .accessibilityHidden(true).pointingHandCursor()
      }
    }
  }

  private var tipContent: some View {
    let tip = OrbTips.all[OrbTips.normalized(tipIndex)]
    return VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 5) {
        Image(systemName: "sparkles").font(.system(size: 12, weight: .medium))
        Text(language == .russian ? "ПОДСКАЗКА" : "TIP")
          .font(.system(size: 11, weight: .medium))
        Spacer()
      }
      .foregroundStyle(.secondary)
      Text(verbatim: tip.title(in: language))
        .font(.system(size: 18, weight: .medium))
        .lineLimit(1).minimumScaleFactor(0.75)
      Text(verbatim: tip.body(in: language))
        .font(.system(size: 14))
        .foregroundStyle(.secondary)
        .lineLimit(4).minimumScaleFactor(0.85)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 22)
    .padding(.vertical, 19)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .allowsHitTesting(false)
  }

  private func liquidCard(panel: CGRect, age: Double, press: Double) -> some View {
    let margin = OrbPanelGeometry.margin
    let shape = OrbLiquidShape(age: age, press: press, animated: animated)
    let phase = animated ? age : 0
    // Siri-inspired traveling edge light, without the multicolor treatment.
    // The fill is the same neutral surface used by the Today dashboard.
    let edge = scheme == .dark ? Color.white : Color(white: 0.40)
    let sheen = AngularGradient(
      gradient: Gradient(stops: [
        .init(color: edge.opacity(0.04), location: 0),
        .init(color: edge.opacity(0.08), location: 0.18),
        .init(color: edge.opacity(scheme == .dark ? 0.48 : 0.28), location: 0.35),
        .init(color: edge.opacity(0.08), location: 0.51),
        .init(color: edge.opacity(0.04), location: 0.68),
        .init(color: edge.opacity(scheme == .dark ? 0.26 : 0.16), location: 0.82),
        .init(color: edge.opacity(0.04), location: 1)
      ]), center: .center, angle: .degrees((phase * 32).truncatingRemainder(dividingBy: 360)))
    return shape.fill(.ultraThinMaterial)
      .overlay {
        shape.fill(AppChrome.sessionSurface(scheme: scheme).opacity(0.94))
      }
      .overlay {
        shape.stroke(Color.primary.opacity(0.085), lineWidth: 0.8)
      }
      .overlay {
        shape.stroke(sheen, lineWidth: 3).blur(radius: 2.5)
      }
      .overlay {
        shape.stroke(sheen, lineWidth: 1.1)
      }
      .shadow(color: .black.opacity(scheme == .dark ? 0.30 : 0.12), radius: 16, x: 0, y: 6)
      .overlay {
        Group {
          if !isAI { tipContent }
        }
        .frame(width: panel.width, height: panel.height)
        .scaleEffect(CGFloat(1 - 0.012 * press))
      }
      .frame(width: panel.width + 2 * margin, height: panel.height + 2 * margin)
      .overlay { if !isAI { tipHitRegions(age: age, press: press) } }
      .overlay(alignment: .topTrailing) { if !isAI { tipNavigation.padding(margin) } }
      .contentShape(shape)
      .accessibilityElement(children: isAI ? .contain : .combine)
      .accessibilityAction(named: Text(language == .russian ? "Предыдущая подсказка" : "Previous tip")) {
        changeTip(forward: false)
      }
      .accessibilityAction(named: Text(language == .russian ? "Следующая подсказка" : "Next tip")) {
        changeTip(forward: true)
      }
      .accessibilityAction(named: Text("Close"), onDismiss)
      .allowsHitTesting(visible)
  }

  var body: some View {
    GeometryReader { geometry in
      let panel = OrbPanelGeometry.rect(in: geometry.size, ai: isAI)
      ZStack {
        Color.black.opacity(scheme == .dark ? 0.16 : 0.08)
          .opacity(presented ? 1 : 0)
          .animation(animated ? .easeInOut(duration: 0.20) : nil, value: presented)
          .contentShape(Rectangle())
          .onTapGesture(perform: onDismiss)
          .allowsHitTesting(visible)
          .accessibilityHidden(true)
        ZStack {
          TimelineView(.animation(minimumInterval: 1.0 / ((isAI || ProcessInfo.processInfo.isLowPowerModeEnabled) ? 30.0 : 60.0),
                                  paused: !visible || !animated)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let age = max(0, now - launch.started)
            let press = animated ? glassPress.value(at: now) : 0
            liquidCard(panel: panel, age: age, press: press)
          }
          .allowsHitTesting(!isAI && visible)
          if isAI {
            // A sibling, not a child of the frame-by-frame animated glass.
            AIPromptPanel(visible: visible, onSettings: onSettings)
              .frame(width: panel.width, height: panel.height)
              .allowsHitTesting(visible)
          }
        }
        .frame(width: panel.width + 2 * OrbPanelGeometry.margin,
               height: panel.height + 2 * OrbPanelGeometry.margin)
          .opacity(presented ? 1 : 0)
          .scaleEffect(isAI && animated && !presented ? 0.94 : 1)
          .offset(y: isAI && animated && !presented ? 14 : 0)
          .position(x: panel.midX, y: panel.midY)
          .animation(panelAnimation, value: presented)
          .allowsHitTesting(visible)
        // Keep the liquid glass motion for AI, but render perimeter sparks only for tips.
        if !isAI {
          OrbPanelParticleView(launch: visible && animated ? launch : nil, press: glassPress, ai: false)
            .frame(width: geometry.size.width, height: geometry.size.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .onExitCommand { if visible { onDismiss() } }
    .onChange(of: cardPressed) { pressed in
      glassPress.set(pressed, at: ProcessInfo.processInfo.systemUptime)
    }
    .onAppear { presented = visible }
    .onChange(of: visible) { shown in
      presented = shown
      if shown {
        glassPress = OrbGlassPress()
      } else {
        cardPressed = false
        previousPulse = 0
        nextPulse = 0
      }
    }
  }
}

// Forward and backward navigation roll the changing number in opposite
// directions, even across 100 -> 1. Use the current number width so the
// previous arrow stays close to the visible counter at every digit count.
private struct OrbTipNumber: View {
  let number: Int
  let forward: Bool
  let animated: Bool

  var body: some View {
    Text(verbatim: String(number))
      .hidden()
      .overlay(alignment: .trailing) {
        if #available(macOS 14, *) {
          Text(verbatim: String(number))
            .contentTransition(animated ? .numericText(countsDown: !forward) : .identity)
            .animation(animated ? .easeInOut(duration: 0.24) : nil, value: number)
        } else {
          ZStack(alignment: .trailing) {
            Text(verbatim: String(number))
              .id(number)
              .transition(animated ? .asymmetric(
                insertion: .offset(y: forward ? 12 : -12).combined(with: .opacity),
                removal: .offset(y: forward ? -12 : 12).combined(with: .opacity)
              ) : .identity)
          }
          .animation(animated ? .easeInOut(duration: 0.24) : nil, value: number)
        }
      }
      .clipped()
      .accessibilityHidden(true)
  }
}

private struct OrbTipPressStyle: ButtonStyle {
  @Binding var pressed: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .onChange(of: configuration.isPressed) { isPressed in
        pressed = isPressed
      }
  }
}

// Each arrow owns its animation so only the selected direction moves.
private struct OrbTipArrow: View {
  let forward: Bool
  let pulse: Int
  let animated: Bool
  @Binding var pressed: Bool
  let title: String
  let action: () -> Void
  @State private var displacement: CGFloat = 0

  var body: some View {
    Button(action: action) {
      Image(systemName: forward ? "chevron.right" : "chevron.left")
        .font(.system(size: 10, weight: .semibold))
        .offset(x: displacement)
        .frame(width: 24, height: 24)
        .contentShape(Rectangle())
    }
    .buttonStyle(OrbTipPressStyle(pressed: $pressed))
    .accessibilityLabel(Text(verbatim: title))
    .task(id: animated ? pulse : 0) { @MainActor in
      // A new tap cancels the previous pulse. Reset without animation so
      // repeated taps always start from the resting position.
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) { displacement = 0 }
      guard animated, pulse > 0 else { return }
      await Task.yield()
      guard !Task.isCancelled else { return }
      withAnimation(.easeOut(duration: 0.10)) {
        displacement = forward ? 4 : -4
      }
      do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
      guard !Task.isCancelled else { return }
      withAnimation(.easeInOut(duration: 0.17)) { displacement = 0 }
    }.pointingHandCursor()
  }
}

struct WorkspaceControls: View {
  let goBack: (() -> Void)?

  var body: some View {
    if let goBack {
      if #available(macOS 26, *) {
        GlassIconButton(symbol: "chevron.left", title: "Back", action: goBack)
      } else {
        Button(action: goBack) { Image(systemName: "chevron.left").frame(width: 30, height: 30) }
          .buttonStyle(.borderless)
          .help("Back")
          .accessibilityLabel("Back").pointingHandCursor()
      }
    }
  }
}

private struct WorkspaceBackSwipe: NSViewRepresentable {
  var enabled: Bool
  var onBack: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(enabled: enabled, onBack: onBack)
  }
  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    context.coordinator.view = view
    context.coordinator.start()
    return view
  }
  func updateNSView(_ nsView: NSView, context: Context) {
    context.coordinator.enabled = enabled
    context.coordinator.onBack = onBack
  }
  static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
    coordinator.stop()
  }

  @MainActor final class Coordinator {
    var enabled: Bool {
      didSet { if !enabled { tracking = BackSwipeTracking() } }
    }
    var onBack: () -> Void
    var monitor: Any?
    weak var view: NSView?
    private var tracking = BackSwipeTracking()
    init(enabled: Bool, onBack: @escaping () -> Void) {
      self.enabled = enabled
      self.onBack = onBack
    }
    func start() {
      guard monitor == nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
        let handled = self?.handles(event) == true
        return handled ? nil : event
      }
    }
    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }
    isolated deinit { stop() }
    @MainActor func handles(_ event: NSEvent) -> Bool {
      guard enabled, let window = view?.window, event.window === window, window.attachedSheet == nil,
        event.hasPreciseScrollingDeltas, !GraphInputTarget.contains(event)
      else { return false }
      switch tracking.update(
        phase: event.phase, momentum: !event.momentumPhase.isEmpty,
        dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
        canPanBack: { self.canPanTowardStart(event, in: window) }
      ) {
      case .forward: return false
      case .consume: return true
      case .goBack:
        onBack()
        return true
      }
    }

    @MainActor private func canPanTowardStart(_ event: NSEvent, in window: NSWindow) -> Bool {
      guard let content = window.contentView, let container = content.superview else { return false }
      let location = container.convert(event.locationInWindow, from: nil)
      var target = content.hitTest(location)
      while let hit = target {
        if let scroll = hit as? NSScrollView, let document = scroll.documentView,
          scroll.documentVisibleRect.minX > document.bounds.minX + 1
        {
          return true
        }
        target = hit.superview
      }
      return false
    }
  }
}

private struct BackSwipeTracking {
  enum Result { case forward, consume, goBack }
  private enum State { case waiting, forwarding, tracking(CGFloat), finished }
  private var state = State.waiting

  mutating func update(
    phase: NSEvent.Phase, momentum: Bool, dx: CGFloat, dy: CGFloat, canPanBack: () -> Bool
  ) -> Result {
    if momentum {
      if case .finished = state { return .consume }
      return .forward
    }
    if phase == .began {
      state = .waiting
      return .forward
    }
    switch (state, phase) {
    case (.waiting, .changed):
      guard abs(dx) >= 0.8 || abs(dy) >= 0.8 else { return .forward }
      guard dx > 1, dx > abs(dy) * 1.2, !canPanBack() else {
        state = .forwarding
        return .forward
      }
      state = .tracking(dx)
      return .consume
    case (.tracking(let travel), .changed):
      state = .tracking(max(0, travel + dx))
      return .consume
    case (.tracking(let travel), .ended):
      state = .finished
      return travel > 90 ? .goBack : .consume
    case (.tracking, .cancelled):
      state = .finished
      return .consume
    default:
      return .forward
    }
  }
}

struct OnboardingView: View {
  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme
  @EnvironmentObject var store: Store
  @State private var step = 1
  @State private var name = ""
  @State private var avatar: String?
  @State private var imageError: String?
  private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  var body: some View {
    let _ = locale
    ZStack {
      AppChrome.canvas(scheme: scheme)
      VStack(spacing: 20) {
        HStack(spacing: 10) {
          ForEach(1...2, id: \.self) { index in
            Text("\(index)").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28)
              .background(Color.primary.opacity(index == step ? 0.12 : 0.04), in: Circle())
              .foregroundStyle(index == step ? Color.primary : Color.secondary)
          }
        }.accessibilityElement(children: .ignore).accessibilityLabel(Text(L("Step %d of 2", step)))
        if step == 1 {
          profileStep
        } else {
          setupStep
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(AppChrome.canvas(scheme: scheme).ignoresSafeArea())
    .alert(
      "Unable to open photo",
      isPresented: Binding(
        get: { imageError != nil }, set: { if !$0 { imageError = nil } })
    ) {
      Button("OK") { imageError = nil }
    } message: {
      Text(imageError ?? "")
    }
  }
  private var profileStep: some View {
    OnboardingPanel(width: 440) {
      VStack(spacing: 22) {
        Text("Create your profile").font(.system(size: 20, weight: .semibold))
        VStack(spacing: 8) {
          Button(action: pickPhoto) {
            ZStack(alignment: .bottomTrailing) {
              ProfileAvatar(encodedImage: avatar, name: name, size: 88)
              Image(systemName: "camera.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppChrome.controlInk(scheme: scheme))
                .frame(width: 26, height: 26)
                .background(AppChrome.sessionSurface(scheme: scheme), in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12)))
                .offset(x: 4, y: 4)
            }
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Profile photo").pointingHandCursor()
          HintButton(text: "Photo is optional")
          if avatar != nil {
            Button("Remove photo") { avatar = nil }
              .buttonStyle(.borderless)
              .font(.system(size: 12))
              .foregroundStyle(.secondary).pointingHandCursor()
          }
        }
        TextField("Your name", text: $name)
          .textFieldStyle(.plain).padding(12).modifier(WorkspaceInputChrome())
          .accessibilityLabel("Name")
          .onSubmit { if !trimmedName.isEmpty { step = 2 } }
        HStack {
          Spacer()
          Button { step = 2 } label: { Text("Continue").modifier(WorkspaceActionLabel()) }
            .buttonStyle(DashboardOutlineButton())
            .controlSize(.large).pointingHandCursor()
            .disabled(trimmedName.isEmpty)
            .keyboardShortcut(.defaultAction)
        }
      }
    }
  }
  private var setupStep: some View {
    OnboardingPanel(width: 580) {
      VStack(spacing: 26) {
        HStack(spacing: 6) {
          Text("Appearance").font(.system(size: 18, weight: .semibold))
          HintButton(text: "You can change the theme later in Settings → General.")
        }
        ThemeChooser()
        HStack {
          Button("Back") { step = 1 }
            .buttonStyle(.borderless).pointingHandCursor()
          Spacer()
          Button { finish() } label: { Text("Get started").modifier(WorkspaceActionLabel()) }
            .buttonStyle(DashboardOutlineButton())
            .controlSize(.large).pointingHandCursor()
            .disabled(trimmedName.isEmpty || store.busy)
            .keyboardShortcut(.defaultAction)
        }
      }
    }
  }
  private func pickPhoto() {
    AvatarPicker.choose { result in
      switch result {
      case .success(let selected): if let selected { avatar = selected }
      case .failure(let error): imageError = error.localizedDescription
      }
    }
  }
  private func finish() {
    guard !trimmedName.isEmpty, !store.busy else { return }
    let chosenAvatar = avatar
    let chosenName = trimmedName
    let values: [String: any Sendable] = ["name": chosenName, "minutes": 90, "starter": false]
    store.send("onboard", values) {
      guard let chosenAvatar else { return }
      store.send(
        "settings",
        ["name": chosenName, "avatar": chosenAvatar, "minutes": 90, "growth": 10])
    }
  }
}

private struct OnboardingPanel<Content: View>: View {
  @Environment(\.colorScheme) private var scheme
  var width: CGFloat
  @ViewBuilder var content: () -> Content
  private var fill: Color {
    return AppChrome.sessionSurface(scheme: scheme)
  }
  var body: some View {
    content()
      .padding(28)
      .frame(width: width)
      .background {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .fill(fill)
      }
  }
}

private struct PresenceWarningBanner: View {
  @ObservedObject var presence: PresenceMonitor
  var body: some View {
    if presence.absenceWarning {
      Label("The camera cannot see you", systemImage: "person.crop.rectangle.badge.exclamationmark")
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(AppStyle.amber.opacity(0.6)) }
        .help("No person detected for 3 seconds. Return to the camera to continue counting time.")
        .accessibilityAddTraits(.updatesFrequently)
    }
  }
}
