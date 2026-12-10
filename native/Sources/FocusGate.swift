import AppKit
import Foundation
import Darwin
import UniformTypeIdentifiers

enum FocusList {
  static let limit = 24
  static func site(_ raw: String) -> String? {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !text.isEmpty, text.count <= 300 else { return nil }
    for prefix in ["https://", "http://"] where text.hasPrefix(prefix) {
      text.removeFirst(prefix.count)
    }
    if let index = text.firstIndex(where: { "/?#".contains($0) }) {
      text = String(text[..<index])
    }
    if let at = text.lastIndex(of: "@") {
      text = String(text[text.index(after: at)...])
    }
    if text.hasPrefix("www.") { text.removeFirst(4) }
    if let colon = text.firstIndex(of: ":") {
      let port = text[text.index(after: colon)...]
      guard !port.isEmpty, port.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
      text = String(text[..<colon])
    }
    while text.hasPrefix(".") { text.removeFirst() }
    while text.hasSuffix(".") { text.removeLast() }
    guard !text.isEmpty, text.count <= 253, text == "localhost" || text.contains(".") else {
      return nil
    }
    for label in text.split(separator: ".", omittingEmptySubsequences: false) {
      guard !label.isEmpty, label.count <= 63, !label.hasPrefix("-"), !label.hasSuffix("-") else {
        return nil
      }
      guard label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
        return nil
      }
    }
    return text
  }
  static func applicationName(_ bundle: String) -> String {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
      return bundle
    }
    return FileManager.default.displayName(atPath: url.path)
  }
  static func summary(_ skill: Skill) -> String {
    guard skill.restrictsFocus else { return L("Timer runs in any app.") }
    let entries = (skill.focusApps.map { applicationName($0) } + skill.focusSites)
      .joined(separator: ", ")
    return skill.focusListMode == .onlyListed
      ? L("Timer runs in %@.", entries) : L("Timer pauses in %@.", entries)
  }
  @MainActor static func chooseApplication() -> URL? {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.application]
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.prompt = L("Add")
    return panel.runModal() == .OK ? panel.url : nil
  }
}

enum FocusSiteObservation: Equatable, Sendable {
  case observed(String?)
  case unavailable
}

struct FocusReport: Sendable {
  let sessionID: String
  let bundleID: String
  let site: FocusSiteObservation
  let observedAtMS: UInt64
}

enum FocusBrowser {
  private static let applications: [String: (name: String, safari: Bool)] = [
    "com.apple.Safari": ("Safari", true),
    "com.google.Chrome": ("Google Chrome", false),
    "com.google.Chrome.canary": ("Google Chrome Canary", false),
    "com.brave.Browser": ("Brave Browser", false),
    "com.microsoft.edgemac": ("Microsoft Edge", false),
    "com.microsoft.Edge": ("Microsoft Edge", false),
    "company.thebrowser.Browser": ("Arc", false),
    "com.operasoftware.Opera": ("Opera", false),
    "com.vivaldi.Vivaldi": ("Vivaldi", false),
    "org.chromium.Chromium": ("Chromium", false),
  ]
  static func knows(_ bundle: String) -> Bool { applications[bundle] != nil }
  @MainActor static func read(_ bundle: String, completion: @escaping @MainActor @Sendable (FocusSiteObservation) -> Void) {
    guard let application = applications[bundle] else {
      completion(.unavailable)
      return
    }
    let property =
      application.safari
      ? "URL of current tab of front window" : "URL of active tab of front window"
    let source = "tell application \"\(application.name)\" to get \(property)"
    readOutput(executable: URL(fileURLWithPath: "/usr/bin/osascript"), arguments: ["-e", source], completion: completion)
  }
  /// Both output and execution time are bounded, including children that ignore SIGTERM.
  static func readOutput(
    executable: URL, arguments: [String], timeout: TimeInterval = 8,
    completion: @escaping @MainActor @Sendable (FocusSiteObservation) -> Void
  ) {
    DispatchQueue.global(qos: .utility).async {
      let process = Process()
      process.executableURL = executable
      process.arguments = arguments
      let output = Pipe()
      process.standardOutput = output
      process.standardError = FileHandle.nullDevice
      var observation = FocusSiteObservation.unavailable
      defer {
        if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
        try? output.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        DispatchQueue.main.async { [observation] in completion(observation) }
      }
      do { try process.run() } catch { return }
      let fd = output.fileHandleForReading.fileDescriptor
      let flags = fcntl(fd, F_GETFL)
      guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else { return }
      let deadline = ProcessInfo.processInfo.systemUptime + timeout
      var data = Data()
      var chunk = [UInt8](repeating: 0, count: 4096)
      var eof = false
      while ProcessInfo.processInfo.systemUptime < deadline {
        if !eof {
          var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
          let ready = poll(&descriptor, 1, 50)
          if ready < 0 && errno != EINTR { return }
          if ready > 0 {
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count > 0 {
              guard data.count + count <= 64 * 1024 else { return }
              data.append(contentsOf: chunk.prefix(count))
            } else if count == 0 {
              eof = true
            } else if errno != EAGAIN && errno != EINTR { return }
          }
        }
        if eof {
          if !process.isRunning {
            if process.terminationStatus == 0 {
              let url = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
              if url == "missing value" {
                observation = .observed(nil)
              } else if let components = URLComponents(string: url), components.scheme != nil {
                observation = .observed(components.host.flatMap(FocusList.site))
              }
            }
            return
          }
          // A child can close stdout and keep running. Do not waitUntilExit indefinitely.
          Thread.sleep(forTimeInterval: 0.01)
        }
      }
    }
  }
}

@MainActor final class FocusReporter {
  var onReport: ((FocusReport) -> Void)?
  var onActivate: (() -> Void)?
  private struct Scope: Equatable {
    let sessionID: String
    let readSite: Bool
    let listedApps: [String]
  }
  private var scope: Scope?
  private var observer: NSObjectProtocol?
  private var bundle = ""
  private var siteObservation = FocusSiteObservation.unavailable
  private var siteObservedAt: TimeInterval?
  private var siteObservedAtMS: UInt64?
  private var readStartedAt: TimeInterval?
  private var readStartedAtMS: UInt64?
  private let now: () -> TimeInterval
  private let wallTimeMS: () -> UInt64
  private let currentBundle: () -> String
  private let readHost: @MainActor (String, @escaping @MainActor @Sendable (FocusSiteObservation) -> Void) -> Void
  private var reading = false
  private var generation = 0
  init(
    currentBundle: @escaping () -> String = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "" },
    now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    wallTimeMS: @escaping () -> UInt64 = { UInt64(max(0, Date().timeIntervalSince1970 * 1000)) },
    readHost: @escaping @MainActor (String, @escaping @MainActor @Sendable (FocusSiteObservation) -> Void) -> Void = FocusBrowser.read
  ) {
    self.now = now
    self.wallTimeMS = wallTimeMS
    self.currentBundle = currentBundle
    self.readHost = readHost
  }
  func start() {
    guard observer == nil else { return }
    // Headless tests are not app bundles. NSWorkspace can deliver activation
    // events there and trip a main-actor check with SIGTRAP.
    guard Bundle.main.bundleURL.pathExtension == "app" else { return }
    observer = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] _ in
      // assumeIsolated traps with SIGTRAP when AppKit's main queue is not the Swift
      // main actor, which is what happens in the headless CI process.
      Task { @MainActor in self?.onActivate?() }
    }
  }
  func stop() {
    invalidate()
    if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    observer = nil
  }
  func invalidate() {
    generation += 1
    reading = false
    scope = nil
    siteObservation = .unavailable
    siteObservedAt = nil
    siteObservedAtMS = nil
    readStartedAt = nil
    readStartedAtMS = nil
  }
  func sample(sessionID: String, readSite: Bool, skipSiteFor listedApps: [String] = []) {
    let current = currentBundle()
    let now = self.now()
    let observedAtMS = wallTimeMS()
    let nextScope = Scope(sessionID: sessionID, readSite: readSite, listedApps: listedApps)
    if scope != nextScope || current != bundle {
      // A late browser reply must not cross a session, pause, rules, or app change.
      invalidate()
      scope = nextScope
      bundle = current
    }
    guard readSite, !listedApps.contains(current), FocusBrowser.knows(current) else {
      onReport?(FocusReport(sessionID: sessionID, bundleID: current, site: .observed(nil), observedAtMS: observedAtMS))
      return
    }
    if siteObservedAt.map({ now - $0 >= 2 }) ?? true { siteObservation = .unavailable }
    // Repeated samples while a browser read is pending describe the same
    // unknown observation. A newer timestamp would incorrectly supersede that
    // read's eventual (still fresh) success in the engine's ordering check.
    let pendingTime = reading && readStartedAt.map({ now - $0 < 2 }) == true
      ? readStartedAtMS : nil
    onReport?(FocusReport(sessionID: sessionID, bundleID: current, site: siteObservation,
      observedAtMS: siteObservation == .unavailable ? (pendingTime ?? observedAtMS) : (siteObservedAtMS ?? observedAtMS)))
    guard !reading else { return }
    reading = true
    readStartedAt = now
    readStartedAtMS = observedAtMS
    generation += 1
    let token = generation
    readHost(current) { [weak self] found in
      guard let self, self.generation == token else { return }
      self.reading = false
      self.readStartedAt = nil
      self.readStartedAtMS = nil
      guard self.bundle == current, self.currentBundle() == current else { return }
      self.siteObservation = self.now() - now < 2 ? found : .unavailable
      self.siteObservedAt = self.siteObservation == .unavailable ? nil : now
      self.siteObservedAtMS = self.siteObservation == .unavailable ? nil : observedAtMS
      self.onReport?(FocusReport(sessionID: sessionID, bundleID: current, site: self.siteObservation,
        observedAtMS: self.siteObservation == .unavailable ? self.wallTimeMS() : observedAtMS))
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 9) { [weak self] in
      guard let self, self.generation == token else { return }
      self.reading = false
      self.readStartedAt = nil
      self.readStartedAtMS = nil
      self.generation += 1
      self.siteObservation = .unavailable
      self.siteObservedAt = nil
      self.siteObservedAtMS = nil
    }
  }
  isolated deinit {
    if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
  }
}
