#if ASCEND_LIVE_ACTIVITIES && canImport(ActivityKit)
import ActivityKit
import AppKit
import Combine
import Foundation

/// The engine remains authoritative. Never publish each clock tick to ActivityKit;
/// publish phase transitions, title changes and corrections to the system clock.
@available(macOS 27.3, *)
@MainActor final class SessionLiveActivityController {
  private weak var store: Store?
  private let setTrayVisible: (Bool) -> Void
  private var activity: Activity<SessionActivityAttributes>?
  private var attemptedSessionID: String?
  private var lastResetGeneration: Int?
  private var recovered = false
  private var subscriptions = Set<AnyCancellable>()
  private var stateObserver: Task<Void, Never>?
  private var authorizationObserver: Task<Void, Never>?
  private var worker: Task<Void, Never>?
  private var needsRefresh = false
  private var stopping = false

  init(store: Store, setTrayVisible: @escaping (Bool) -> Void) {
    self.store = store
    self.setTrayVisible = setTrayVisible
    store.$stateSnapshot.combineLatest(store.sessionTime.$elapsedSeconds, store.$engineUnavailable)
      .sink { [weak self] _ in self?.refresh() }
      .store(in: &subscriptions)
    store.$timerResetGeneration
      .sink { [weak self] _ in self?.refresh() }
      .store(in: &subscriptions)
    NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in self?.refresh() }
      .store(in: &subscriptions)
    // Recover the fallback even when the session is paused and the engine's
    // elapsed-seconds publisher is silent after a system dismissal.
    stateAuthorizationObserver()
  }

  private func stateAuthorizationObserver() {
    authorizationObserver = Task { [weak self] in
      for await _ in ActivityAuthorizationInfo().activityEnablementUpdates {
        guard !Task.isCancelled else { break }
        self?.refresh()
      }
    }
  }

  private func refresh() {
    guard !stopping else { return }
    needsRefresh = true
    guard worker == nil else { return }
    // @Published emits before the new value is stored. Read the complete
    // engine snapshot on the next main-actor turn, not inside the sink.
    worker = Task { [weak self] in
      guard let self else { return }
      while self.needsRefresh && !self.stopping {
        self.needsRefresh = false
        await self.reconcile()
      }
      self.worker = nil
    }
  }

  private func observe(_ current: Activity<SessionActivityAttributes>) {
    stateObserver?.cancel()
    stateObserver = Task { [weak self] in
      for await _ in current.activityStateUpdates {
        guard !Task.isCancelled else { break }
        self?.refresh()
      }
    }
  }

  private func endCurrent() async {
    stateObserver?.cancel()
    stateObserver = nil
    if let current = activity {
      activity = nil
      await current.end(nil, dismissalPolicy: .immediate)
    }
    setTrayVisible(true)
  }

  private func reconcile() async {
    guard let store else { return }
    let snapshot = store.stateSnapshot
    guard snapshot != nil || store.engineUnavailable else { return }
    let active = store.engineUnavailable ? nil : snapshot?.active

    if !recovered {
      recovered = true
      // A previous process may have crashed. Adopt its matching activity and
      // remove orphaned activities rather than showing duplicate timers.
      for existing in Activity<SessionActivityAttributes>.activities {
        if activity == nil, existing.attributes.sessionID == active?.id,
           existing.activityState == .active || existing.activityState == .stale {
          activity = existing
          attemptedSessionID = existing.attributes.sessionID
          observe(existing)
        } else {
          await existing.end(nil, dismissalPolicy: .immediate)
        }
      }
    }
    guard let active else {
      attemptedSessionID = nil
      await endCurrent()
      return
    }
    if let current = activity, current.attributes.sessionID != active.id {
      await endCurrent()
    }
    guard ActivityAuthorizationInfo().areActivitiesEnabled else {
      await endCurrent()
      // Allow a new request if authorization is restored during this session.
      attemptedSessionID = nil
      return
    }
    if let current = activity, current.activityState == .dismissed || current.activityState == .ended {
      stateObserver?.cancel()
      stateObserver = nil
      activity = nil
      // Respect the user's dismissal. Keep the legacy tray until a new session.
      setTrayVisible(true)
    }

    let resetGeneration = store.timerResetGeneration
    let wasReset = lastResetGeneration.map { $0 != resetGeneration } ?? false
    let motion = SessionMotionState(active)
    let symbol: String
    switch motion {
    case .running: symbol = "timer"
    case .paused: symbol = "pause.circle"
    case .focus: symbol = "scope"
    case .presence: symbol = "person.crop.circle.badge.questionmark"
    case .idle: symbol = "timer"
    }
    let content = SessionActivityContent(
      title: snapshot?.quest(active.quest_id)?.title ?? L("Session"),
      phase: L(motion.rawValue), symbol: symbol, seconds: store.sessionTime.elapsedSeconds,
      counting: active.isCounting, now: Date())
    if let current = activity {
      if wasReset || content.needsUpdate(from: current.content.state) {
        await current.update(ActivityContent(state: content, staleDate: nil))
      }
      lastResetGeneration = resetGeneration
      setTrayVisible(current.activityState != .active && current.activityState != .stale)
      return
    }
    // ActivityKit requires a foreground request. Retry on app activation, but
    // do not repeatedly request a denied/failed or manually dismissed activity.
    guard attemptedSessionID != active.id, NSApp.isActive, !stopping else { return }
    attemptedSessionID = active.id
    do {
      let current = try Activity<SessionActivityAttributes>.request(
        attributes: SessionActivityAttributes(sessionID: active.id),
        content: ActivityContent(state: content, staleDate: nil), pushType: nil)
      activity = current
      lastResetGeneration = resetGeneration
      observe(current)
      setTrayVisible(current.activityState != .active && current.activityState != .stale)
    } catch {
      NSLog("ASCEND Live Activity request failed: %@", error.localizedDescription)
      setTrayVisible(true)
    }
  }

  func stop() async {
    stopping = true
    subscriptions.removeAll()
    authorizationObserver?.cancel()
    stateObserver?.cancel()
    await worker?.value
    await endCurrent()
    for existing in Activity<SessionActivityAttributes>.activities {
      await existing.end(nil, dismissalPolicy: .immediate)
    }
  }
}
#endif
