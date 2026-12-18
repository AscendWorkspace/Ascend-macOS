import Foundation

// Keep the clock representation independent of ActivityKit so its update policy
// can be tested on older SDKs. The system renders the running clock itself.
struct SessionActivityContent: Codable, Hashable {
  let title: String
  let phase: String
  let symbol: String
  let elapsedSeconds: Int
  let runningSince: Date?

  init(title: String, phase: String, symbol: String, seconds: Int, counting: Bool, now: Date) {
    self.title = String(title.prefix(160))
    self.phase = phase
    self.symbol = symbol
    elapsedSeconds = max(0, seconds)
    runningSince = counting ? now.addingTimeInterval(-Double(elapsedSeconds)) : nil
  }

  func needsUpdate(from previous: Self) -> Bool {
    if title != previous.title || phase != previous.phase || symbol != previous.symbol { return true }
    switch (runningSince, previous.runningSince) {
    case let (current?, old?): return abs(current.timeIntervalSince(old)) > 2
    case (nil, nil): return elapsedSeconds != previous.elapsedSeconds
    default: return true
    }
  }

  var frozenClock: String {
    let hours = elapsedSeconds / 3600
    let minutes = elapsedSeconds / 60 % 60
    let seconds = elapsedSeconds % 60
    if hours > 0 { return String(format: "%02d:%02d:%02d", hours, minutes, seconds) }
    return String(format: "%02d:%02d", minutes, seconds)
  }
}

#if ASCEND_LIVE_ACTIVITIES && canImport(ActivityKit)
import ActivityKit

@available(macOS 27.3, *)
struct SessionActivityAttributes: ActivityAttributes {
  typealias ContentState = SessionActivityContent
  let sessionID: String
}
#endif
