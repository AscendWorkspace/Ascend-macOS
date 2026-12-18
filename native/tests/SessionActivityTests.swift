import Foundation

@main struct SessionActivityTests {
  static func main() {
    let now = Date(timeIntervalSince1970: 10000)
    func content(_ seconds: Int, counting: Bool = true, offset: Double = 0,
                 phase: String = "Running", title: String = "Quest") -> SessionActivityContent {
      SessionActivityContent(title: title, phase: phase, symbol: "timer", seconds: seconds,
                             counting: counting, now: now.addingTimeInterval(offset))
    }
    let start = content(10)
    precondition(start.runningSince == now.addingTimeInterval(-10))
    precondition(!content(11, offset: 1).needsUpdate(from: start))
    precondition(!content(11, offset: 2).needsUpdate(from: start))
    precondition(content(11, offset: 5).needsUpdate(from: start)) // engine drift
    let paused = content(11, counting: false, offset: 1, phase: "Paused")
    precondition(paused.runningSince == nil && paused.frozenClock == "00:11")
    precondition(paused.needsUpdate(from: start))
    precondition(!content(11, counting: false, offset: 60, phase: "Paused").needsUpdate(from: paused))
    precondition(content(11, offset: 60).needsUpdate(from: paused)) // resume
    precondition(content(0, offset: 3).needsUpdate(from: start)) // reset
    precondition(content(11, offset: 1, phase: "Focus").needsUpdate(from: start))
    precondition(content(11, offset: 1, title: "Renamed").needsUpdate(from: start))
    precondition(content(3661, counting: false).frozenClock == "01:01:01")
    precondition(content(-10, counting: false).frozenClock == "00:00")
    precondition(content(0, title: String(repeating: "a", count: 1000)).title.count == 160)
    print("Live Activity clock policy passed")
  }
}
