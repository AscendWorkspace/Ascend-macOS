import AppKit
import SwiftUI
import QuartzCore

// Drawing lives in its own view so frames never invalidate the notes editor or timer text.
struct FocusOrb: NSViewRepresentable {
  let dynamics: OrbDynamics
  let state: SessionMotionState
  let cue: MotionCue?
  let progress: Double
  let animate: Bool
  var interactionBlocked = false
  var compactLauncher = false
  var onSnap: ((CGPoint) -> Void)? = nil
  var onTap: ((CGPoint) -> Void)? = nil
  @Environment(\.colorScheme) private var scheme
  @Environment(\.orbLightningTarget) private var lightningTarget
  @Environment(\.orbScrollTarget) private var scrollTarget

  func makeNSView(context: Context) -> OrbSurface { OrbSurface() }
  func updateNSView(_ view: OrbSurface, context: Context) {
    view.onSnap = onSnap
    view.onTap = onTap
    view.lightningTarget = lightningTarget
    view.scrollTarget = scrollTarget
    view.compactLauncher = compactLauncher
    view.setAccessibilityElement(true)
    view.setAccessibilityRole(.button)
    view.setAccessibilityLabel(L("Open AI chat"))
    view.interactionBlocked = interactionBlocked
    view.configure(dynamics, state, cue, progress, animate, scheme == .dark)
  }
  static func dismantleNSView(_ view: OrbSurface, coordinator: ()) { view.stop() }
}

final class OrbSurface: NSView {
  private var dynamics: OrbDynamics?
  private var state = SessionMotionState.idle
  private var cue: MotionCue?
  private var progress = 0.0
  private var animate = false
  private var dark = false
  private var previousTime = 0.0
  private var timer: Timer?
  private var lightning = OrbLightning()
  var onSnap: ((CGPoint) -> Void)?
  var onTap: ((CGPoint) -> Void)?
  private var clickStarted = 0.0
  private var clickMoved = false
  weak var lightningTarget: OrbLightningTarget?
  weak var scrollTarget: OrbScrollTarget?
  var compactLauncher = false {
    didSet {
      guard oldValue != compactLauncher else { return }
      cancelInteraction()
      // Do not carry dashboard bolts into the compact chat launcher.
      lightning = OrbLightning()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      boltLayers?.clear()
      lightningTarget?.surface?.clear(from: self)
      CATransaction.commit()
      renderFrame(elapsed: 0)
    }
  }
  var interactionBlocked = false {
    didSet {
      guard interactionBlocked != oldValue else { return }
      // Input is reset on both edges of the modal.
      cancelInteraction()
      lightning = OrbLightning()
      if !interactionBlocked, let window {
        refreshCursor(at: convert(window.mouseLocationOutsideOfEventStream, from: nil), force: true)
      }
      renderFrame(elapsed: 0)
    }
  }
  private lazy var metal = OrbMetalRenderer(count: OrbParticle.cloud.count)
  private lazy var fallbackLayer = OrbParticleLayer()
  private var particleLayer: CALayer {
    if let metal { return metal.layer }
    return fallbackLayer
  }
  private var dots = Array(repeating: SIMD4<Float>.zero, count: OrbParticle.cloud.count)
  private var pendingFrame = false
  private var retryScheduled = false
  private var staticRetryCount = 0
  private var projected = Array(repeating: (x: 0.0, y: 0.0, radius: 0.0, alpha: 0.0),
                                count: OrbParticle.cloud.count)
  private var brightness = Array(repeating: 0.0, count: OrbParticle.cloud.count)
  private var anchored = Array(repeating: false, count: OrbParticle.cloud.count)
  private var boltLayers: OrbBoltLayers?
  private var centers = Array(repeating: CGPoint.zero, count: OrbParticle.cloud.count)
  private var nextCenters = Array(repeating: CGPoint.zero, count: OrbParticle.cloud.count)
  private var hasFrame = false
  private var dragCursor: CGPoint?
  private var dragStart: CGPoint?
  private var dragTension = OrbDragTension()
  private var orbTrackingArea: NSTrackingArea?
  private var displayedCursor: NSCursor?
  private static let lightInk = CGColor(gray: 0.99, alpha: 1)
  private static let darkInk = CGColor(gray: 0.07, alpha: 1)
  private static let lightMetalInk = metalInk(lightInk, fallback: 0.99)
  private static let darkMetalInk = metalInk(darkInk, fallback: 0.07)
  private static func metalInk(_ color: CGColor, fallback: Float) -> Float {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let converted = color.converted(to: space, intent: .defaultIntent, options: nil),
          let gray = converted.components?.first else { return fallback }
    return Float(gray)
  }
  private var renderedBounds: CGRect?
  private var now: Double { ProcessInfo.processInfo.systemUptime }

  func configure(_ dynamics: OrbDynamics, _ state: SessionMotionState, _ cue: MotionCue?,
                 _ progress: Double, _ animate: Bool, _ dark: Bool) {
    let first = self.dynamics == nil
    guard first || self.dynamics !== dynamics || self.state != state || self.cue != cue || self.progress != progress ||
      self.animate != animate || self.dark != dark else { return }
    let progressOnly = !first && self.dynamics === dynamics && self.state == state && self.cue == cue &&
      self.animate == animate && self.dark == dark
    self.dynamics = dynamics
    self.state = state
    self.cue = cue
    self.progress = progress
    self.animate = animate
    self.dark = dark
    staticRetryCount = 0
    if !animate || (first && state != .running) { dynamics.parameters = OrbParameters(state) }
    schedule()
    if !(progressOnly && animate && (timer != nil || window?.occlusionState.contains(.visible) == false)) {
      renderFrame(elapsed: 0)
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    NotificationCenter.default.removeObserver(self)
    if let window {
      NotificationCenter.default.addObserver(self, selector: #selector(schedule),
        name: NSWindow.didChangeOcclusionStateNotification, object: window)
      NotificationCenter.default.addObserver(self, selector: #selector(schedule),
        name: .NSProcessInfoPowerStateDidChange, object: nil)
      NotificationCenter.default.addObserver(self, selector: #selector(cancelInteraction),
        name: NSWindow.didResignKeyNotification, object: window)
    }
    schedule()
    renderFrame(elapsed: 0)
  }

  override func viewDidHide() {
    super.viewDidHide()
    // Hiding an ancestor does not change the window's occlusion state.
    schedule()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    schedule()
    renderFrame(elapsed: 0)
  }

  override func layout() {
    super.layout()
    if renderedBounds != bounds { renderFrame(elapsed: 0) }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    renderFrame(elapsed: 0)
  }

  @objc private func schedule() {
    let visible = window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
    let time = now
    guard animate, visible else {
      if timer != nil { stop() }
      if visible && pendingFrame {
        staticRetryCount = 0
        renderFrame(elapsed: 0)
      }
      return
    }
    let interval = 1.0 / (ProcessInfo.processInfo.isLowPowerModeEnabled ? 15.0 : 30.0)
    guard timer?.timeInterval != interval else { return }
    timer?.invalidate()
    previousTime = time
    let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.frameTick() }
    }
    timer.tolerance = interval * 0.12
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  private func frameTick() {
    let time = now
    let elapsed = time - previousTime
    dynamics?.step(toward: state, elapsed: elapsed)
    previousTime = time
    if dragCursor != nil && (window?.isKeyWindow != true || (NSEvent.pressedMouseButtons & 1 == 0 && now - clickStarted > 0.6)) {
      cancelInteraction()
    }
    renderFrame(elapsed: elapsed)
  }

  private func performHaptic(_ pulse: OrbHapticCadence.Pulse) {
    let pattern: NSHapticFeedbackManager.FeedbackPattern
    switch pulse {
    case .generic: pattern = .generic
    case .alignment: pattern = .alignment
    case .levelChange: pattern = .levelChange
    }
    NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
  }

  private func containsParticle(near point: CGPoint) -> Bool {
    hasFrame && OrbHitTest.contains(point, in: visibleRect, centers: centers)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let orbTrackingArea { removeTrackingArea(orbTrackingArea) }
    let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
      .mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .enabledDuringMouseDrag], owner: self, userInfo: nil)
    addTrackingArea(area)
    orbTrackingArea = area
  }

  private func refreshCursor(at point: CGPoint, force: Bool = false, onParticle: Bool? = nil) {
    let desired: NSCursor? = if compactLauncher && !interactionBlocked && onTap != nil && visibleRect.contains(point) && window?.isKeyWindow == true {
      .pointingHand
    } else if dragCursor != nil && !dragTension.broken {
      .closedHand
    } else if !interactionBlocked && (onTap != nil || (animate && timer != nil)) && window?.isKeyWindow == true && (onParticle ?? containsParticle(near: point)) {
      .openHand
    } else { nil }
    if let desired {
      if force || displayedCursor !== desired { desired.set() }
    } else if displayedCursor != nil || force {
      NSCursor.arrow.set()
    }
    displayedCursor = desired
  }

  override func cursorUpdate(with event: NSEvent) {
    refreshCursor(at: convert(event.locationInWindow, from: nil), force: true)
  }
  override func mouseEntered(with event: NSEvent) {
    refreshCursor(at: convert(event.locationInWindow, from: nil), force: true)
  }
  override func mouseMoved(with event: NSEvent) {
    refreshCursor(at: convert(event.locationInWindow, from: nil))
  }
  override func mouseExited(with event: NSEvent) {
    refreshCursor(at: convert(event.locationInWindow, from: nil))
  }

  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    guard !interactionBlocked, (onTap != nil || (animate && timer != nil)),
          (compactLauncher && bounds.contains(point)) || containsParticle(near: point) || (onTap != nil && hypot(point.x - bounds.midX, point.y - bounds.midY) <= min(bounds.width, bounds.height) * 0.40) else {
      super.mouseDown(with: event); return
    }
    // A previous drag must never own the next mouse-down.
    cancelInteraction()
    clickStarted = now
    clickMoved = false
    dragStart = point
    dragCursor = point
    dragTension = OrbDragTension()
    refreshCursor(at: point, force: true)
    renderFrame(elapsed: 0)
  }

  override func mouseDragged(with event: NSEvent) {
    guard dragCursor != nil, let start = dragStart else { super.mouseDragged(with: event); return }
    guard window?.isKeyWindow == true, NSEvent.pressedMouseButtons & 1 != 0 else {
      cancelInteraction(); return
    }
    // AppKit continues sending drag events to the original view outside its bounds.
    let point = convert(event.locationInWindow, from: nil)
    dragCursor = point
    if hypot(point.x - start.x, point.y - start.y) > 7 { clickMoved = true }
    guard !compactLauncher, animate, timer != nil else { return }
    let wasBroken = dragTension.broken
    if let pulse = dragTension.move(distance: hypot(point.x - start.x, point.y - start.y), at: now) {
      performHaptic(pulse)
    }
    if !wasBroken && dragTension.broken {
      // End the tethers immediately; the panel owns the only snap animation.
      lightning = OrbLightning()
      refreshCursor(at: point, force: true)
      renderFrame(elapsed: 0)
      onSnap?(event.locationInWindow)
    }
  }

  override func mouseUp(with event: NSEvent) {
    guard dragCursor != nil, let start = dragStart else { super.mouseUp(with: event); return }
    let point = convert(event.locationInWindow, from: nil)
    let tapped = !interactionBlocked && !dragTension.broken && !clickMoved && now - clickStarted < 0.5 && hypot(point.x - start.x, point.y - start.y) <= 7
    cancelInteraction()
    refreshCursor(at: convert(event.locationInWindow, from: nil))
    renderFrame(elapsed: 0)
    if tapped { onTap?(event.locationInWindow) }
  }

  override func scrollWheel(with event: NSEvent) {
    if !compactLauncher, let scroll = scrollTarget?.scroll { scroll.scrollWheel(with: event) }
    else { super.scrollWheel(with: event) }
  }

  override func accessibilityPerformPress() -> Bool {
    guard !interactionBlocked, let onTap else { return false }
    onTap(convert(CGPoint(x: bounds.midX, y: bounds.midY), to: nil))
    return true
  }

  @objc private func cancelInteraction() {
    dragCursor = nil
    dragStart = nil
    dragTension = OrbDragTension()
    if displayedCursor != nil { NSCursor.arrow.set(); displayedCursor = nil }
  }

  func stop() {
    timer?.invalidate(); timer = nil
    cancelInteraction()
    lightning = OrbLightning()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    boltLayers?.clear()
    lightningTarget?.surface?.clear(from: self)
    CATransaction.commit()
  }
  isolated deinit { timer?.invalidate(); NotificationCenter.default.removeObserver(self) }

  private func ensureLayers() {
    guard particleLayer.superlayer == nil else { return }
    wantsLayer = true
    if #available(macOS 14.0, *) { clipsToBounds = false }
    guard let root = layer else { return }
    root.masksToBounds = false
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    boltLayers = OrbBoltLayers(in: root)
    particleLayer.contentsScale = window?.backingScaleFactor ?? 1
    particleLayer.isOpaque = false
    root.addSublayer(particleLayer)
    CATransaction.commit()
  }

  private func retryStaticFrame() {
    pendingFrame = true
    guard timer == nil, !retryScheduled, staticRetryCount < 3 else { return }
    staticRetryCount += 1
    retryScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
      guard let self else { return }
      self.retryScheduled = false
      if self.pendingFrame, self.timer == nil, self.window?.occlusionState.contains(.visible) == true,
         !self.isHiddenOrHasHiddenAncestor {
        self.renderFrame(elapsed: 0)
      }
    }
  }

  private func renderFrame(elapsed: Double) {
    guard let dynamics, bounds.width > 0, bounds.height > 0 else { return }
    guard let window, window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor else {
      pendingFrame = true
      return
    }
    ensureLayers()
    guard particleLayer.superlayer != nil else { return }
    let phase = dynamics.phase, cosine = cos(phase), sine = sin(phase)
    let deformation = animate ? dynamics.deformation : .neutral
    var pulse = 0.0
    var wavePhase = 0.0
    if animate, let cue {
      let age = min(1, max(0, (now - cue.time) / 1.2))
      wavePhase = 2 * .pi * age
      let envelope = pow(sin(.pi * age), 2)
      switch cue.effect {
      case .completed, .planReached: pulse = envelope
      case .started, .resumed: pulse = envelope * 0.38
      case .reset: pulse = -envelope * 0.42
      case .cancelled: break
      }
    }
    // Reuse the same storage and preserve the original particle index for lightning.
    let parameters = dynamics.parameters
    let projection = OrbProjection(phase: phase, cosine: cosine, sine: sine,
      parameters: parameters, pulse: pulse, wavePhase: wavePhase, progress: progress,
      deformation: deformation)
    var extent = 1.0
    for i in OrbParticle.cloud.indices {
      let point = OrbParticle.cloud[i].project(projection)
      projected[i] = point
      brightness[i] = point.alpha
      extent = max(extent, max(abs(point.x), abs(point.y)) + point.radius / 89)
    }
    // Fit the changing silhouette inside its view without changing the surrounding layout.
    let size = min(bounds.width, bounds.height) * min(0.405, 0.48 / extent)
    let midX = bounds.midX, midY = bounds.midY
    for i in projected.indices {
      let point = projected[i]
      nextCenters[i] = CGPoint(x: midX + point.x * size, y: midY + point.y * size)
    }
    let mouse: CGPoint? = window.isKeyWindow ? convert(window.mouseLocationOutsideOfEventStream, from: nil) : nil
    let mouseOnParticle = mouse.map { OrbHitTest.contains($0, in: visibleRect, centers: nextCenters) } ?? false
    var bolts: [OrbBoltFrame] = []
    if !compactLauncher, animate, timer != nil, !dragTension.broken, !interactionBlocked {
      let cursor = dragCursor ?? (mouseOnParticle ? mouse : nil)
      bolts = lightning.advance(elapsed: elapsed, cursor: cursor, points: nextCenters,
                                 brightness: brightness, holding: dragCursor != nil)
    }
    let color = dark ? Self.lightInk : Self.darkInk
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    // Keep radius, 12-step palette, source emphasis and the original index order.
    let backingScale = window.backingScaleFactor
    for bolt in bolts where bolt.opacity > 0.005 {
      anchored[bolt.sourceID] = true
      if let secondary = bolt.secondaryID { anchored[secondary] = true }
    }
    for i in projected.indices {
      let point = projected[i]
      let isAnchor = anchored[i]
      let r = point.radius * size / 89 * (isAnchor ? 1.28 : 1)
      let alpha = (Double(Int((point.alpha * 11).rounded())) + 1) / 12
      dots[i] = SIMD4(Float(nextCenters[i].x - bounds.minX), Float(nextCenters[i].y - bounds.minY),
                      Float(r), Float(isAnchor ? max(alpha, 0.86) : alpha))
      anchored[i] = false
    }
    if let metal {
      guard metal.render(dots, bounds: bounds, scale: backingScale,
                         ink: dark ? Self.lightMetalInk : Self.darkMetalInk) else {
        CATransaction.commit()
        retryStaticFrame()
        return
      }
    } else {
      if fallbackLayer.frame != bounds { fallbackLayer.frame = bounds }
      if fallbackLayer.contentsScale != backingScale { fallbackLayer.contentsScale = backingScale }
      fallbackLayer.ink = color
      // Keep independent storage so assigning the next frame does not force COW.
      for i in dots.indices { fallbackLayer.dots[i] = dots[i] }
      fallbackLayer.setNeedsDisplay()
    }
    swap(&centers, &nextCenters)
    hasFrame = true
    pendingFrame = false
    staticRetryCount = 0
    renderedBounds = bounds
    if let mouse, visibleRect.contains(mouse) || displayedCursor != nil || dragCursor != nil {
      refreshCursor(at: mouse, onParticle: mouseOnParticle)
    }
    if let overlay = lightningTarget?.surface, overlay.window === window {
      // A held or releasing tether belongs above the whole workspace, outside its scroll views.
      boltLayers?.render(bolts.filter { !$0.isTether }, color: color, bounds: bounds)
      overlay.render(bolts.filter(\.isTether), color: color, from: self)
    } else {
      boltLayers?.render(bolts, color: color, bounds: bounds)
    }
    CATransaction.commit()
  }
}

@MainActor final class OrbLightningTarget {
  weak var surface: OrbLightningSurface?
}

private struct OrbLightningTargetKey: EnvironmentKey {
  static let defaultValue: OrbLightningTarget? = nil
}

extension EnvironmentValues {
  var orbLightningTarget: OrbLightningTarget? {
    get { self[OrbLightningTargetKey.self] }
    set { self[OrbLightningTargetKey.self] = newValue }
  }
}

struct OrbLightningOverlay: NSViewRepresentable {
  let target: OrbLightningTarget

  func makeNSView(context: Context) -> OrbLightningSurface {
    let surface = OrbLightningSurface()
    surface.wantsLayer = true
    target.surface = surface
    return surface
  }

  func updateNSView(_ surface: OrbLightningSurface, context: Context) {
    target.surface = surface
  }
}

final class OrbLightningSurface: NSView {
  private weak var source: OrbSurface?
  private var bolts: OrbBoltLayers?

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func render(_ frames: [OrbBoltFrame], color: CGColor, from source: OrbSurface) {
    guard !frames.isEmpty else { clear(from: source); return }
    guard let layer else { return }
    if bolts == nil { bolts = OrbBoltLayers(in: layer) }
    self.source = source
    bolts?.render(frames, color: color, bounds: bounds) { source.convert($0, to: self) }
  }

  func clear(from source: OrbSurface) {
    guard self.source === source else { return }
    bolts?.clear()
    self.source = nil
  }
}

private final class OrbBoltLayers {
  private let pairs: [(halo: CAShapeLayer, core: CAShapeLayer)]

  init(in root: CALayer) {
    pairs = (0..<OrbLightning.maximumBolts).map { _ in
      let halo = CAShapeLayer(), core = CAShapeLayer()
      for shape in [halo, core] {
        shape.fillColor = nil
        shape.lineCap = .round
        shape.lineJoin = .round
        shape.isHidden = true
        root.addSublayer(shape)
      }
      halo.lineWidth = 3
      core.lineWidth = 0.85
      return (halo, core)
    }
  }

  func clear() {
    for pair in pairs {
      pair.halo.isHidden = true
      pair.core.isHidden = true
    }
  }

  func render(_ frames: [OrbBoltFrame], color: CGColor, bounds: CGRect,
              convert: (CGPoint) -> CGPoint = { $0 }) {
    for (i, pair) in pairs.enumerated() {
      guard i < frames.count, frames[i].opacity > 0.005 else {
        if !pair.halo.isHidden { pair.halo.isHidden = true }
        if !pair.core.isHidden { pair.core.isHidden = true }
        continue
      }
      let bolt = frames[i]
      let path = CGMutablePath()
      path.addLines(between: bolt.vertices.map(convert))
      for shape in [pair.halo, pair.core] {
        if shape.frame != bounds { shape.frame = bounds }
        shape.path = path
        if shape.strokeColor != color { shape.strokeColor = color }
        if shape.isHidden { shape.isHidden = false }
      }
      pair.halo.opacity = Float(bolt.opacity * 0.13)
      pair.core.opacity = Float(bolt.opacity * 0.70)
    }
  }
}

// Compatibility path if Metal device or pipeline creation fails.
private final class OrbParticleLayer: CALayer {
  var dots = Array(repeating: SIMD4<Float>.zero, count: OrbParticle.cloud.count)
  var ink = CGColor(gray: 0.07, alpha: 1)

  override func draw(in ctx: CGContext) {
    ctx.clear(bounds)
    ctx.setFillColor(ink)
    var previousAlpha: CGFloat = -1
    for dot in dots {
      let alpha = CGFloat(dot.w), r = CGFloat(dot.z)
      if alpha != previousAlpha {
        ctx.setAlpha(alpha)
        previousAlpha = alpha
      }
      ctx.fillEllipse(in: CGRect(x: CGFloat(dot.x) - r, y: CGFloat(dot.y) - r,
                                 width: 2 * r, height: 2 * r))
    }
  }
}

// A separate, noninteractive surface above the glass panel. Convert the actual
// rupture location from AppKit window coordinates into this surface's bounds.
struct OrbPanelParticleView: NSViewRepresentable {
  @Environment(\.colorScheme) private var scheme
  let launch: OrbPanelLaunch?
  let press: OrbGlassPress
  var ai = false

  func makeNSView(context: Context) -> OrbPanelParticleSurface {
    let view = OrbPanelParticleSurface()
    view.wantsLayer = true
    return view
  }
  func updateNSView(_ view: OrbPanelParticleSurface, context: Context) { view.configure(launch, press: press, dark: scheme == .dark, ai: ai) }
  static func dismantleNSView(_ view: OrbPanelParticleSurface, coordinator: ()) { view.configure(nil, press: OrbGlassPress(), dark: false) }
}

final class OrbPanelParticleSurface: NSView {
  private var launch: OrbPanelLaunch?
  private var started = 0.0
  private var press = OrbGlassPress()
  private var dark = false
  private var timer: Timer?
  private var effect: OrbPanelSparks?
  private var lastBounds: CGRect?
  private var ai = false
  override var isFlipped: Bool { true }
  override var isOpaque: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func configure(_ next: OrbPanelLaunch?, press: OrbGlassPress, dark: Bool, ai: Bool = false) {
    self.press = press
    if self.ai != ai { self.ai = ai; effect = nil; lastBounds = nil; needsDisplay = true }
    if self.dark != dark {
      self.dark = dark
      needsDisplay = true
    }
    guard launch?.id != next?.id else { return }
    timer?.invalidate()
    timer = nil
    launch = next
    effect = nil
    lastBounds = nil
    needsDisplay = true
    guard let next else { return }
    started = next.started
    let interval = 1.0 / (ProcessInfo.processInfo.isLowPowerModeEnabled ? 30.0 : 60.0)
    let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.advancePanelSparks() }
    }
    timer.tolerance = interval * 0.10
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  private func advancePanelSparks() {
    if ProcessInfo.processInfo.systemUptime - started >= OrbPanelSparks.duration {
      // Retain the launch identity until dismissal to avoid replaying the burst.
      timer?.invalidate()
      timer = nil
      effect = nil
    }
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    ctx.clear(dirtyRect)
    guard let launch, timer != nil, window != nil, bounds.width > 0, bounds.height > 0 else { return }
    let panel = OrbPanelGeometry.rect(in: bounds.size, ai: ai)
    if effect == nil || lastBounds != bounds {
      effect = OrbPanelSparks(source: convert(launch.windowPoint, from: nil), panel: panel)
      lastBounds = bounds
    }
    let now = ProcessInfo.processInfo.systemUptime
    let age = now - started
    let glass = OrbGlassFrame(panel: panel, age: age, press: press.value(at: now), animated: true)
    let sparks = effect?.frame(at: age, glass: glass) ?? []
    // Keep streaks outside the card, including if the rupture occurs behind it.
    let clip = CGMutablePath()
    clip.addRect(bounds)
    clip.addPath(glass.path(inset: 0.65))
    ctx.saveGState()
    ctx.addPath(clip)
    ctx.clip(using: .evenOdd)
    let ink = CGColor(gray: dark ? 0.94 : 0.32, alpha: 1)
    ctx.setStrokeColor(ink)
    ctx.setFillColor(ink)
    ctx.setLineCap(.round)
    for spark in sparks {
      guard let head = spark.trail.last, spark.opacity > 0 else { continue }
      for i in 1..<spark.trail.count {
        let t = Double(i) / Double(spark.trail.count - 1)
        ctx.setAlpha(spark.opacity * t * t * 0.82)
        ctx.setLineWidth(max(0.25, spark.radius * (0.50 + 0.75 * t)))
        ctx.move(to: spark.trail[i - 1])
        ctx.addLine(to: spark.trail[i])
        ctx.strokePath()
      }
      ctx.setAlpha(spark.opacity)
      let r = spark.radius
      ctx.fillEllipse(in: CGRect(x: head.x - r, y: head.y - r, width: 2 * r, height: 2 * r))
    }
    ctx.restoreGState()
  }

  isolated deinit { timer?.invalidate() }
}
