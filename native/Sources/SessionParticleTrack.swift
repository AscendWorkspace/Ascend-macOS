import SwiftUI

struct SessionParticleTrack: View {
  private struct TimerSnapshot: Equatable {
    let sessionID: String?
    let progress: Double
    let cue: MotionCue?

    var visibleProgress: Double { sessionID == nil ? 0 : progress }
  }

  private struct Departure {
    let simulation: SessionParticleSimulation
    let progress: Double
    let started: TimeInterval
  }

  @Environment(\.colorScheme) private var scheme
  @Environment(\.locale) private var locale
  @State private var flowStarted: TimeInterval?
  @State private var previousFlowTime: TimeInterval = 0
  @State private var displayed: TimerSnapshot?
  @State private var simulation = SessionParticleSimulation()
  @State private var departure: Departure?
  let sessionID: String?
  let progress: Double
  let cue: MotionCue?
  let isCounting: Bool
  let animate: Bool

  private var snapshot: TimerSnapshot {
    TimerSnapshot(sessionID: sessionID, progress: progress, cue: cue)
  }

  var body: some View {
    let _ = locale
    let visibleProgress = (displayed ?? snapshot).visibleProgress
    let frameRate = ProcessInfo.processInfo.isLowPowerModeEnabled ? 30.0 : 60.0
    TimelineView(.animation(minimumInterval: 1 / frameRate,
                            paused: !animate || (visibleProgress == 0 && departure == nil))) { _ in
      let flowTime = previousFlowTime + (flowStarted.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0)
      ZStack {
        if let departure {
          ParticleField(progress: departure.progress, time: flowTime, simulation: departure.simulation)
        }
        if visibleProgress > 0 {
          ParticleField(progress: visibleProgress, time: flowTime, simulation: simulation)
            .animation(animate && isCounting ? .linear(duration: 0.5) : nil, value: visibleProgress)
        }
      }
    }
    .frame(maxWidth: .infinity).frame(height: 10)
    .background(scheme == .dark ? Color(white: 0.15) : AppChrome.lightTrack, in: Capsule())
    .clipShape(Capsule())
    .onAppear {
      displayed = snapshot
      setAnimating(animate)
    }
    .onChange(of: snapshot, perform: updateSnapshot)
    .onChange(of: animate, perform: setAnimating)
    .task(id: departure?.started) {
      guard departure != nil else { return }
      try? await Task.sleep(nanoseconds: 1_150_000_000)
      if !Task.isCancelled { departure = nil }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Progress")
    .accessibilityValue(L("%d percent", Int(progress * 100)))
  }

  private func updateSnapshot(_ next: TimerSnapshot) {
    if let previous = displayed {
      let action = next.cue
      let exits = action != previous.cue && action?.sessionID == previous.sessionID
        && (action?.effect == .cancelled || action?.effect == .reset)
      if exits && animate && previous.visibleProgress > 0 {
        simulation.beginDrain(visibleProgress: previous.visibleProgress)
        departure = Departure(simulation: simulation, progress: previous.visibleProgress,
                              started: ProcessInfo.processInfo.systemUptime)
      }
      if exits || next.sessionID != previous.sessionID { simulation = SessionParticleSimulation() }
    }
    displayed = next
  }

  private func setAnimating(_ enabled: Bool) {
    let now = ProcessInfo.processInfo.systemUptime
    if enabled {
      if flowStarted == nil { flowStarted = now }
    } else {
      if let start = flowStarted { previousFlowTime += now - start }
      flowStarted = nil
      departure = nil
    }
  }
}

private struct ParticleField: View, Animatable {
  @Environment(\.colorScheme) private var scheme
  nonisolated var progress: Double
  let time: TimeInterval
  let simulation: SessionParticleSimulation

  nonisolated var animatableData: Double {
    get { progress }
    set { progress = newValue }
  }

  var body: some View {
    Canvas { context, size in
      guard size.width > 0, size.height > 0 else { return }
      simulation.advance(to: time, size: size)
      let draining = simulation.isDraining
      let taper = SessionParticleTaper(width: size.width, progress: progress)
      let ramp = simulation.drainRamp
      let fadeStart = taper.start + (size.width * 0.86 - taper.start) * ramp
      let fadeEnd = taper.front + (size.width - taper.front) * ramp
      func shading(_ color: Color) -> GraphicsContext.Shading {
        guard fadeStart < fadeEnd else { return .color(color) }
        let fade = Gradient(stops: [
          .init(color: color, location: 0),
          .init(color: color.opacity(0.45), location: 0.75),
          .init(color: .clear, location: 1),
        ])
        return .linearGradient(fade, startPoint: CGPoint(x: fadeStart, y: 0),
                               endPoint: CGPoint(x: fadeEnd, y: 0))
      }
      var dots = Path()
      var impacts = Path()
      for particle in simulation.particles {
        let radius = draining ? particle.radius : taper.radius(for: particle)
        guard radius > 0 else { continue }
        let rect = CGRect(x: particle.position.x - radius, y: particle.position.y - radius,
                          width: 2 * radius, height: 2 * radius)
        if particle.impactTime > 0 {
          impacts.addEllipse(in: rect)
        } else {
          dots.addEllipse(in: rect)
        }
      }

      let ink = AppStyle.progressInk(scheme: scheme)
      context.fill(dots, with: shading(ink.opacity(0.72)))
      context.fill(impacts, with: shading(ink))
    }
  }
}
