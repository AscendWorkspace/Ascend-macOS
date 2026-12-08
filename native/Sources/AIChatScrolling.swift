import SwiftUI
import AppKit

// Scroll tracking stays in AppKit, not in SwiftUI @State. A wheel/trackpad
// gesture must never cause the entire chat to be rebuilt or fight auto-follow.
@MainActor final class AIChatScrollController {
  private var positioned = false
  private var dirty = true
  private var followLatest = true
  private var pending: DispatchWorkItem?
  private var settling: DispatchWorkItem?
  private var programmatic = false
  private var liveScroll = false
  private var previousOrigin: CGPoint?
  private var previousExtent: CGSize?
  private var previousViewport: CGSize?

  func show(_ proxy: ScrollViewProxy, reduceMotion: Bool) {
    guard dirty && followLatest else { return }
    schedule(proxy, animated: positioned && !reduceMotion)
  }
  func changed(_ proxy: ScrollViewProxy, visible: Bool, reduceMotion: Bool) {
    dirty = true
    if visible && followLatest && !liveScroll { schedule(proxy, animated: positioned && !reduceMotion) }
  }
  func followNewMessage() { followLatest = true; dirty = true }
  func hide() {
    if pending != nil { dirty = true }
    cancelProgrammatic()
    liveScroll = false
  }
  func reset() {
    hide()
    positioned = false; dirty = true; followLatest = true
    previousOrigin = nil; previousExtent = nil; previousViewport = nil
  }
  private func schedule(_ proxy: ScrollViewProxy, animated: Bool) {
    cancelProgrammatic()
    // One scroll per completed layout, not one scroll per geometry update.
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.followLatest, !self.liveScroll else { return }
      self.pending = nil
      self.positioned = true
      self.dirty = false
      self.programmatic = true
      if animated {
        withAnimation(.easeOut(duration: 0.22)) { proxy.scrollTo("ai-bottom", anchor: .bottom) }
      } else {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { proxy.scrollTo("ai-bottom", anchor: .bottom) }
      }
      let settle = DispatchWorkItem { [weak self] in
        self?.programmatic = false
        self?.settling = nil
      }
      self.settling = settle
      DispatchQueue.main.asyncAfter(deadline: .now() + (animated ? 0.30 : 0.12), execute: settle)
    }
    pending = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.025, execute: work)
  }
  private func cancelProgrammatic() {
    pending?.cancel(); pending = nil
    settling?.cancel(); settling = nil
    programmatic = false
  }
  func beginUserScroll(_ scroll: NSScrollView) {
    cancelProgrammatic()
    liveScroll = true
    sample(scroll, userInitiated: true)
  }
  func endUserScroll(_ scroll: NSScrollView) {
    sample(scroll, userInitiated: true)
    liveScroll = false
  }
  func sample(_ scroll: NSScrollView, userInitiated: Bool = false) {
    guard let document = scroll.documentView else { return }
    let rect = scroll.documentVisibleRect
    let extent = document.bounds.size
    let stableLayout = previousExtent == extent && previousViewport == rect.size
    let moved = previousOrigin != rect.origin
    previousExtent = extent; previousViewport = rect.size; previousOrigin = rect.origin
    guard positioned, userInitiated || liveScroll || (!programmatic && pending == nil && stableLayout && moved) else { return }
    let distance = document.isFlipped ? document.bounds.maxY - rect.maxY : rect.minY - document.bounds.minY
    followLatest = distance <= 64
    if !followLatest { cancelProgrammatic() }
  }
}

struct AIChatScrollProbe: NSViewRepresentable {
  let controller: AIChatScrollController
  func makeNSView(context: Context) -> AIChatClipProbe {
    let view = AIChatClipProbe(); view.controller = controller; return view
  }
  func updateNSView(_ view: AIChatClipProbe, context: Context) { view.controller = controller }
  static func dismantleNSView(_ view: AIChatClipProbe, coordinator: ()) { view.stop() }
}

final class AIChatClipProbe: NSView {
  weak var controller: AIChatScrollController?
  private weak var observedScroll: NSScrollView?
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { stop() } else { DispatchQueue.main.async { [weak self] in self?.bind() } }
  }
  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    DispatchQueue.main.async { [weak self] in self?.bind() }
  }
  private func bind() {
    guard window != nil, let scroll = enclosingScrollView, observedScroll !== scroll else { return }
    stop()
    observedScroll = scroll
    // The shared WorkspaceScrollView owns scrollbar styling.
    let clip = scroll.contentView
    clip.postsBoundsChangedNotifications = true
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(positionChanged), name: NSView.boundsDidChangeNotification, object: clip)
    center.addObserver(self, selector: #selector(scrollStarted), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    center.addObserver(self, selector: #selector(scrollEnded), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    controller?.sample(scroll)
  }

  @objc private func positionChanged(_ notification: Notification) {
    if let scroll = observedScroll { controller?.sample(scroll) }
  }
  @objc private func scrollStarted(_ notification: Notification) {
    if let scroll = observedScroll { controller?.beginUserScroll(scroll) }
  }
  @objc private func scrollEnded(_ notification: Notification) {
    if let scroll = observedScroll { controller?.endUserScroll(scroll) }
  }

  func stop() {
    NotificationCenter.default.removeObserver(self)
    observedScroll = nil
  }
}
