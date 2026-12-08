import AppKit
import SwiftUI

// The dashboard contributes only an anchor. One renderer remains in the workspace
// overlay, so changing pages never restarts its phase or creates two frame timers.
struct DashboardOrbAnchors: PreferenceKey {
  struct Value {
    var orb: Anchor<CGRect>? = nil
    var viewport: Anchor<CGRect>? = nil
  }
  static var defaultValue: Value { Value() }
  static func reduce(value: inout Value, nextValue: () -> Value) {
    let next = nextValue()
    if let orb = next.orb { value.orb = orb }
    if let viewport = next.viewport { value.viewport = viewport }
  }
}

// Forward wheel gestures over the overlay orb to its original dashboard scroller.
@MainActor final class OrbScrollTarget {
  weak var slot: NSView?
  var scroll: NSScrollView? { slot?.enclosingScrollView }
}

private struct OrbScrollTargetKey: EnvironmentKey {
  static let defaultValue: OrbScrollTarget? = nil
}

extension EnvironmentValues {
  var orbScrollTarget: OrbScrollTarget? {
    get { self[OrbScrollTargetKey.self] }
    set { self[OrbScrollTargetKey.self] = newValue }
  }
}

struct DashboardOrbSlot: NSViewRepresentable {
  @Environment(\.orbScrollTarget) private var target
  func makeNSView(context: Context) -> NSView { Slot() }
  func updateNSView(_ view: NSView, context: Context) { target?.slot = view }
  private final class Slot: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
}

struct WorkspaceOrbHost: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage("motionEffects") private var motion = MotionPreference.system
  let anchors: DashboardOrbAnchors.Value
  let dashboard: Bool
  let floatingEnabled: Bool
  let state: GameState
  let blocked: Bool
  let onSnap: (CGPoint) -> Void
  let onTap: (CGPoint) -> Void

  var body: some View {
    GeometryReader { geometry in
      let full = CGRect(origin: .zero, size: geometry.size)
      let viewport = dashboard ? (anchors.viewport.map { geometry[$0] } ?? full) : full
      let anchor = dashboard ? anchors.orb.map { geometry[$0] } : nil
      let destination = anchor ?? WorkspaceOrbPlacement.corner(in: geometry.size)
      let visible = WorkspaceOrbPlacement.visible(dashboard: dashboard, floatingEnabled: floatingEnabled,
                                                  anchor: anchor, viewport: viewport)
      let animated = motion.allowsAnimation(systemReduced: reduceMotion)
      WorkspaceOrbSurface(state: state, compact: !dashboard, animate: animated && visible,
                          blocked: blocked || !visible, onSnap: dashboard ? onSnap : nil, onTap: onTap)
        .frame(width: destination.width, height: destination.height)
        .position(x: destination.midX, y: destination.midY)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible && !blocked)
        .accessibilityHidden(!visible || blocked)
        .animation(animated ? .easeInOut(duration: 0.42) : nil, value: dashboard)
        // The dashboard slot scrolls with the document; do not draw beyond its viewport.
        .mask {
          Rectangle().frame(width: viewport.width, height: viewport.height)
            .position(x: viewport.midX, y: viewport.midY)
        }
    }
  }
}

private struct WorkspaceOrbSurface: View {
  @EnvironmentObject private var store: Store
  @EnvironmentObject private var sessionTime: SessionClockState
  let state: GameState
  let compact: Bool
  let animate: Bool
  let blocked: Bool
  let onSnap: ((CGPoint) -> Void)?
  let onTap: (CGPoint) -> Void

  var body: some View {
    let plan = state.active.flatMap { state.quest($0.quest_id) }?.estimate_minutes ?? 0
    let progress = sessionFraction(state.active == nil ? 0 : sessionTime.elapsedSeconds, plan: Double(plan) * 60)
    FocusOrb(dynamics: store.orbDynamics, state: SessionMotionState(state.active), cue: store.motionCue,
             progress: progress, animate: animate && !store.engineUnavailable,
             interactionBlocked: blocked, compactLauncher: compact, onSnap: onSnap, onTap: onTap)
      .help(Text(L("Open AI chat")))
  }
}
