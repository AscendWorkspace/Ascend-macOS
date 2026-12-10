import AppKit
import Foundation
import SwiftUI

// The standalone renderer test has no workspace scroll view. Keep the routing
// handle inert while exercising the real OrbSurface and its real frame timer.
@MainActor final class OrbScrollTarget {
  var scroll: NSScrollView? { nil }
}
private struct TestOrbScrollTargetKey: EnvironmentKey {
  static let defaultValue: OrbScrollTarget? = nil
}
extension EnvironmentValues {
  var orbScrollTarget: OrbScrollTarget? {
    get { self[TestOrbScrollTargetKey.self] }
    set { self[TestOrbScrollTargetKey.self] = newValue }
  }
}

@MainActor private final class TestOrbWindow: NSWindow {
  var visibleForTest = true
  override var occlusionState: NSWindow.OcclusionState { visibleForTest ? .visible : [] }

  func setVisibleForTest(_ visible: Bool) {
    visibleForTest = visible
    NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
  }
}

@main struct OrbLifecycleTests {
  static func main() {
    NSApplication.shared.setActivationPolicy(.prohibited)
    Task { @MainActor in
      do {
        try await run()
        print("Orb lifecycle OK: ancestor/direct hide, unhide, window occlusion and detachment")
        fflush(stdout)
        exit(0)
      } catch {
        fputs("OrbLifecycleTests failed: \(error)\n", stderr)
        exit(1)
      }
    }
    NSApplication.shared.run()
  }

  @MainActor private static func waitForMovement(_ dynamics: OrbDynamics, after phase: Double) async throws {
    for _ in 0..<100 {
      if dynamics.phase > phase { return }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    preconditionFailure("Visible orb did not resume its frame timer")
  }

  @MainActor private static func requireStopped(_ dynamics: OrbDynamics) async throws {
    let phase = dynamics.phase
    try await Task.sleep(nanoseconds: 200_000_000)
    precondition(dynamics.phase == phase, "Hidden orb continued advancing its frame timer")
  }

  @MainActor private static func run() async throws {
    let window = TestOrbWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                               styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSView(frame: window.contentRect(forFrameRect: window.frame))
    // Zero drawing bounds keep this a scheduling test: no drawable or GPU is
    // required, and no UI or real profile is opened by the CI runner.
    let orb = OrbSurface(frame: .zero)
    host.addSubview(orb)
    window.contentView = host
    defer { orb.stop(); window.close() }

    let dynamics = OrbDynamics()
    let initialPhase = dynamics.phase
    orb.configure(dynamics, .running, nil, 0, true, false)
    try await waitForMovement(dynamics, after: initialPhase)

    host.isHidden = true
    try await requireStopped(dynamics)
    let hiddenPhase = dynamics.phase
    host.isHidden = false
    try await waitForMovement(dynamics, after: hiddenPhase)

    orb.isHidden = true
    try await requireStopped(dynamics)
    let directHiddenPhase = dynamics.phase
    orb.isHidden = false
    try await waitForMovement(dynamics, after: directHiddenPhase)

    window.setVisibleForTest(false)
    try await requireStopped(dynamics)
    let occludedPhase = dynamics.phase
    window.setVisibleForTest(true)
    try await waitForMovement(dynamics, after: occludedPhase)

    // A renderer first configured under a hidden ancestor must start when the
    // ancestor appears, even when SwiftUI sends no new configuration values.
    host.isHidden = true
    let fresh = OrbDynamics()
    let freshPhase = fresh.phase
    orb.configure(fresh, .running, nil, 0, true, false)
    try await requireStopped(fresh)
    host.isHidden = false
    try await waitForMovement(fresh, after: freshPhase)

    orb.removeFromSuperview()
    try await requireStopped(fresh)
  }
}
