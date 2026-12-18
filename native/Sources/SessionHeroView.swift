import SwiftUI

struct SessionHeroView: View {
  @EnvironmentObject private var store: Store
  @EnvironmentObject private var sessionTime: SessionClockState
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage("motionEffects") private var preference = MotionPreference.system
  let state: GameState
  let quest: Quest?
  var compact = false
  var matchHeight = false
  private let cardInset: CGFloat = 20
  private var orbSize: CGFloat { DashboardTopSizing.orbDiameter(compact: compact) }

  private var active: ActiveSession? { state.active }
  private var motion: SessionMotionState { SessionMotionState(active) }
  private var animate: Bool { preference.allowsAnimation(systemReduced: reduceMotion) }
  private var elapsedSeconds: Int { active == nil ? 0 : sessionTime.elapsedSeconds }
  private var progress: Double {
    sessionFraction(elapsedSeconds, plan: Double(quest?.estimate_minutes ?? 0) * 60)
  }
  private var statusColor: Color {
    if store.engineUnavailable { return scheme == .light ? AppStyle.missed : .red }
    switch motion {
    case .running: return scheme == .light ? AppStyle.mint : .green
    case .paused, .focus, .presence: return scheme == .light ? AppStyle.amber : .yellow
    case .idle: return scheme == .light ? AppStyle.missed : .red
    }
  }
  private var status: String {
    if store.engineUnavailable { return "Engine unavailable" }
    if store.motionCue?.effect == .completed { return "Session saved" }
    if motion == .focus, active?.isStrict == true, active?.presence_confirmed != true {
      return "Waiting for focus and presence"
    }
    return motion.rawValue
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      DashboardOrbLayout(orbSize: orbSize,
                         layoutHeight: DashboardTopSizing.orbLayoutHeight(compact: compact),
                         inset: cardInset) {
        DashboardOrbSlot()
          .frame(width: orbSize, height: orbSize)
          .anchorPreference(key: DashboardOrbAnchors.self, value: .bounds) {
            DashboardOrbAnchors.Value(orb: $0)
          }
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 5) {
          if let quest {
            Text(verbatim: state.skill(quest.skill_id)).font(.caption).foregroundStyle(.secondary)
          }
          HStack(alignment: .firstTextBaseline, spacing: 7) {
            Circle().fill(statusColor).frame(width: 6, height: 6)
              .alignmentGuide(.firstTextBaseline) { $0.height / 2 + 5 }
              .animation(animate ? .easeOut(duration: 0.22) : nil, value: statusColor)
              .accessibilityLabel(Text(L(status)))
              .help(Text(L(status)))
            Text(verbatim: quest?.title ?? L("No active session"))
              .font(.system(size: 18, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            if motion == .focus {
              let skill = state.skills.first { $0.id == quest?.skill_id }
              HintButton(text: skill?.focusListMode == .exceptListed
                ? "Switch to an app or tab outside the list to resume counting. If the tab cannot be checked, allow browser access in macOS Automation settings."
                : "Open an allowed app or site to keep the timer going. This window always counts.")
            }
          }
          Text(verbatim: sessionClock(elapsedSeconds))
            .font(.system(size: 60, weight: .light)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.66)
            .modifier(SessionNumberTransition(value: String(elapsedSeconds)))
          Text(verbatim: quest.map { progress >= 1 ? L("Plan reached") : L("%d min planned", $0.estimate_minutes) }
               ?? L("Choose a quest to begin."))
            .font(.system(size: 13)).foregroundStyle(.secondary)
          SessionParticleTrack(sessionID: active?.id, progress: progress,
                               cue: store.motionCue,
                               isCounting: motion == .running && !store.engineUnavailable, animate: animate)
            .frame(maxWidth: 320).padding(.top, 4)
          if let active {
            SessionControls(active: active).id(active.id).padding(.top, 8)
          } else if let quest {
            Button { store.startSession(quest.id) } label: {
              Label(L("Start"), systemImage: "play.fill")
            }
            .buttonStyle(.bordered).pointingHandCursor()
            .disabled(!store.canStart || store.busy || !store.available(quest) || store.engineUnavailable)
            .padding(.top, 8)
          }
        }
        .frame(maxWidth: 340, alignment: .leading)
      }
      .frame(maxWidth: .infinity)
      if let active, active.isStrict { StrictSessionStatus(active: active) }
    }
    .padding(cardInset)
    .frame(maxWidth: .infinity, maxHeight: matchHeight ? .infinity : nil)
    .tint(.primary)
    .background(AppChrome.sessionSurface(scheme: scheme),
                in: RoundedRectangle(cornerRadius: 21))
    .overlay { RoundedRectangle(cornerRadius: 21).strokeBorder(AppChrome.cardStroke(scheme: scheme)) }
  }
}

// Account for the card inset when centering the orb so its visual margins match.
private struct DashboardOrbLayout: Layout {
  let orbSize: CGFloat
  let layoutHeight: CGFloat
  let inset: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard subviews.count == 2 else { return .zero }
    let width = proposal.width ?? (orbSize + inset + 340)
    let textWidth = max(0, min(340, width - orbSize - inset))
    let text = subviews[1].sizeThatFits(ProposedViewSize(width: textWidth, height: nil))
    // The orb uses the card’s existing vertical padding rather than increasing its height.
    // Long titles and controls may still expand the row to avoid clipping.
    return CGSize(width: width, height: max(layoutHeight, text.height))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard subviews.count == 2 else { return }
    let textWidth = max(0, min(340, bounds.width - orbSize - inset))
    let positions = dashboardOrbPositions(width: bounds.width, orbSize: orbSize,
                                          textWidth: textWidth, inset: inset)
    subviews[0].place(at: CGPoint(x: bounds.minX + positions.orbCenter, y: bounds.midY),
                      anchor: .center, proposal: ProposedViewSize(width: orbSize, height: orbSize))
    subviews[1].place(at: CGPoint(x: bounds.minX + positions.textStart, y: bounds.midY),
                      anchor: .leading, proposal: ProposedViewSize(width: textWidth, height: nil))
  }
}

struct SessionNumberTransition: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var reduced
  @AppStorage("motionEffects") private var preference = MotionPreference.system
  let value: String
  @ViewBuilder func body(content: Content) -> some View {
    if #available(macOS 14, *), preference.allowsAnimation(systemReduced: reduced) {
      content.contentTransition(.numericText()).animation(.easeOut(duration: 0.18), value: value)
    } else { content }
  }
}

struct SessionControls: View {
  @EnvironmentObject private var store: Store
  let active: ActiveSession
  var onFinish: (() -> Void)? = nil
  @State private var notesShown = false
  @State private var confirmReset = false
  @State private var confirmCancel = false

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { controls }
      VStack(alignment: .leading, spacing: 8) { controls }
    }
    .buttonStyle(.bordered).disabled(store.busy)
    .confirmationDialog("Cancel this session?", isPresented: $confirmCancel, titleVisibility: .visible) {
      Button("Cancel session", role: .destructive) { store.send("discard_session", ["id": active.id]) }
      Button("Keep session", role: .cancel) {}
    } message: { Text("This session's time and notes will not be saved.") }
    .confirmationDialog("Reset the timer?", isPresented: $confirmReset, titleVisibility: .visible) {
      Button("Reset timer", role: .destructive) { store.send("reset_timer") }
      Button("Cancel", role: .cancel) {}
    } message: { Text("Counted time for this session returns to zero.") }
  }
  @ViewBuilder private var controls: some View {
      Button { if !store.busy { store.send("pause") } } label: {
        Label(L(active.running ? "Pause" : "Resume"), systemImage: active.running ? "pause" : "play")
      }.pointingHandCursor()
      Button("Finish session") {
        store.finish()
        onFinish?()
      }.fixedSize().pointingHandCursor()
      Button { notesShown.toggle() } label: { Image(systemName: "note.text") }
        .accessibilityLabel("Session notes").help("Session notes").pointingHandCursor()
        .popover(isPresented: $notesShown) { SessionNotes(active: active, text: store.latestNotes(for: active), onSubmit: { notesShown = false }) }
      Menu {
        Button("Reset timer") { confirmReset = true }
        Button("Cancel session", role: .destructive) { confirmCancel = true }
      } label: { Image(systemName: "ellipsis").frame(width: 24, height: 22) }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel("Session actions").help("Session actions").pointingHandCursor()
  }
}

private struct SessionNotes: View {
  @EnvironmentObject private var store: Store
  let active: ActiveSession
  @State private var draft: String
  let onSubmit: () -> Void
  init(active: ActiveSession, text: String, onSubmit: @escaping () -> Void) {
    self.active = active
    self.onSubmit = onSubmit
    _draft = State(initialValue: text)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Session notes").font(.headline)
      WorkspaceMultilineEditor(text: Binding(get: { draft }, set: { value in
        guard draft != value else { return }
        draft = value
        store.send("notes", ["id": active.id, "text": value])
      }), label: L("Add a session note"), initiallyFocused: true, onSubmit: onSubmit)
        .frame(height: 96).modifier(WorkspaceInputChrome())
    }.padding(16).frame(width: 290)
  }
}
