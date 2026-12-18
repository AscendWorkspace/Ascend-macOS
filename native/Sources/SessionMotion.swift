import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum SessionMotionState: String {
  case idle = "Ready", running = "In progress", paused = "Paused"
  case focus = "Waiting for focus", presence = "Waiting for presence"

  init(_ active: ActiveSession?) {
    guard let active else { self = .idle; return }
    if active.isCounting { self = .running }
    else if !active.running { self = .paused }
    else if active.focus_confirmed == false { self = .focus }
    else { self = .presence }
  }
}

enum SessionEffect { case started, resumed, planReached, reset, completed, cancelled }

struct MotionCue: Equatable {
  let effect: SessionEffect
  let time: TimeInterval
  let sessionID: String
}

struct SessionEvents {
  private var reachedPlan = false

  // Only called after applying a successful full or compact engine response.
  mutating func confirm(_ command: String, previous: ActiveSession?, active: ActiveSession?,
                        plan: Double, savedID: String?, now: TimeInterval) -> MotionCue? {
    let fraction = sessionFraction(active?.elapsed_seconds ?? 0, plan: plan)
    let replaced = previous?.id != active?.id
    let crossed = fraction >= 1 && !reachedPlan
    if replaced || command == "confirm_import" { reachedPlan = fraction >= 1 }
    if crossed { reachedPlan = true }

    let effect: SessionEffect
    switch command {
    case "load", "confirm_import": return nil
    case "complete":
      guard savedID != nil else { return nil }
      effect = .completed
    case "discard_session" where previous != nil && active == nil: effect = .cancelled
    case "reset_timer" where active != nil: effect = .reset
    case "start" where replaced && active != nil: effect = .started
    default:
      guard !replaced, let active else { return nil }
      if crossed { effect = .planReached }
      else if active.isCounting && previous?.isCounting == false { effect = .resumed }
      else { return nil }
    }
    guard let id = savedID ?? active?.id ?? previous?.id else { return nil }
    return MotionCue(effect: effect, time: now, sessionID: id)
  }
}

func sessionFraction(_ seconds: Int, plan: Double) -> Double {
  guard plan.isFinite, plan > 0 else { return 0 }
  return min(1, max(0, Double(seconds) / plan))
}

func sessionClock(_ seconds: Int) -> String {
  let time = max(0, seconds)
  func pair(_ n: Int) -> String { n < 10 ? "0\(n)" : String(n) }
  return pair(time / 3600) + ":" + pair(time / 60 % 60) + ":" + pair(time % 60)
}

/// Menu-bar and panel clocks use hours:minutes, rounded down, never seconds.
/// The dashboard clock and particle simulation retain their second precision.
func menuBarDuration(_ seconds: Int) -> String {
  String(sessionClock(seconds).dropLast(3))
}

func menuBarClock(_ active: ActiveSession?, seconds: Int) -> String {
  guard active != nil else { return "00:00" }
  return menuBarDuration(seconds)
}

/// The status item accepts clicks all the way to the top edge of its display.
/// Its NSView bounds alone may exclude that menu-bar margin.
func menuBarStatusHit(_ point: CGPoint, button: CGRect, screenTop: CGFloat) -> Bool {
  let tolerance: CGFloat = 1
  return point.x >= button.minX - tolerance && point.x <= button.maxX + tolerance
    && point.y >= button.minY && point.y <= max(button.maxY, screenTop) + tolerance
}

/// The same physical mouse-down must not both dismiss and toggle the panel.
/// Global monitors can also deliver an older event after a newer status action.
struct MenuBarClickRouting {
  private var lastStatusAction = -TimeInterval.infinity
  private var lastOutsideDismissal = -TimeInterval.infinity

  mutating func acceptStatusAction(at timestamp: TimeInterval) -> Bool {
    guard timestamp > lastStatusAction else { return false }
    lastStatusAction = timestamp
    return timestamp > lastOutsideDismissal
  }

  mutating func acceptOutsideDismissal(at timestamp: TimeInterval) -> Bool {
    guard timestamp > max(lastStatusAction, lastOutsideDismissal) else { return false }
    lastOutsideDismissal = timestamp
    return true
  }
}

struct OrbParameters {
  var velocity: Double
  var amplitude: Double
  var opacity: Double
  var scale: Double

  init(_ state: SessionMotionState) {
    switch state {
    case .idle: (velocity, amplitude, opacity, scale) = (0.055, 0.085, 0.73, 0.94)
    case .running: (velocity, amplitude, opacity, scale) = (0.19, 0.14, 1, 1)
    case .paused: (velocity, amplitude, opacity, scale) = (0.09, 0.075, 0.64, 0.92)
    case .focus: (velocity, amplitude, opacity, scale) = (0.10, 0.12, 0.60, 0.85)
    case .presence: (velocity, amplitude, opacity, scale) = (0.08, 0.055, 0.52, 0.89)
    }
  }

  mutating func approach(_ target: Self, alpha: Double) {
    velocity += (target.velocity - velocity) * alpha
    amplitude += (target.amplitude - amplitude) * alpha
    opacity += (target.opacity - opacity) * alpha
    scale += (target.scale - scale) * alpha
  }
}

// A smooth directional pull in screen space, independent of the sphere's rotation.
struct OrbDeformation {
  let cosine: Double
  let sine: Double
  let stretch: Double

  static let neutral = Self(cosine: 1, sine: 0, stretch: 0)

  func apply(x: Double, y: Double) -> (x: Double, y: Double) {
    let along = x * cosine + y * sine
    let across = -x * sine + y * cosine
    // Pull the leading edge more strongly while slightly compressing the other axis.
    let pulled = along * (1 + stretch * (0.65 + 0.35 * min(1, max(-1, along)))) + stretch * 0.10
    let squeezed = across * (1 - 0.36 * stretch)
    return (pulled * cosine - squeezed * sine, pulled * sine + squeezed * cosine)
  }
}

// Shared by Today and Focus. Advancing this clock never publishes application state.
final class OrbDynamics {
  var parameters = OrbParameters(.idle)
  private(set) var phase = 0.37

  private var fromAngle = Double.random(in: 0...(2 * .pi))
  private var toAngle = 0.0
  private var fromStretch = 0.0
  private var toStretch = 0.0
  private var segmentElapsed = 0.0
  private var segmentDuration = 1.0

  init() { chooseTarget() }

  private func chooseTarget() {
    let turn = Double.random(in: 0.8...2.8) * (Bool.random() ? 1 : -1)
    toAngle = fromAngle + turn
    toStretch = Double.random(in: 0.10...0.23)
    segmentDuration = Double.random(in: 2.0...4.2)
  }

  var deformation: OrbDeformation {
    let t = min(1, segmentElapsed / segmentDuration)
    // Quintic easing keeps both velocity and acceleration continuous at each target.
    let blend = t * t * t * (t * (t * 6 - 15) + 10)
    let angle = fromAngle + (toAngle - fromAngle) * blend
    let stretch = fromStretch + (toStretch - fromStretch) * blend
    return OrbDeformation(cosine: cos(angle), sine: sin(angle), stretch: stretch)
  }

  func step(toward state: SessionMotionState, elapsed: Double) {
    let dt = elapsed.isFinite ? min(0.08, max(0, elapsed)) : 0
    parameters.approach(OrbParameters(state), alpha: 1 - exp(-dt / (state == .running ? 0.16 : 0.12)))
    phase += parameters.velocity * dt
    // Use the interpolated rotation rate to slow the directional pull at rest as well.
    segmentElapsed += dt * min(1, parameters.velocity / 0.19)
    if segmentElapsed >= segmentDuration {
      segmentElapsed -= segmentDuration
      fromAngle = toAngle.truncatingRemainder(dividingBy: 2 * .pi)
      fromStretch = toStretch
      chooseTarget()
    }
  }
}

// Trigonometric terms shared across all particles are evaluated once per frame.
struct OrbProjection {
  let cosine, sine: Double
  let waveCos, waveSin, phaseCos, phaseSin, pulseCos, pulseSin, contourCos, contourSin: Double
  let parameters: OrbParameters
  let pulse: Double
  let deformation: OrbDeformation

  init(phase: Double, cosine: Double, sine: Double, parameters: OrbParameters,
       pulse: Double, wavePhase: Double, progress: Double, deformation: OrbDeformation) {
    self.cosine = cosine; self.sine = sine
    waveCos = cos(phase * 1.7); waveSin = sin(phase * 1.7)
    phaseCos = cosine; phaseSin = sine
    pulseCos = cos(wavePhase); pulseSin = sin(wavePhase)
    let contourPhase = phase * (1 + progress * 0.12)
    contourCos = cos(contourPhase); contourSin = sin(contourPhase)
    self.parameters = parameters; self.pulse = pulse; self.deformation = deformation
  }
}

struct OrbParticle {
  let x, y, z, radius, brightness, ripple: Double
  private let rippleSin, rippleCos, latitudeSin, latitudeCos, contourSin, contourCos: Double

  init(x: Double, y: Double, z: Double, radius: Double, brightness: Double, ripple: Double) {
    self.x = x; self.y = y; self.z = z; self.radius = radius
    self.brightness = brightness; self.ripple = ripple
    rippleSin = sin(ripple); rippleCos = cos(ripple)
    latitudeSin = sin(5 * y); latitudeCos = cos(5 * y)
    contourSin = sin(ripple * 2); contourCos = cos(ripple * 2)
  }

  static let cloud: [Self] = (0..<1800).map { i in
    let n = Double(i)
    let y = 1 - 2 * (n + 0.5) / 1800
    let ring = sqrt(1 - y * y)
    let theta = n * .pi * (3 - sqrt(5.0))
    let variation = sin(n * 78.233) * 43758.5453
    let grain = variation - floor(variation)
    let twist = theta + 0.48 * sin(4.5 * y) + 0.018 * (grain - 0.5)
    let x = cos(twist) * ring, z = sin(twist) * ring
    let fold = 1 + 0.085 * sin(4 * y + 2.8 * x) + 0.035 * cos(5 * z - 2 * y)
    return Self(x: x * fold, y: y, z: z * fold, radius: 0.49 + grain * 0.53,
                brightness: 0.64 + grain * 0.36, ripple: 4 * x + 3.2 * y - 2 * z)
  }

  func project(phase: Double, cosine: Double, sine: Double, parameters p: OrbParameters,
               pulse: Double, wavePhase: Double = 0, progress: Double,
               deformation: OrbDeformation = .neutral) -> (x: Double, y: Double, radius: Double, alpha: Double) {
    project(OrbProjection(phase: phase, cosine: cosine, sine: sine, parameters: p,
      pulse: pulse, wavePhase: wavePhase, progress: progress, deformation: deformation))
  }

  func project(_ frame: OrbProjection) -> (x: Double, y: Double, radius: Double, alpha: Double) {
    let p = frame.parameters, pulse = frame.pulse
    let wave = rippleSin * frame.waveCos + rippleCos * frame.waveSin
    let latitude = latitudeCos * frame.phaseCos + latitudeSin * frame.phaseSin
    let pulseWave = rippleSin * frame.pulseCos - rippleCos * frame.pulseSin
    let shell = p.scale * (1 + p.amplitude * (wave + 0.43 * latitude) +
      pulse * (0.055 + 0.046 * pulseWave))
    let depth = z * frame.cosine - x * frame.sine
    let perspective = 3.8 / (3.8 - depth * shell)
    let longitude = x * frame.cosine + z * frame.sine
    let near = (1 + depth) * 0.5
    let contour = 0.84 + 0.16 * (contourSin * frame.contourCos - contourCos * frame.contourSin)
    let position = frame.deformation.apply(x: (longitude + 0.10 * y) * shell * perspective,
                                     y: (y * 0.92 - 0.09 * longitude) * shell * perspective)
    return (position.x, position.y,
            radius * (0.61 + 0.55 * near) * perspective,
            min(1, max(0, brightness * contour * (0.12 + 0.88 * near * near) * p.opacity + pulse * 0.12)))
  }
}


// Keep the text at the original centered-row position, but center the orb in
// the space between the card's left edge and the start of the text.
func dashboardOrbPositions(width: CGFloat, orbSize: CGFloat, textWidth: CGFloat,
                           inset: CGFloat) -> (orbCenter: CGFloat, textStart: CGFloat) {
  let spare = max(0, width - orbSize - textWidth - inset)
  let textStart = spare / 2 + orbSize + inset
  return ((textStart - inset) / 2, textStart)
}

// A primary particle always connects to the cursor. An optional secondary
// particle extends the same hover path upstream, never as an isolated arc.
struct OrbBoltFrame {
  let sourceID: Int
  let secondaryID: Int?
  let vertices: [CGPoint]
  let opacity: Double
  let isTether: Bool
}

// A little tolerance around the moving dots keeps the cursor and click target
// consistent even when a particle moves between two presented frames.
enum OrbHitTest {
  static func contains(_ point: CGPoint, in visible: CGRect, centers: [CGPoint]) -> Bool {
    guard visible.contains(point) else { return false }
    return centers.contains { center in
      let dx = center.x - point.x, dy = center.y - point.y
      return dx * dx + dy * dy <= 14 * 14
    }
  }
}

struct OrbLightning {
  static let minimumBolts = 2
  static let maximumBolts = 4
  static let hoverMaximumBolts = maximumBolts
  private struct Bolt {
    let source: Int
    var secondary: Int?
    let duration: Double
    let offsets: [Double]
    let phase: Double
    var age = 0.0
    var releaseAge: Double?
    var releaseTarget: CGPoint?
  }
  private var bolts: [Bolt] = []
  private var cooldown = 0.0
  private var lastCursor: CGPoint?
  private var visibility = 0.0
  private var wasHolding = false

  private func makeBolt(source: Int, secondary: Int?, duration: Double) -> Bolt {
    Bolt(source: source, secondary: secondary, duration: duration,
         offsets: (0..<8).map { _ in Double.random(in: -1...1) },
         phase: Double.random(in: 0...(2 * .pi)))
  }

  mutating func advance(elapsed: Double, cursor: CGPoint?, points: [CGPoint],
                        brightness: [Double], holding: Bool = false) -> [OrbBoltFrame] {
    let dt = elapsed.isFinite ? min(0.08, max(0, elapsed)) : 0
    let held = holding && cursor != nil
    let began = held && !wasHolding
    let ended = !held && wasHolding
    if ended {
      for i in bolts.indices {
        bolts[i].releaseAge = 0
        bolts[i].releaseTarget = lastCursor
      }
    }
    wasHolding = held
    if let cursor { lastCursor = cursor }
    visibility += ((cursor != nil ? 1.0 : 0.0) - visibility) * (1 - exp(-dt / 0.075))
    for i in bolts.indices {
      bolts[i].age += dt
      if let age = bolts[i].releaseAge { bolts[i].releaseAge = age + dt }
      if held { bolts[i].secondary = nil }
    }
    bolts.removeAll { bolt in
      !points.indices.contains(bolt.source) ||
      (bolt.releaseAge.map { $0 >= 0.25 } ?? (!held && bolt.age >= bolt.duration))
    }
    cooldown -= dt
    if began && !bolts.isEmpty {
      // Grab the existing primary anchors; discard all upstream branches.
      for i in bolts.indices {
        bolts[i].releaseAge = nil
        bolts[i].releaseTarget = nil
      }
    }
    if let cursor, ((began && bolts.isEmpty) || (!held && cooldown <= 0 && bolts.isEmpty)) {
      let count = Int.random(in: Self.minimumBolts...Self.maximumBolts)
      var candidates = points.indices.filter { i in
        guard brightness.indices.contains(i), brightness[i] > 0.12 else { return false }
        let distance = hypot(points[i].x - cursor.x, points[i].y - cursor.y)
        return distance >= 20 && distance <= 76
      }
      if candidates.count < count {
        candidates = points.indices.filter { i in
          brightness.indices.contains(i) && brightness[i] > 0.12 &&
          hypot(points[i].x - cursor.x, points[i].y - cursor.y) >= 8
        }
      }
      let sources = Array(candidates.shuffled().prefix(count))
      let duration = Double.random(in: 0.25...0.40)
      bolts.removeAll()
      for (index, source) in sources.enumerated() {
        var secondary: Int?
        // A hover chain may pass through a primary dot on its way to the hand.
        if !held && index == sources.count - 1 && sources.count >= 2 && Bool.random() {
          let origin = points[source]
          secondary = points.indices.filter { i in
            guard !sources.contains(i), brightness.indices.contains(i), brightness[i] > 0.12 else { return false }
            let distance = hypot(points[i].x - origin.x, points[i].y - origin.y)
            return distance >= 14 && distance <= 65
          }.randomElement()
        }
        bolts.append(makeBolt(source: source, secondary: secondary, duration: duration))
      }
      cooldown = Double.random(in: 0.90...1.60)
    }
    guard let target = lastCursor else { return [] }
    return bolts.compactMap { bolt in
      let origin = points[bolt.source]
      let endpoint = cursor ?? bolt.releaseTarget ?? target
      let distance = hypot(endpoint.x - origin.x, endpoint.y - origin.y)
      let tether = held || bolt.releaseAge != nil
      guard distance > 0.01, distance.isFinite, tether || distance < 125 else { return nil }
      let fade: Double
      if let age = bolt.releaseAge { fade = max(0, 1 - age / 0.25) }
      else if held { fade = 1 }
      else { fade = min(1, max(0, (1 - bolt.age / bolt.duration) / 0.48)) }
      let opacity = (tether ? 1 : visibility) * fade * (held ? 1 : min(1, bolt.age / 0.075)) *
        (0.83 + 0.17 * sin(bolt.age * 27 + bolt.phase))
      // Every visible path is connected at both ends, even during fade-in.
      // Animated offsets provide the electrical motion without detached segments.
      func path(from start: CGPoint, to end: CGPoint, phase: Double) -> [CGPoint] {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0.01, length.isFinite else { return [start, end] }
        let segments = bolt.offsets.count + 1
        let amplitude = min(8.5, length * 0.12) * (tether ? max(0.42, 1 - length / 600) : 1)
        var vertices = [start]
        for i in 1..<segments {
          let fraction = Double(i) / Double(segments)
          let offset = amplitude * sin(.pi * fraction) * (0.78 * bolt.offsets[i - 1] + 0.22 * sin(bolt.age * 16 + Double(i) * 2.4 + phase))
          vertices.append(CGPoint(x: start.x + dx * fraction - dy / length * offset,
                                  y: start.y + dy * fraction + dx / length * offset))
        }
        vertices.append(end)
        return vertices
      }
      let primary = path(from: origin, to: endpoint, phase: bolt.phase)
      if !tether, let secondary = bolt.secondary, points.indices.contains(secondary) {
        let upstream = path(from: points[secondary], to: origin, phase: bolt.phase + .pi)
        return OrbBoltFrame(sourceID: bolt.source, secondaryID: secondary,
                            vertices: upstream + primary.dropFirst(), opacity: opacity, isTether: false)
      }
      return OrbBoltFrame(sourceID: bolt.source, secondaryID: nil, vertices: primary, opacity: opacity, isTether: tether)
    }
  }
}

// AppKit exposes discrete patterns, not actuator amplitude. Simulate increasing
// tension with a faster pulse train, switching patterns as the tether stretches.
struct OrbHapticCadence {
  enum Pulse: Equatable { case generic, alignment, levelChange }
  private var lastPulse: Double?

  static func tension(distance: Double) -> Double {
    distance.isFinite ? min(1, max(0, distance / 200)) : 0
  }

  mutating func pulse(at time: Double, holding: Bool, tension: Double) -> Pulse? {
    guard holding, time.isFinite else { lastPulse = nil; return nil }
    let strength = tension.isFinite ? min(1, max(0, tension)) : 0
    // 5–50 requests/s: AppKit may merge or rate-limit physical impulses.
    // Re-evaluate the interval on every tick as the tether stretches.
    let interval = 0.020 + 0.180 * pow(1 - strength, 3)
    guard lastPulse.map({ time - $0 + 1e-9 >= interval }) ?? true else { return nil }
    lastPulse = time
    if strength >= 0.45 { return .levelChange }
    if strength >= 0.18 { return .alignment }
    return .generic
  }
}

// Haptics are driven by outward drag events, never by a repeating timer.
// A snapped tether stays disconnected until the mouse is released.
struct OrbDragTension {
  static let breakDistance: Double = 260
  private(set) var broken = false
  private var previousDistance = 0.0
  private var cadence = OrbHapticCadence()

  mutating func move(distance: Double, at time: Double) -> OrbHapticCadence.Pulse? {
    guard !broken, distance.isFinite, distance >= 0 else { return nil }
    if distance >= Self.breakDistance {
      broken = true
      return nil
    }
    let extending = distance > previousDistance
    previousDistance = distance
    guard extending else { return nil }
    return cadence.pulse(at: time, holding: true, tension: OrbHapticCadence.tension(distance: distance))
  }
}

enum MotionPreference: String, CaseIterable {
  case system = "System", enabled = "Enabled", reduced = "Reduced", disabled = "Disabled"
  func allowsAnimation(systemReduced: Bool) -> Bool {
    !systemReduced && self != .reduced && self != .disabled
  }
}

// Shared geometry for the glass panel and its transient perimeter sparks.
struct OrbPanelGeometry {
  static let radius: CGFloat = CGFloat(OrbGlassTuning.defaults.radius)
  static let margin: CGFloat = 24
  static func rect(in size: CGSize, ai: Bool = false) -> CGRect {
    let width: CGFloat = ai ? min(600, max(320, size.width - 80)) : 400
    let height: CGFloat = ai ? min(460, max(240, size.height - 100)) : 156
    let offset: CGFloat = ai ? 0 : min(76, size.height * 0.11)
    let x = (size.width - width) / 2
    let y = (size.height - height) / 2 - offset
    return CGRect(x: x, y: y, width: width, height: height)
  }
}

struct OrbPanelLaunch {
  let id = UUID()
  let windowPoint: CGPoint
  let isAI: Bool
  let started = ProcessInfo.processInfo.systemUptime

  init(windowPoint: CGPoint, isAI: Bool = false) {
    self.windowPoint = windowPoint
    self.isAI = isAI
  }
}

// Arc-length parametrized rounded rectangle, in flipped (top-left) coordinates.
// Straight segments and circular corners have matching tangents.
struct OrbPanelContour {
  let rect: CGRect
  let radius: Double
  private var horizontal: Double { Double(rect.width) - 2 * radius }
  private var vertical: Double { Double(rect.height) - 2 * radius }
  private var arc: Double { radius * .pi / 2 }
  var length: Double { 2 * horizontal + 2 * vertical + 4 * arc }

  func point(at distance: Double) -> CGPoint {
    var s = distance.truncatingRemainder(dividingBy: length)
    if s < 0 { s += length }
    let x = Double(rect.minX), y = Double(rect.minY)
    let right = Double(rect.maxX), bottom = Double(rect.maxY), r = radius
    func corner(_ cx: Double, _ cy: Double, _ angle: Double) -> CGPoint {
      let a = angle + s / r
      return CGPoint(x: cx + r * cos(a), y: cy + r * sin(a))
    }
    if s < horizontal { return CGPoint(x: x + r + s, y: y) }
    s -= horizontal
    if s < arc { return corner(right - r, y + r, -.pi / 2) }
    s -= arc
    if s < vertical { return CGPoint(x: right, y: y + r + s) }
    s -= vertical
    if s < arc { return corner(right - r, bottom - r, 0) }
    s -= arc
    if s < horizontal { return CGPoint(x: right - r - s, y: bottom) }
    s -= horizontal
    if s < arc { return corner(x + r, bottom - r, .pi / 2) }
    s -= arc
    if s < vertical { return CGPoint(x: x, y: bottom - r - s) }
    s -= vertical
    return corner(x + r, y + r, .pi)
  }

  func nearestDistance(to source: CGPoint) -> Double {
    let steps = 256
    return (0..<steps).map { Double($0) * length / Double(steps) }.min { a, b in
      let p = point(at: a), q = point(at: b)
      return hypot(p.x - source.x, p.y - source.y) < hypot(q.x - source.x, q.y - source.y)
    } ?? 0
  }
}

// Final glass motion preset. Shared by the contour, press response and particles.
struct OrbGlassTuning: Codable, Equatable {
  var baseRadius = 46.5
  var speed = 0.5700000000000001
  var asymmetry = 0.72
  var sideBow = 0.45
  var strength = 1.24
  var rounding = 1.0
  var squaring = 1.0
  var topLeft = 0.85
  var topRight = 1.12
  var bottomLeft = 1.07
  var bottomRight = 0.96
  var horizontalBow = 3.0
  var verticalBow = 3.0
  var breathingAmplitude = 7.5
  var breathingFrequency = 0.94
  var secondaryAmplitude = 2.5
  var secondaryFrequency = 0.53
  var secondaryPhase = 0.7
  var arrivalAmplitude = 0.7000000000000001
  var arrivalDecay = 4.2
  var arrivalFrequency = 10.0
  var arrivalPhase = 0.5
  var pressAmplitude = 2.5
  var springDamping = 12.0
  var springFrequency = 19.0
  var saturation = 10.0

  static let defaults = Self()

  var radius: Double { min(52, max(24, baseRadius)) }
}

// A damped response to mouse-down/up. Interruptions start at the current
// displacement, rather than snapping to a new spring origin.
struct OrbGlassPress {
  var started: Double = 0
  var initial: Double = 0
  var target: Double = 0
  var tuning: OrbGlassTuning = .defaults

  func value(at now: Double) -> Double {
    let t = max(0, now - started)
    let damping = tuning.springDamping, frequency = tuning.springFrequency
    let residual = exp(-damping * t) * (cos(frequency * t) + (damping / frequency) * sin(frequency * t))
    return target + (initial - target) * residual
  }

  mutating func set(_ pressed: Bool, at now: Double) {
    let next = pressed ? 1.0 : 0.0
    guard next != target else { return }
    initial = value(at: now)
    started = now
    target = next
  }
}

// A rounded rectangle with a shared breathing phase and a convex silhouette.
// First change the corner radius, then apply a gentle inward quadratic bow.
// Both operations preserve the side midpoints and the corner/side tangents.
struct OrbGlassFrame {
  let panel: CGRect
  let age: Double
  let press: Double
  let animated: Bool
  var tuning: OrbGlassTuning = .defaults

  private var phase: Double {
    guard animated else { return 0 }
    let t = max(0, age)
    let breathing = tuning.breathingAmplitude * sin(tuning.breathingFrequency * t * tuning.speed)
      + tuning.secondaryAmplitude * sin(tuning.secondaryFrequency * t * tuning.speed + tuning.secondaryPhase)
    let arrival = tuning.arrivalAmplitude * exp(-tuning.arrivalDecay * t)
      * sin(tuning.arrivalFrequency * t + tuning.arrivalPhase)
    // Smooth saturation: retain the rhythm, soften the squaring half-cycle.
    return tanh((breathing + arrival + tuning.pressAmplitude * press) / tuning.saturation)
  }

  func cornerRadius(right: Bool, bottom: Bool) -> Double {
    let rawGain = bottom ? (right ? tuning.bottomRight : tuning.bottomLeft)
      : (right ? tuning.topRight : tuning.topLeft)
    func adjusted(_ gain: Double) -> Double { max(0, 1 + (gain - 1) * tuning.asymmetry) }
    let gain = adjusted(rawGain)
    let q = phase
    let delta = tuning.strength * (q >= 0 ? tuning.rounding : tuning.squaring)
      * (12 * q + 4 * q * q)
    // Limit the shared phase amplitude, not each corner separately: the
    // individual gains retain their ratios even when the displacement is limited.
    let peak = max(adjusted(tuning.topLeft), adjusted(tuning.topRight),
                   adjusted(tuning.bottomLeft), adjusted(tuning.bottomRight))
    let r = tuning.radius
    guard peak > 0 else { return r }
    let maxIncrease = min(18, min(Double(panel.width), Double(panel.height)) / 2 - 14 - r)
    let maxDecrease = min(9, r - 20)
    let safeDelta = min(max(0, maxIncrease) / peak, max(-maxDecrease / peak, delta))
    return r + gain * safeDelta
  }

  func deform(_ point: CGPoint, amount: Double = 1) -> CGPoint {
    guard animated else { return point }
    let x = Double(point.x - panel.midX), y = Double(point.y - panel.midY)
    let u = abs(x), v = abs(y)
    let sx = x >= 0 ? 1.0 : -1.0, sy = y >= 0 ? 1.0 : -1.0
    let r = tuning.radius
    let w = Double(panel.width) / 2, h = Double(panel.height) / 2
    let cx = max(1, w - r), cy = max(1, h - r)
    let a = max(0, u - cx), b = max(0, v - cy)
    let distance = hypot(a, b)
    let delta = cornerRadius(right: x >= 0, bottom: y >= 0) - r
    // Fade the mapping inside the card so incoming particles also move continuously.
    let t = min(1, distance / (r * 0.5))
    let blend = t * t * (3 - 2 * t)
    var nu = u, nv = v
    if a > 0 && b > 0 {
      nu += blend * delta * (a / distance - 1)
      nv += blend * delta * (b / distance - 1)
    } else if b > 0 {
      nu -= blend * delta * u / cx
    } else if a > 0 {
      nv -= blend * delta * v / cy
    }
    // The bow always points inward, even when the radii become smaller.
    // Quadratic falloff is zero with zero slope at each side midpoint;
    // unlike a smoothstep plateau it stays convex all the way to the corner.
    let bow = pow(delta / 16, 2) * blend
    let bx = min(1.2, nu / w), by = min(1.2, nv / h)
    nu -= tuning.verticalBow * tuning.sideBow * bow * bx * by * by
    nv -= tuning.horizontalBow * tuning.sideBow * bow * by * bx * bx
    return CGPoint(x: point.x + amount * sx * (nu - u),
                   y: point.y + amount * sy * (nv - v))
  }

  func outline(inset: CGFloat = 0) -> [CGPoint] {
    let rect = panel.insetBy(dx: inset, dy: inset)
    let contour = OrbPanelContour(rect: rect, radius: tuning.radius - Double(inset))
    let start = Double(rect.width) / 2 - contour.radius
    return (0..<192).map { deform(contour.point(at: start + contour.length * Double($0) / 192)) }
  }

  struct Curve {
    let start: CGPoint
    let control1: CGPoint
    let control2: CGPoint
    let end: CGPoint

    func point(at t: Double) -> CGPoint {
      let v = 1 - t
      return CGPoint(x: v*v*v*start.x + 3*v*v*t*control1.x + 3*v*t*t*control2.x + t*t*t*end.x,
                     y: v*v*v*start.y + 3*v*v*t*control1.y + 3*v*t*t*control2.y + t*t*t*end.y)
    }
  }

  // Fit each smooth segment independently; at the joins use its own tangent,
  // not a Catmull-Rom average across points with different spacing/speed.
  // Straight portions become exact quadratic bows; each arc uses eight cubics.
  func curves(inset: CGFloat = 0) -> [Curve] {
    let rect = panel.insetBy(dx: inset, dy: inset)
    let r = tuning.radius - Double(inset)
    let contour = OrbPanelContour(rect: rect, radius: r)
    let horizontal = Double(rect.width) / 2 - r
    let vertical = Double(rect.height) / 2 - r
    let arc = r * .pi / 2
    let segments: [(Double, Int)] = [(horizontal, 1), (arc, 8), (vertical, 1),
      (vertical, 1), (arc, 8), (horizontal, 1), (horizontal, 1), (arc, 8),
      (vertical, 1), (vertical, 1), (arc, 8), (horizontal, 1)]
    var offset = horizontal
    var result: [Curve] = []
    for (length, count) in segments {
      func point(_ t: Double) -> CGPoint {
        deform(contour.point(at: offset + length * t))
      }
      func tangent(_ t: Double) -> CGPoint {
        // Second-order one-sided derivatives stay within this analytic segment.
        let e = 0.0001
        let p = point(t)
        if t <= e {
          let q = point(t + e), z = point(t + 2 * e)
          return CGPoint(x: (-3*p.x + 4*q.x - z.x)/(2*e), y: (-3*p.y + 4*q.y - z.y)/(2*e))
        }
        if t >= 1 - e {
          let q = point(t - e), z = point(t - 2 * e)
          return CGPoint(x: (3*p.x - 4*q.x + z.x)/(2*e), y: (3*p.y - 4*q.y + z.y)/(2*e))
        }
        let p0 = point(t - e), p1 = point(t + e)
        return CGPoint(x: (p1.x - p0.x)/(2*e), y: (p1.y - p0.y)/(2*e))
      }
      let step = 1 / Double(count)
      for i in 0..<count {
        let t0 = Double(i) * step, t1 = Double(i + 1) * step
        let p0 = point(t0), p1 = point(t1), d0 = tangent(t0), d1 = tangent(t1)
        result.append(Curve(start: p0,
          control1: CGPoint(x: p0.x + d0.x * step / 3, y: p0.y + d0.y * step / 3),
          control2: CGPoint(x: p1.x - d1.x * step / 3, y: p1.y - d1.y * step / 3), end: p1))
      }
      offset += length
    }
    return result
  }

  #if canImport(CoreGraphics)
  func path(inset: CGFloat = 0) -> CGPath {
    let curves = curves(inset: inset)
    let path = CGMutablePath()
    guard let first = curves.first else { return path }
    path.move(to: first.start)
    for curve in curves {
      path.addCurve(to: curve.end, control1: curve.control1, control2: curve.control2)
    }
    path.closeSubpath()
    return path
  }
  #endif
}

struct OrbPanelSparkFrame {
  let trail: [CGPoint]
  let opacity: Double
  let radius: Double
}

struct OrbPanelSparks {
  static let duration = 1.65
  static let count = 32
  struct Spark {
    let contour: OrbPanelContour
    let entry: Double
    let start: CGPoint
    let control1: CGPoint
    let control2: CGPoint
    let delay: Double
    let flight: Double
    let sweep: Double
    let direction: Double
    let speed: Double
    let tail: Double
    let brightness: Double
    let radius: Double

    func point(at time: Double) -> CGPoint {
      let t = max(0, time - delay)
      if t >= flight {
        let u = min(sweep, t - flight)
        // Decelerate slightly, but retain tangential momentum around corners.
        return contour.point(at: entry + direction * speed * u * (1 - 0.20 * u / sweep))
      }
      let u = t / flight, v = 1 - u
      let end = contour.point(at: entry)
      return CGPoint(x: v*v*v*start.x + 3*v*v*u*control1.x + 3*v*u*u*control2.x + u*u*u*end.x,
                     y: v*v*v*start.y + 3*v*v*u*control1.y + 3*v*u*u*control2.y + u*u*u*end.y)
    }
  }
  let sparks: [Spark]

  init(source: CGPoint, panel: CGRect, radius: Double = Double(OrbPanelGeometry.radius)) {
    let base = OrbPanelContour(rect: panel, radius: radius)
    let closest = base.nearestDistance(to: source)
    sparks = (0..<Self.count).map { i in
      let phase = Double(i) * 2.39996323
      let variation = 0.5 + 0.5 * sin(phase * 1.37)
      let lane = 1.2 + 5.5 * variation
      let contour = OrbPanelContour(rect: panel.insetBy(dx: -lane, dy: -lane), radius: base.radius + lane)
      let entry = closest * contour.length / base.length + 47 * sin(phase)
      let end = contour.point(at: entry)
      let direction: Double = i % 2 == 0 ? 1 : -1
      let start = CGPoint(x: source.x + 11 * cos(phase), y: source.y + 11 * sin(phase))
      let dx = end.x - start.x, dy = end.y - start.y
      let distance = max(1, hypot(dx, dy))
      let bow = 22 + 35 * sin(phase)
      let c1 = CGPoint(x: start.x + 0.40 * dx - dy / distance * bow,
                       y: start.y + 0.40 * dy + dx / distance * bow)
      let speed = 450 + 280 * variation
      let flight = min(0.42, max(0.17, Double(distance) / speed)) + 0.04 * variation
      let tangent = contour.point(at: entry - direction * 1)
      let lead = speed * flight / 3
      let c2 = CGPoint(x: end.x + (tangent.x - end.x) * lead,
                       y: end.y + (tangent.y - end.y) * lead)
      return Spark(contour: contour, entry: entry, start: start, control1: c1, control2: c2,
        delay: 0.085 * variation, flight: flight, sweep: 0.64 + 0.47 * variation,
        direction: direction, speed: speed, tail: 0.065 + 0.055 * variation,
        brightness: 0.35 + 0.60 * variation, radius: 0.40 + 0.48 * variation)
    }
  }

  func frame(at age: Double, glass: OrbGlassFrame? = nil) -> [OrbPanelSparkFrame] {
    guard age.isFinite, age >= 0, age < Self.duration else { return [] }
    return sparks.compactMap { spark in
      let t = age - spark.delay
      let lifetime = spark.flight + spark.sweep
      guard t >= 0, t < lifetime else { return nil }
      let opacity = spark.brightness * min(1, t / 0.035) * pow(min(1, (lifetime - t) / 0.42), 1.35)
      let tailTime = max(spark.delay, age - spark.tail)
      // Sampling the trajectory, rather than drawing a chord, makes the tail
      // bend with the rounded edge instead of cutting through the glass.
      let trail = (0...14).map { index -> CGPoint in
        let time = tailTime + (age - tailTime) * Double(index) / 14
        let point = spark.point(at: time)
        // Keep the rupture source fixed and blend into the moving surface
        // during flight. Sweeping heads and tails use the current contour.
        let u = min(1, max(0, (time - spark.delay) / spark.flight))
        let blend = u * u * (3 - 2 * u)
        return glass?.deform(point, amount: blend) ?? point
      }
      return OrbPanelSparkFrame(trail: trail, opacity: opacity, radius: spark.radius)
    }
  }
}
