import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum SessionMotionTests {
  private static func checkTimerParticles() {
    var left = SessionParticleSimulation.Particle(radius: 0.5, fadeOffset: 0,
      position: SIMD2(10, 4), velocity: SIMD2(30, 7), nextTurn: 1)
    var right = SessionParticleSimulation.Particle(radius: 0.5, fadeOffset: 0,
      position: SIMD2(10.75, 4), velocity: SIMD2(-20, -3), nextTurn: 1)
    left.collide(with: &right)
    precondition(abs(right.position.x - left.position.x - 1) < 1e-10)
    precondition(left.velocity.x < 0 && right.velocity.x > 0)
    precondition(abs(left.velocity.x + right.velocity.x - 10) < 1e-10)
    precondition(left.velocity.y == 7 && right.velocity.y == -3)
    precondition(left.impactTime > 0 && right.impactTime > 0)

    // Particles already moving apart should only be pushed out of overlap.
    right.position.x -= 0.25
    let outgoing = [left.velocity, right.velocity]
    left.collide(with: &right)
    precondition([left.velocity, right.velocity] == outgoing)

    right.position.x = 319.5
    let almostFull = SessionParticleTaper(width: 320, progress: 0.95)
    let full = SessionParticleTaper(width: 320, progress: 1)
    precondition(almostFull.start < almostFull.front && almostFull.radius(for: right) == 0)
    precondition(full.start == full.front && full.radius(for: right) == right.radius)

    let simulation = SessionParticleSimulation()
    let size = CGSize(width: 320, height: 10)
    simulation.advance(to: 0, size: size)
    precondition(simulation.particles.count == 480)
    let initial = simulation.particles.map(\.position)
    simulation.advance(to: 0, size: size)
    precondition(simulation.particles.map(\.position) == initial)
    for frame in 1...60 {
      simulation.advance(to: Double(frame) / 30, size: size)
    }
    precondition(simulation.particles.map(\.position) != initial)
    precondition(simulation.particles.allSatisfy {
      (0..<size.width).contains($0.position.x) && ($0.radius...size.height - $0.radius).contains($0.position.y)
    })

    simulation.beginDrain(visibleProgress: 0.6)
    precondition(!simulation.particles.isEmpty && simulation.particles.count < 480)
    precondition(simulation.drainRamp == 0)
    precondition(simulation.particles.allSatisfy { $0.position.x < 192 })
    let outgoingParticles = Set(simulation.particles.map(\.fadeOffset))
    let firstPosition = simulation.particles.map(\.position.x).min()!
    simulation.advance(to: 2.2, size: size)
    precondition(simulation.drainRamp > 0 && simulation.drainRamp < 1)
    precondition(simulation.particles.allSatisfy { $0.position.x > firstPosition })
    for frame in 67...100 {
      simulation.advance(to: Double(frame) / 30, size: size)
      precondition(Set(simulation.particles.map(\.fadeOffset)).isSubset(of: outgoingParticles))
    }
    precondition(simulation.particles.isEmpty)
    simulation.advance(to: 4, size: CGSize(width: 350, height: 10))
    precondition(simulation.particles.isEmpty)
    print("Timer particles OK: rebound, paused time, full-width coverage and smooth exit without new particles")
  }

  // Compare coordinates directly: CGPoint's Equatable conformance is not
  // exposed by every Foundation/CoreGraphics SDK combination.
  private static func samePoint(_ actual: CGPoint?, _ expected: CGPoint) -> Bool {
    guard let actual else { return false }
    return actual.x == expected.x && actual.y == expected.y
  }

  // The precomputed trigonometry must not change particle geometry, brightness
  // or the index-based coordinates used by the lightning anchors.
  private static func checkProjectionEquivalence() {
    precondition(OrbParticle.cloud.count == 1800)
    let deformation = OrbDeformation(cosine: cos(0.7), sine: sin(0.7), stretch: 0.21)
    for state: SessionMotionState in [.idle, .running, .paused, .focus, .presence] {
      let p = OrbParameters(state)
      for phase in [0.37, 1.25, 6.2, 42.0, 1000.0] {
        let cosine = cos(phase), sine = sin(phase)
        for pulse in [-0.42, 0.0, 0.38, 1.0] {
          let wavePhase = phase * 0.3, progress = 0.74
          let frame = OrbProjection(phase: phase, cosine: cosine, sine: sine,
            parameters: p, pulse: pulse, wavePhase: wavePhase, progress: progress, deformation: deformation)
          for particle in OrbParticle.cloud {
            let wave = sin(particle.ripple + phase * 1.7)
            let shell = p.scale * (1 + p.amplitude * (wave + 0.43 * cos(5 * particle.y - phase)) +
              pulse * (0.055 + 0.046 * sin(particle.ripple - wavePhase)))
            let depth = particle.z * cosine - particle.x * sine
            let perspective = 3.8 / (3.8 - depth * shell)
            let longitude = particle.x * cosine + particle.z * sine
            let near = (1 + depth) * 0.5
            let contour = 0.84 + 0.16 * sin(particle.ripple * 2 - phase * (1 + progress * 0.12))
            let position = deformation.apply(x: (longitude + 0.10 * particle.y) * shell * perspective,
              y: (particle.y * 0.92 - 0.09 * longitude) * shell * perspective)
            let radius = particle.radius * (0.61 + 0.55 * near) * perspective
            let alpha = min(1, max(0, particle.brightness * contour * (0.12 + 0.88 * near * near) * p.opacity + pulse * 0.12))
            let result = particle.project(frame)
            precondition(abs(result.x - position.x) < 1e-10 && abs(result.y - position.y) < 1e-10)
            precondition(abs(result.radius - radius) < 1e-10 && abs(result.alpha - alpha) < 1e-10)
          }
        }
      }
    }
    print("Orb projection equivalence OK: 1800 particles, 100 frame configurations")
  }

  private static func checkPanelSparks() {
    let chat = OrbPanelLaunch(windowPoint: .zero, isAI: true)
    let tip = OrbPanelLaunch(windowPoint: .zero, isAI: false)
    let reopenedChat = OrbPanelLaunch(windowPoint: .zero, isAI: true)
    precondition(chat.isAI && !tip.isAI && reopenedChat.isAI)
    precondition(Set([chat.id, tip.id, reopenedChat.id]).count == 3)
    let panel = OrbPanelGeometry.rect(in: CGSize(width: 1200, height: 800))
    precondition(panel.midX == 600 && panel.midY == 324 && panel.width == 400 && panel.height == 156)
    for size in [CGSize(width: 860, height: 620), CGSize(width: 1200, height: 800)] {
      let dialog = OrbPanelGeometry.rect(in: size, ai: true)
      precondition(dialog.midX == size.width / 2 && dialog.midY == size.height / 2)
      precondition(dialog.width == 600 && dialog.height == 460)
    }
    let corner = OrbPanelGeometry.radius
    let contour = OrbPanelContour(rect: panel, radius: Double(corner))
    precondition(samePoint(contour.point(at: 0), CGPoint(x: panel.minX + corner, y: panel.minY)))
    precondition(samePoint(contour.point(at: contour.length), contour.point(at: 0)))
    // Arc-length wrapping must be continuous and have no shortcuts across corners.
    for i in -1200...1200 {
      let a = contour.point(at: Double(i)), b = contour.point(at: Double(i) + 1)
      precondition(hypot(a.x - b.x, a.y - b.y) <= 1.000001)
    }
    let origins = [CGPoint(x: 1000, y: 120), CGPoint(x: 180, y: 700),
                   CGPoint(x: 600, y: 324), CGPoint(x: 600, y: 100)]
    for origin in origins {
      let effect = OrbPanelSparks(source: origin, panel: panel)
      precondition(effect.sparks.count == OrbPanelSparks.count)
      precondition(effect.frame(at: -1).isEmpty && effect.frame(at: OrbPanelSparks.duration).isEmpty)
      precondition(!effect.frame(at: 0.2).isEmpty && !effect.frame(at: 0.6).isEmpty)
      for spark in effect.sparks {
        precondition(hypot(spark.start.x - origin.x, spark.start.y - origin.y) < 11.001)
        let arrival = spark.delay + spark.flight
        let before = spark.point(at: arrival - 0.000001), after = spark.point(at: arrival)
        precondition(hypot(before.x - after.x, before.y - after.y) < 0.002)
        let finish = spark.point(at: arrival + spark.sweep)
        precondition(hypot(finish.x - after.x, finish.y - after.y) > 30)
        // During the sweep the spark remains on the perimeter of an expanded
        // rounded rectangle, never inside the glass card.
        for step in 0...120 {
          let head = spark.point(at: arrival + spark.sweep * Double(step) / 120)
          let dx = max(0, abs(head.x - panel.midX) - (panel.width / 2 - corner))
          let dy = max(0, abs(head.y - panel.midY) - (panel.height / 2 - corner))
          precondition(hypot(dx, dy) >= corner + 0.9)
        }
      }
      for i in 0..<100 {
        for frame in effect.frame(at: Double(i) / 60) {
          precondition(frame.trail.count == 15 && (0...1).contains(frame.opacity) && frame.radius > 0)
          precondition(frame.trail.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        }
      }
    }
    print("Orb panel sparks OK: base panel, continuous arrival, rounded contour, fading and cleanup")
  }

  private static func checkLiquidGlass() {
    let panel = OrbPanelGeometry.rect(in: CGSize(width: 1200, height: 800))
    var press = OrbGlassPress()
    press.set(true, at: 2)
    precondition(press.value(at: 2) == 0)
    precondition(press.value(at: 2.08) > 0.65)
    precondition(abs(press.value(at: 3) - 1) < 0.001)
    let held = press.value(at: 2.11)
    press.set(false, at: 2.11)
    precondition(abs(press.value(at: 2.11) - held) < 1e-10)
    precondition(abs(press.value(at: 3.11)) < 0.001)
    let effect = OrbPanelSparks(source: CGPoint(x: 180, y: 680), panel: panel)
    let still = OrbGlassFrame(panel: panel, age: 0, press: 0, animated: false)
    let base = OrbGlassFrame(panel: panel, age: 4, press: 0, animated: true)
    let later = OrbGlassFrame(panel: panel, age: 5, press: 0, animated: true)
    precondition(still.outline().count == 192)
    precondition(zip(base.outline(), later.outline()).contains { hypot($0.x - $1.x, $0.y - $1.y) > 0.15 })
    let expanded = panel.insetBy(dx: -5, dy: -5)
    for i in 0...600 {
      let age = Double(i) / 30
      for p in [0.0, 1.15] {
        let glass = OrbGlassFrame(panel: panel, age: age, press: p, animated: true)
        let outline = glass.outline()
        precondition(outline.allSatisfy { $0.x.isFinite && $0.y.isFinite && expanded.contains($0) })
        let r = Double(OrbPanelGeometry.radius)
        let t = max(0, age)
        let q = tanh((7.5 * sin(0.94 * t * 0.5700000000000001) + 2.5 * sin(0.53 * t * 0.5700000000000001 + 0.7)
          + 0.7000000000000001 * exp(-4.2 * t) * sin(10 * t + 0.5) + 2.5 * p) / 10)
        let midpointIndices = [0, 48, 96, 144]
        for index in midpointIndices {
          precondition(hypot(outline[index].x - still.outline()[index].x,
                             outline[index].y - still.outline()[index].y) < 1e-8)
        }
        for right in [false, true] {
          for bottom in [false, true] {
            let rawGain = bottom ? (right ? 0.96 : 1.07) : (right ? 1.12 : 0.85)
            let gain = 1 + (rawGain - 1) * 0.72
            let peak = 1 + (1.12 - 1) * 0.72
            let expected = min(17.5 / peak, max(-9 / peak, 1.24 * (12 * q + 4 * q * q)))
            let radius = glass.cornerRadius(right: right, bottom: bottom)
            let delta = radius - r
            precondition(abs(delta - gain * expected) < 1e-8)
            precondition(radius >= 37.5 && radius <= 64)
            let sx = right ? 1.0 : -1.0, sy = bottom ? 1.0 : -1.0
            let w = Double(panel.width) / 2, h = Double(panel.height) / 2
            let cx = w - r, cy = h - r
            var previousTop = 0.0, previousSide = 0.0
            for fraction in [0.0, 0.25, 0.5, 0.75, 1.0] {
              let top = CGPoint(x: panel.midX + sx * cx * fraction, y: panel.midY + sy * h)
              let side = CGPoint(x: panel.midX + sx * w, y: panel.midY + sy * cy * fraction)
              let topMoved = glass.deform(top), sideMoved = glass.deform(side)
              let topInset = (top.y - topMoved.y) * sy
              let sideInset = (side.x - sideMoved.x) * sx
              // Both phases bow inward: no hourglass and no outward bulges.
              precondition(topInset >= previousTop - 1e-8 && sideInset >= previousSide - 1e-8)
              previousTop = topInset; previousSide = sideInset
              if fraction == 0 {
                precondition(samePoint(topMoved, top) && samePoint(sideMoved, side))
              }
            }
          }
        }
        // Test the actual Bezier geometry, not only the sampled hit region.
        for inset in [0.0, 0.65] {
          let curves = glass.curves(inset: inset)
          for j in curves.indices {
            let c = curves[j], n = curves[(j + 1) % curves.count]
            precondition(hypot(c.end.x - n.start.x, c.end.y - n.start.y) < 1e-7)
            let ax = c.end.x - c.control2.x, ay = c.end.y - c.control2.y
            let bx = n.control1.x - n.start.x, by = n.control1.y - n.start.y
            let norm = hypot(ax, ay) * hypot(bx, by)
            precondition(norm > 0 && (ax * bx + ay * by) / norm > 0.999999)
            precondition(abs(ax * by - ay * bx) / norm < 1e-5)
            for k in 0...8 {
              let u = Double(k) / 8, v = 1 - u
              let p0 = c.start, p1 = c.control1, p2 = c.control2, p3 = c.end
              let dx = v*v*(p1.x-p0.x) + 2*v*u*(p2.x-p1.x) + u*u*(p3.x-p2.x)
              let dy = v*v*(p1.y-p0.y) + 2*v*u*(p2.y-p1.y) + u*u*(p3.y-p2.y)
              let ddx = v*(p2.x-2*p1.x+p0.x) + u*(p3.x-2*p2.x+p1.x)
              let ddy = v*(p2.y-2*p1.y+p0.y) + u*(p3.y-2*p2.y+p1.y)
              precondition(dx*ddy - dy*ddx >= -1e-5 * max(1, hypot(dx, dy)))
              let point = c.point(at: u)
              let rect = panel.insetBy(dx: inset, dy: inset)
              precondition(point.x >= rect.minX - 1e-6 && point.x <= rect.maxX + 1e-6)
              precondition(point.y >= rect.minY - 1e-6 && point.y <= rect.maxY + 1e-6)
            }
          }
        }
        for j in outline.indices {
          let a = outline[j], b = outline[(j + 1) % outline.count]
          precondition(hypot(a.x - b.x, a.y - b.y) < 10)
        }
        if age < OrbPanelSparks.duration {
          let active = effect.sparks.filter { age >= $0.delay && age < $0.delay + $0.flight + $0.sweep }
          let frames = effect.frame(at: age, glass: glass)
          precondition(active.count == frames.count)
          for (spark, frame) in zip(active, frames) {
            if age >= spark.delay + spark.flight {
              let expected = glass.deform(spark.point(at: age))
              guard let head = frame.trail.last else { preconditionFailure() }
              precondition(hypot(head.x - expected.x, head.y - expected.y) < 1e-8)
            }
          }
        }
      }
    }
    print("Liquid glass OK: continuous spring, fixed edge midpoints, synchronous weighted corners, convex Bezier contour, tangent continuity, shared particle field")
  }

  private static func checkTuningGeometry() {
  let panel = OrbPanelGeometry.rect(in: CGSize(width: 1200,height:800))
  var cases = 0
  for strength in [0.0, 0.5, 1.0, 2.0] {
   for horizontal in [0.0, 3.0, 5.0] { for vertical in [0.0, 3.0, 5.0] {
    for gain in [0.0, 0.75, 1.5] { for phase in [-1.57, -0.5, 0.0, 0.5, 1.57] {
     var t = OrbGlassTuning.defaults
     t.strength = strength; t.rounding = 1.5; t.squaring = 1.5
     t.horizontalBow = horizontal; t.verticalBow = vertical
     t.topLeft = gain; t.topRight = 1.5; t.bottomLeft = 0; t.bottomRight = 0.85
     t.breathingAmplitude = 0; t.secondaryAmplitude = 15; t.secondaryFrequency = 0; t.secondaryPhase = phase
     t.arrivalAmplitude = 0; t.saturation = 3; t.pressAmplitude = 0
     let g = OrbGlassFrame(panel: panel, age: 0, press: 0, animated: true, tuning: t)
     for inset in [0.0, 0.65] {
      let curves = g.curves(inset: inset)
      for j in curves.indices {
       let c = curves[j], n = curves[(j+1)%curves.count]
       let ax = c.end.x-c.control2.x, ay = c.end.y-c.control2.y, bx = n.control1.x-n.start.x, by = n.control1.y-n.start.y
       let norm = hypot(ax,ay)*hypot(bx,by)
       precondition(norm > 0 && (ax*bx+ay*by)/norm > 0.999999 && abs(ax*by-ay*bx)/norm < 1e-5, "tangent")
       for k in 0...8 {
        let u = Double(k)/8, v = 1-u, p0=c.start,p1=c.control1,p2=c.control2,p3=c.end
        let dx=v*v*(p1.x-p0.x)+2*v*u*(p2.x-p1.x)+u*u*(p3.x-p2.x)
        let dy=v*v*(p1.y-p0.y)+2*v*u*(p2.y-p1.y)+u*u*(p3.y-p2.y)
        let ddx=v*(p2.x-2*p1.x+p0.x)+u*(p3.x-2*p2.x+p1.x)
        let ddy=v*(p2.y-2*p1.y+p0.y)+u*(p3.y-2*p2.y+p1.y)
        precondition(dx*ddy-dy*ddx >= -1e-5*max(1,hypot(dx,dy)), "tuning convexity")
       }
      }
     }
     cases += 1
    }}
   }}
  }
  let data=try! JSONEncoder().encode(OrbGlassTuning.defaults)
  let decoded=try! JSONDecoder().decode(OrbGlassTuning.self,from:data)
  precondition(decoded == .defaults)
  print("Tuning geometry: \(cases) combinations; JSON roundtrip OK")
  }

  private static func checkSimpleTuning() {
    let panel = OrbPanelGeometry.rect(in: CGSize(width: 1200, height: 800))
    var cases = 0
    for radius in [24.0, 34.0, 43.0, 52.0] {
      for strength in [0.0, 1.0, 2.0] {
        for asymmetry in [0.0, 1.0, 2.0] {
          for bow in [0.0, 1.0, 1.5] {
            for phase in [-1.57, -0.5, 0.0, 0.5, 1.57] {
              var t = OrbGlassTuning.defaults
              t.baseRadius = radius; t.strength = strength; t.asymmetry = asymmetry; t.sideBow = bow
              t.breathingAmplitude = 0; t.secondaryAmplitude = 30; t.secondaryFrequency = 0
              t.secondaryPhase = phase; t.arrivalAmplitude = 0; t.pressAmplitude = 0
              let g = OrbGlassFrame(panel: panel, age: 0, press: 0, animated: true, tuning: t)
              let still = OrbGlassFrame(panel: panel, age: 0, press: 0, animated: false, tuning: t)
              precondition(still.cornerRadius(right: true, bottom: true) == radius)
              if strength == 0 { precondition(zip(g.outline(), still.outline()).allSatisfy { samePoint($0, $1) }) }
              let outline = g.outline()
              let staticOutline = still.outline()
              for index in [0, 48, 96, 144] {
                precondition(hypot(outline[index].x-staticOutline[index].x, outline[index].y-staticOutline[index].y) < 1e-8)
              }
              for inset in [0.0, 0.65] {
                let curves = g.curves(inset: inset)
                for j in curves.indices {
                  let c = curves[j], n = curves[(j+1)%curves.count]
                  let ax = c.end.x-c.control2.x, ay = c.end.y-c.control2.y
                  let bx = n.control1.x-n.start.x, by = n.control1.y-n.start.y
                  let norm = hypot(ax,ay)*hypot(bx,by)
                  precondition(norm > 0 && (ax*bx+ay*by)/norm > 0.999999 && abs(ax*by-ay*bx)/norm < 1e-5, "simple tangent")
                  for k in 0...8 {
                    let u = Double(k)/8, v = 1-u, p0=c.start,p1=c.control1,p2=c.control2,p3=c.end
                    let dx=v*v*(p1.x-p0.x)+2*v*u*(p2.x-p1.x)+u*u*(p3.x-p2.x)
                    let dy=v*v*(p1.y-p0.y)+2*v*u*(p2.y-p1.y)+u*u*(p3.y-p2.y)
                    let ddx=v*(p2.x-2*p1.x+p0.x)+u*(p3.x-2*p2.x+p1.x)
                    let ddy=v*(p2.y-2*p1.y+p0.y)+u*(p3.y-2*p2.y+p1.y)
                    precondition(dx*ddy-dy*ddx >= -1e-5*max(1,hypot(dx,dy)), "simple convexity: radius \(radius), strength \(strength), asymmetry \(asymmetry), bow \(bow), phase \(phase)")
                  }
                }
              }
              cases += 1
            }
          }
        }
      }
    }
    print("Simple tuning geometry: \(cases) combinations")
  }

  private static func checkMenuBarClicks() {
    let button = CGRect(x: 400, y: 874, width: 84, height: 22)
    precondition(menuBarStatusHit(CGPoint(x: 442, y: 885), button: button, screenTop: 900))
    precondition(menuBarStatusHit(CGPoint(x: 442, y: 899), button: button, screenTop: 900))
    precondition(menuBarStatusHit(CGPoint(x: 442, y: 900), button: button, screenTop: 900))
    precondition(!menuBarStatusHit(CGPoint(x: 500, y: 900), button: button, screenTop: 900))
    precondition(!menuBarStatusHit(CGPoint(x: 442, y: 873), button: button, screenTop: 900))
    var routing = MenuBarClickRouting()
    precondition(routing.acceptStatusAction(at: 1))
    precondition(!routing.acceptOutsideDismissal(at: 1))
    precondition(!routing.acceptOutsideDismissal(at: 0.9))
    precondition(routing.acceptOutsideDismissal(at: 2))
    precondition(!routing.acceptStatusAction(at: 2))
    precondition(!routing.acceptOutsideDismissal(at: 2))
    precondition(routing.acceptStatusAction(at: 2.01))
    precondition(!routing.acceptStatusAction(at: 2.01))
    precondition(routing.acceptStatusAction(at: 2.02))
    print("Menu bar click routing OK: top edge, duplicate events, stale events and rapid clicks")
  }

  static func run() {
    checkMenuBarClicks()
    checkTimerParticles()
    checkProjectionEquivalence()
    checkPanelSparks()
    checkLiquidGlass()
    checkTuningGeometry()
    checkSimpleTuning()
    var active = ActiveSession(id: "s", quest_id: "q", elapsed_seconds: 0, running: true,
                               strict: true, presence_confirmed: true, notes: "Draft")
    var events = SessionEvents()
    func event(_ command: String, _ previous: ActiveSession?, _ current: ActiveSession?,
               savedID: String? = nil) -> SessionEffect? {
      events.confirm(command, previous: previous, active: current, plan: 60,
                     savedID: savedID, now: 1)?.effect
    }
    precondition(SessionMotionState(nil) == .idle)
    precondition(event("start", nil, active) == .started)
    for running in [true, false] {
      for strict in [true, false] {
        for focus in [true, false, nil] {
          for present in [true, false, nil] {
            active.running = running
            active.strict = strict
            active.focus_confirmed = focus
            active.presence_confirmed = present
            let state = SessionMotionState(active)
            precondition((state == .running) == active.isCounting)
            if !running { precondition(state == .paused) }
            else if focus == false { precondition(state == .focus) }
            else if strict && present != true { precondition(state == .presence) }
            let blocked = active
            active.running = true
            active.focus_confirmed = true
            active.presence_confirmed = true
            precondition(event("tick", blocked, active) == (blocked.isCounting ? nil : .resumed))
          }
        }
      }
    }
    var previous = active
    active.elapsed_seconds = 60
    precondition(event("tick", previous, active) == .planReached)
    active.elapsed_seconds = 70
    precondition(event("tick", previous, active) == nil)
    previous = active
    active.elapsed_seconds = 0
    precondition(event("reset_timer", previous, active) == .reset)
    active.elapsed_seconds = 60
    precondition(event("tick", previous, active) == nil)
    precondition(event("load", nil, active) == nil)
    precondition(event("confirm_import", active, nil) == nil)
    precondition(event("load", nil, active) == nil)
    precondition(event("tick", active, active) == nil)
    precondition(event("pause", active, active) == nil)
    precondition(event("discard_session", active, nil) == .cancelled)
    precondition(event("complete", active, nil, savedID: active.id) == .completed)
    precondition(event("complete", active, active) == nil)
    precondition(sessionClock(-1) == "00:00:00" && sessionClock(0) == "00:00:00")
    precondition(sessionClock(5) == "00:00:05" && sessionClock(3599) == "00:59:59")
    precondition(sessionClock(3600) == "01:00:00" && sessionClock(360000) == "100:00:00")
    precondition(menuBarClock(nil, seconds: 73) == "00:00")
    var counting = active
    counting.running = true
    counting.focus_confirmed = true
    counting.presence_confirmed = true
    precondition(menuBarClock(counting, seconds: -1) == "00:00")
    precondition(menuBarClock(counting, seconds: 0) == "00:00")
    precondition(menuBarClock(counting, seconds: 5) == "00:00")
    precondition(menuBarDuration(59) == "00:00" && menuBarDuration(60) == "00:01")
    precondition(menuBarDuration(119) == "00:01" && menuBarDuration(120) == "00:02")
    precondition(menuBarDuration(7200) == "02:00")
    precondition(menuBarClock(counting, seconds: 3599) == "00:59")
    precondition(menuBarClock(counting, seconds: 3600) == "01:00")
    precondition(menuBarClock(counting, seconds: 360000) == "100:00")
    counting.running = false
    precondition(menuBarClock(counting, seconds: 5400) == "01:30")
    counting.running = true
    counting.focus_confirmed = false
    precondition(menuBarClock(counting, seconds: 120) == "00:02")
    counting.focus_confirmed = true
    counting.strict = true
    counting.presence_confirmed = false
    precondition(menuBarClock(counting, seconds: 180) == "00:03")
    precondition(sessionFraction(90, plan: 60) == 1 && sessionFraction(5, plan: 0) == 0)
    precondition(sessionFraction(10, plan: .nan) == 0)
    for preference in MotionPreference.allCases {
      precondition(!preference.allowsAnimation(systemReduced: true))
      precondition(preference.allowsAnimation(systemReduced: false) == [.system, .enabled].contains(preference))
    }
    let dynamics = OrbDynamics()
    let start = dynamics.phase
    dynamics.step(toward: .running, elapsed: .nan)
    dynamics.step(toward: .running, elapsed: -1)
    precondition(dynamics.phase == start)
    for state: SessionMotionState in [.running, .paused, .running, .focus, .presence] {
      let phase = dynamics.phase
      dynamics.step(toward: state, elapsed: 3600)
      precondition((0...0.016).contains(dynamics.phase - phase))
      for particle in OrbParticle.cloud {
        let p = particle.project(phase: phase, cosine: cos(phase), sine: sin(phase),
          parameters: dynamics.parameters, pulse: 1, progress: 1)
        precondition(abs(p.x) < 1.5 && abs(p.y) < 1.5 && p.radius > 0 && p.radius.isFinite)
        precondition((0...1).contains(p.alpha))
      }
    }
    // Idle motion must keep rotating, change its pull direction and stretch smoothly.
    let idle = OrbDynamics()
    let idleStart = idle.phase
    var last = idle.deformation
    let initialPose = last
    var minStretch = 1.0, maxStretch = 0.0, maxDirectionChange = 0.0
    for _ in 0..<900 {
      idle.step(toward: .idle, elapsed: 1.0 / 30)
      let pose = idle.deformation
      precondition((0...0.23).contains(pose.stretch))
      precondition(abs(pose.cosine - last.cosine) < 0.10)
      precondition(abs(pose.sine - last.sine) < 0.10)
      precondition(abs(pose.stretch - last.stretch) < 0.02)
      minStretch = min(minStretch, pose.stretch)
      maxStretch = max(maxStretch, pose.stretch)
      maxDirectionChange = max(maxDirectionChange, hypot(pose.cosine - initialPose.cosine,
        pose.sine - initialPose.sine))
      last = pose
    }
    precondition(idle.phase > idleStart && maxStretch - minStretch > 0.08)
    precondition(maxDirectionChange > 0.5)
    let pull = OrbDeformation(cosine: 1, sine: 0, stretch: 0.20)
    precondition(pull.apply(x: 1, y: 0).x > 1.15)
    precondition(pull.apply(x: 0, y: 1).y < 1)
    let neutral = OrbDeformation.neutral.apply(x: 0.4, y: -0.8)
    precondition(neutral.x == 0.4 && neutral.y == -0.8)
    for state: SessionMotionState in [.idle, .running, .paused, .focus, .presence] {
      let moving = OrbDynamics()
      for tick in 0..<600 {
        moving.step(toward: state, elapsed: 0.05)
        if tick % 10 != 0 { continue }
        let phase = moving.phase
        for particle in OrbParticle.cloud {
          let p = particle.project(phase: phase, cosine: cos(phase), sine: sin(phase),
            parameters: moving.parameters, pulse: 0, progress: 0, deformation: moving.deformation)
          precondition(p.x.isFinite && p.y.isFinite && p.radius > 0 && p.radius.isFinite)
          precondition((0...1).contains(p.alpha))
        }
      }
    }
    // Compare steady-state motion and verify equal nominal margins across window widths.
    let resting = OrbDynamics(), running = OrbDynamics()
    resting.parameters = OrbParameters(.idle)
    running.parameters = OrbParameters(.running)
    let initial = resting.phase
    for _ in 0..<300 {
      resting.step(toward: .idle, elapsed: 1.0 / 30)
      running.step(toward: .running, elapsed: 1.0 / 30)
    }
    precondition((resting.phase - initial) / (running.phase - initial) < 0.30)
    for width: CGFloat in [400, 500, 700, 900, 1400] {
      let size = DashboardTopSizing.orbDiameter(compact: width < 700)
      let textWidth = min(340, width - size - 24)
      let p = dashboardOrbPositions(width: width, orbSize: size, textWidth: textWidth, inset: 24)
      let left = p.orbCenter - size / 2 + 24
      let right = p.textStart - p.orbCenter - size / 2
      precondition(abs(left - right) < 0.0001 && left >= 24)
      precondition(p.textStart + textWidth <= width)
    }
    // Every hover path ends at the cursor. Secondary nodes are upstream,
    // and grabbing a burst locks its primary anchors without secondary nodes.
    var lightning = OrbLightning()
    let cursor = CGPoint(x: 100, y: 100)
    var sources: [CGPoint] = (0..<24).map { i in
        let angle = Double(i) * Double.pi / 12.0
        let x = 100.0 + 50.0 * cos(angle)
        let y = 100.0 + 50.0 * sin(angle)
        return CGPoint(x: x, y: y)
    }
    let brightness = Array(repeating: 0.8, count: sources.count)
    var sawSecondary = false, sawGrab = false, maximum = 0, visibleTicks = 0
    var burstCounts = Set<Int>()
    for _ in 0..<3000 {
      sources = sources.map { CGPoint(x: $0.x + 0.0001, y: $0.y) }
      let frames = lightning.advance(elapsed: 1.0 / 30, cursor: cursor, points: sources, brightness: brightness)
      maximum = max(maximum, frames.count)
      if !frames.isEmpty {
        visibleTicks += 1
        burstCounts.insert(frames.count)
        precondition(frames.count >= OrbLightning.minimumBolts)
      }
      precondition(frames.count <= OrbLightning.hoverMaximumBolts)
      for frame in frames {
        precondition(!frame.isTether)
        precondition((0...1).contains(frame.opacity))
        precondition(frame.vertices.count >= 2 && frame.vertices.count <= 19)
        precondition(sources.indices.contains(frame.sourceID))
        precondition(frame.vertices.contains(where: { samePoint($0, sources[frame.sourceID]) }))
        precondition(samePoint(frame.vertices.last, cursor))
        if let secondary = frame.secondaryID {
          precondition(secondary != frame.sourceID && sources.indices.contains(secondary))
          precondition(samePoint(frame.vertices.first, sources[secondary]))
          sawSecondary = true
        } else {
          precondition(samePoint(frame.vertices.first, sources[frame.sourceID]))
        }
        precondition(frame.vertices.allSatisfy { $0.x.isFinite && $0.y.isFinite })
      }
      if !sawGrab && frames.contains(where: { $0.secondaryID != nil }) {
        var grabbed = lightning
        let held = grabbed.advance(elapsed: 0, cursor: cursor, points: sources, brightness: brightness, holding: true)
        precondition(Set(held.map(\.sourceID)) == Set(frames.map(\.sourceID)))
        precondition(held.allSatisfy { $0.secondaryID == nil && samePoint($0.vertices.first, sources[$0.sourceID]) && samePoint($0.vertices.last, cursor) })
        sawGrab = true
      }
    }
    precondition(sawSecondary && sawGrab && maximum == 4)
    precondition(burstCounts == Set(2...4))
    precondition(visibleTicks > 0 && visibleTicks < 1500)
    var frames: [OrbBoltFrame] = []
    for _ in 0..<30 {
      frames = lightning.advance(elapsed: 1.0 / 30, cursor: nil, points: sources, brightness: brightness)
    }
    precondition(frames.isEmpty)
    var heldLightning = OrbLightning()
    var anchors = Set<Int>()
    let far = CGPoint(x: 380, y: -90)
    for tick in 0..<120 {
      let target = tick < 8 ? cursor : far
      sources = sources.map { CGPoint(x: $0.x + 0.02, y: $0.y - 0.01) }
      let heldFrames = heldLightning.advance(elapsed: 1.0 / 30, cursor: target,
        points: sources, brightness: brightness, holding: true)
      let ids = Set(heldFrames.map(\.sourceID))
      precondition((OrbLightning.minimumBolts...OrbLightning.maximumBolts).contains(ids.count))
      if tick == 0 { anchors = ids }
      precondition(ids == anchors)
      for frame in heldFrames {
        precondition(frame.isTether)
        precondition(frame.secondaryID == nil)
        precondition(samePoint(frame.vertices.first, sources[frame.sourceID]))
        precondition(samePoint(frame.vertices.last, target))
        precondition(frame.opacity > 0) // Visible on first mouse-down.
        precondition(frame.vertices.allSatisfy { $0.x.isFinite && $0.y.isFinite })
      }
    }
    let released = heldLightning.advance(elapsed: 0, cursor: nil,
      points: sources, brightness: brightness)
    precondition(Set(released.map(\.sourceID)) == anchors)
    precondition(released.allSatisfy {
      $0.isTether && $0.secondaryID == nil && samePoint($0.vertices.last, far)
    })
    for _ in 0..<12 {
      frames = heldLightning.advance(elapsed: 1.0 / 30, cursor: nil,
        points: sources, brightness: brightness)
    }
    precondition(frames.isEmpty)
    // A snap clears the stretched tethers, with no recoil or impact frames.
    heldLightning = OrbLightning()
    precondition(heldLightning.advance(elapsed: 0, cursor: nil, points: sources,
      brightness: brightness).isEmpty)
    let area = CGRect(x: 0, y: 0, width: 200, height: 200)
    let near = CGPoint(x: sources[0].x + 12, y: sources[0].y)
    precondition(OrbHitTest.contains(near, in: area, centers: sources))
    precondition(!OrbHitTest.contains(CGPoint(x: -1, y: 10), in: area, centers: sources))
    let fresh = heldLightning.advance(elapsed: 0, cursor: near, points: sources,
      brightness: brightness, holding: true)
    precondition(!fresh.isEmpty && fresh.allSatisfy { $0.opacity > 0 && samePoint($0.vertices.last, near) })
    print("Orb snap OK: immediate tether reset and re-grab")
    // Pulse density and pattern rise with distance, independent of rendering.
    precondition(OrbHapticCadence.tension(distance: 0) == 0)
    precondition(OrbHapticCadence.tension(distance: 100) == 0.5)
    precondition(OrbHapticCadence.tension(distance: 400) == 1)
    var cadence = OrbHapticCadence()
    precondition(cadence.pulse(at: 0, holding: false, tension: 0) == nil)
    precondition(cadence.pulse(at: 0, holding: true, tension: 0) == .generic)
    precondition(cadence.pulse(at: 0.01, holding: true, tension: 1) == nil)
    precondition(cadence.pulse(at: 0.02, holding: true, tension: 1) == .levelChange)
    precondition(cadence.pulse(at: 0.04, holding: true, tension: 1) == .levelChange)
    precondition(cadence.pulse(at: 0.06, holding: true, tension: 0.5) == nil)
    precondition(cadence.pulse(at: 0.09, holding: true, tension: 0.5) == .levelChange)
    precondition(cadence.pulse(at: 0.10, holding: false, tension: 1) == nil)
    precondition(cadence.pulse(at: 0.11, holding: true, tension: 0.25) == .alignment)
    precondition(cadence.pulse(at: 0.12, holding: false, tension: 1) == nil)
    func pulses(_ tension: Double) -> Int {
      var cadence = OrbHapticCadence()
      return (0..<100).filter { cadence.pulse(at: Double($0) / 100, holding: true, tension: tension) != nil }.count
    }
    precondition(pulses(0) == 5)
    precondition(pulses(0) < pulses(0.5) && pulses(0.5) < pulses(1))
    precondition(pulses(1) == 50)
    // A held, stationary or retracting cursor cannot generate haptic requests.
    var drag = OrbDragTension()
    precondition(drag.move(distance: 0, at: 0) == nil)
    precondition(drag.move(distance: 50, at: 0.1) == .alignment)
    precondition(drag.move(distance: 50, at: 1) == nil)
    precondition(drag.move(distance: 49, at: 2) == nil)
    precondition(drag.move(distance: 220, at: 3) == .levelChange)
    precondition(drag.move(distance: 220, at: 4) == nil)
    precondition(!drag.broken)
    precondition(drag.move(distance: 260, at: 5) == nil && drag.broken)
    precondition(drag.move(distance: 20, at: 6) == nil && drag.broken)
    precondition(drag.move(distance: 230, at: 7) == nil && drag.broken)
    drag = OrbDragTension()
    precondition(!drag.broken && drag.move(distance: 200, at: 8) == .levelChange)
    print("Session motion, restriction precedence, event deduplication, timer, projection, equal margins, locked tethers and haptic cadence OK")
  }
}
