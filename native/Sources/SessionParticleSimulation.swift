import CoreGraphics
import Foundation
import simd

struct SessionParticleTaper {
  let front: Double
  let start: Double
  private let length: Double
  private let reachFactor: Double

  init(width: Double, progress: Double) {
    front = width * progress
    let taper = min(front * 0.75, width * (0.16 + 0.16 * progress))
    let nearEnd = min(1, max(0, (progress - 0.74) / 0.26))
    let completion = nearEnd * nearEnd * (3 - 2 * nearEnd)
    length = taper * (1 - completion)
    start = front - length
    reachFactor = 0.54 + 0.24 * progress
  }

  func radius(for particle: SessionParticleSimulation.Particle) -> Double {
    let reach = front - length * particle.fadeOffset * reachFactor
    let remaining = reach - particle.position.x
    guard remaining > 0 else { return 0 }
    if start == front { return particle.radius }
    return min(remaining, particle.radius * sqrt(min(1, remaining / (reach - start))))
  }
}

final class SessionParticleSimulation {
  struct Particle {
    static let maxRadius = 0.65
    var radius: Double
    let fadeOffset: Double
    var position: SIMD2<Double>
    var velocity: SIMD2<Double>
    var nextTurn: TimeInterval
    var impactTime: TimeInterval = 0

    mutating func collide(with other: inout Particle) {
      let offset = other.position - position
      let distanceSquared = simd_length_squared(offset)
      let contactDistance = radius + other.radius
      guard distanceSquared < contactDistance * contactDistance else { return }

      let distance = sqrt(distanceSquared)
      let normal = distance > 0 ? offset / distance : SIMD2(1, 0)
      let correction = normal * ((contactDistance - distance) / 2)
      position -= correction
      other.position += correction

      let closingSpeed = simd_dot(velocity - other.velocity, normal)
      guard closingSpeed > 0 else { return }
      let impulse = normal * (0.92 * closingSpeed)
      velocity -= impulse
      other.velocity += impulse
      if closingSpeed > 12 {
        impactTime = 0.07
        other.impactTime = 0.07
      }
    }
  }

  private(set) var particles: [Particle] = []
  var isDraining: Bool { drainStarted != nil }
  var drainRamp: Double {
    guard let drainStarted else { return 0 }
    let fraction = min(1, (simulationTime - drainStarted) / 0.24)
    return fraction * fraction * (3 - 2 * fraction)
  }
  private let stepInterval = 1.0 / 160
  private let maxReverseSpeed = 54.0
  private var drainStarted: TimeInterval?
  private var size = CGSize.zero
  private var previousTime: TimeInterval?
  private var remainingTime: TimeInterval = 0
  private var simulationTime: TimeInterval = 0

  func beginDrain(visibleProgress: Double) {
    guard !isDraining else { return }
    let taper = SessionParticleTaper(width: size.width, progress: visibleProgress)
    // Keep only the particles the timer had already revealed.
    particles = particles.compactMap { particle in
      let radius = taper.radius(for: particle)
      guard radius > 0 else { return nil }
      var outgoing = particle
      outgoing.radius = radius
      return outgoing
    }
    drainStarted = simulationTime
  }

  func advance(to time: TimeInterval, size: CGSize) {
    guard size.width > 0, size.height > 0 else { return }
    if size != self.size { resize(to: size) }
    let elapsed = time - (previousTime ?? time)
    guard elapsed >= 0 else { return }
    previousTime = time
    // Drop time spent offscreen so returning to Today never has to replay frames.
    remainingTime += min(elapsed, 0.08)
    while remainingTime >= stepInterval {
      simulationTime += stepInterval
      step()
      remainingTime -= stepInterval
    }
  }

  private func resize(to newSize: CGSize) {
    if !particles.isEmpty {
      let scale = SIMD2(newSize.width / size.width, newSize.height / size.height)
      for index in particles.indices { particles[index].position *= scale }
    }
    size = newSize
    guard !isDraining else { return }
    let count = Int((size.width * 1.5).rounded(.up))
    if particles.count > count { particles.removeLast(particles.count - count) }
    while particles.count < count {
      let radius = Double.random(in: 0.27...Particle.maxRadius)
      let margin = min(radius, size.height / 2)
      let reach = Double.random(in: 0...1)
      particles.append(Particle(
        radius: radius, fadeOffset: reach * reach,
        position: SIMD2(.random(in: 0..<size.width), .random(in: margin...(size.height - margin))),
        velocity: SIMD2(.random(in: -26...52), .random(in: -31...31)),
        nextTurn: simulationTime + .random(in: 0.16...0.55)))
    }
  }

  private func step() {
    let exitDrift = drainRamp * max(140, size.width * 1.48 + maxReverseSpeed)
    for index in particles.indices {
      var particle = particles[index]
      if simulationTime >= particle.nextTurn {
        particle.velocity += SIMD2(.random(in: -22...22), .random(in: -25...25))
        particle.nextTurn = simulationTime + .random(in: 0.16...0.55)
      }
      particle.velocity += (SIMD2(21, 0) - particle.velocity) * (0.95 * stepInterval)
      particle.velocity.x = min(64, max(-maxReverseSpeed, particle.velocity.x))
      particle.velocity.y = min(44, max(-44, particle.velocity.y))
      let horizontal = isDraining ? max(0, particle.velocity.x + exitDrift) : particle.velocity.x
      particle.position += SIMD2(horizontal, particle.velocity.y) * stepInterval
      particle.impactTime = max(0, particle.impactTime - stepInterval)
      particles[index] = particle
    }

    particles.sort { $0.position.x < $1.position.x }
    // The sweep uses positions before resolving contacts because bounces can change their order.
    let sweepPositions = particles.map { $0.position.x }
    for first in particles.indices {
      var particle = particles[first]
      for second in (first + 1)..<particles.count {
        if sweepPositions[second] - sweepPositions[first] > 4 * Particle.maxRadius { break }
        particle.collide(with: &particles[second])
      }
      particles[first] = particle
    }

    for index in particles.indices {
      var particle = particles[index]
      if !isDraining && (particle.position.x < 0 || particle.position.x >= size.width) {
        particle.position.x.formTruncatingRemainder(dividingBy: size.width)
        if particle.position.x < 0 { particle.position.x += size.width }
      }
      let margin = min(particle.radius, size.height / 2)
      if particle.position.y < margin {
        particle.position.y = margin
        particle.velocity.y = abs(particle.velocity.y)
      } else if particle.position.y > size.height - margin {
        particle.position.y = size.height - margin
        particle.velocity.y = -abs(particle.velocity.y)
      }
      particles[index] = particle
    }
    if isDraining { particles.removeAll { $0.position.x - $0.radius >= size.width } }
  }
}
