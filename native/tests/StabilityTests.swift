import AppKit
import Combine
import Foundation

extension Notification.Name { static let ascendSave = Notification.Name("dev.ascend.save") }

private final class WeakReference<T: AnyObject> {
  weak var value: T?
  init(_ value: T?) { self.value = value }
}

@main struct StabilityTests {
  static func main() {
    // AppKit calls in this process must see a real main run loop. Without it, CI's
    // macOS runner hits a libdispatch queue check and the test dies with SIGTRAP.
    NSApplication.shared.setActivationPolicy(.prohibited)
    Task { @MainActor in
      do {
        try await run()
        fflush(stdout)
        exit(0)
      } catch {
        fputs("StabilityTests failed: \(error)\n", stderr)
        fflush(stderr)
        exit(1)
      }
    }
    NSApplication.shared.run()
  }
  @MainActor static func request(_ engine: EngineProcess, _ payload: [String: any Sendable]) async -> Result<
    Response, Error
  > {
    await withCheckedContinuation { continuation in
      engine.send(payload) { continuation.resume(returning: $0) }
    }
  }
  private static func fail(_ message: String) -> Never {
    fputs("StabilityTests: \(message)\n", stderr)
    fflush(stderr)
    exit(1)
  }
  private static func require(_ condition: Bool, _ message: String) {
    if !condition { fail(message) }
  }
  private static func mark(_ name: String) {
    fputs("stage \(name)\n", stderr)
    fflush(stderr)
  }
  private static func waitReleased<T: AnyObject>(_ ref: WeakReference<T>, _ message: String) async throws {
    for _ in 0..<250 {
      if ref.value == nil { return }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    require(false, message)
  }
  @MainActor private static func checkSessionEffects(in directory: URL) async throws {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let engine = try EngineProcess(executableURL: root.appendingPathComponent("target/release/ascend-engine"),
                                   arguments: ["--data-dir", directory.path])
    let store = Store(engine: engine, startMonitoring: false)
    defer { store.shutdown() }

    func waitForReply() async throws {
      for _ in 0..<500 where store.busy { try await Task.sleep(nanoseconds: 10_000_000) }
      require(!store.busy, "Session command timed out")
    }
    try await waitForReply()
    guard let engineDirectory = ProcessInfo.processInfo.environment["ASCEND_ENGINE_DIR"] else {
      fail("ASCEND_ENGINE_DIR is required for integration tests")
    }
    let fixture = URL(fileURLWithPath: engineDirectory).appendingPathComponent("fixtures/sample-profile.json")
    store.send("preview_import", ["path": fixture.path])
    try await waitForReply()
    store.send("confirm_import")
    try await waitForReply()
    require(store.motionCue == nil, "Import replayed a session effect")
    guard let quest = store.state?.quests.first(where: { $0.kind != "Habit" && store.available($0) })
    else { fail("Test profile has no available quest") }
    store.startSession(quest.id)
    try await waitForReply()
    guard let active = store.state?.active else { fail("Session did not start") }
    require(store.motionCue?.effect == .started, "Missing confirmed start")
    // A compact clock tick must update the clock without publishing the full
    // profile snapshot or repeatedly setting the unchanged busy flag.
    var profileUpdates = 0, busyUpdates = 0, clockUpdates = 0
    let profileObserver = store.$stateSnapshot.dropFirst().sink { _ in profileUpdates += 1 }
    let busyObserver = store.$busy.dropFirst().sink { _ in busyUpdates += 1 }
    let clockObserver = store.sessionTime.$elapsedSeconds.dropFirst().sink { _ in clockUpdates += 1 }
    try await Task.sleep(nanoseconds: 1_300_000_000)
    var tickDone = false
    store.send("tick") { tickDone = true }
    for _ in 0..<500 where !tickDone { try await Task.sleep(nanoseconds: 10_000_000) }
    profileObserver.cancel(); busyObserver.cancel(); clockObserver.cancel()
    require(tickDone && clockUpdates == 1 && profileUpdates == 0 && busyUpdates == 0,
            "Clock-only tick invalidated the profile or busy state")
    require(store.state?.active?.elapsed_seconds == store.sessionTime.elapsedSeconds && store.sessionTime.elapsedSeconds > 0,
            "Clock-only tick lost authoritative elapsed time")
    store.send("notes", ["id": active.id, "text": "Draft"])
    require(store.latestNotes(for: active) == "Draft", "Reopening an editor lost its pending draft")
    store.finish()
    try await waitForReply()
    require(store.sheet != nil && store.state?.active?.running == false, "Finish did not pause for review")
    require(store.motionCue?.effect != .completed, "Opening the form rewarded an unsaved session")
    store.sheet = nil
    var payload: [String: any Sendable] = ["id": active.id, "quest_id": quest.id, "seconds": 60,
                                  "result": "", "finish": false]
    store.send("complete", payload)
    try await waitForReply()
    require(store.error != nil && store.motionCue?.effect != .completed, "Rejected save played completion")
    store.error = nil
    payload["result"] = "Practice review"
    store.send("complete", payload)
    try await waitForReply()
    let completion = store.motionCue
    require(completion?.effect == .completed && completion?.sessionID == active.id, "Missing saved event")
    store.send("complete", payload)
    try await waitForReply()
    require(store.motionCue == completion, "Idempotent save replayed its effect")
    store.startSession(quest.id)
    try await waitForReply()
    store.send("reset_timer")
    try await waitForReply()
    require(store.motionCue?.effect == .reset && store.state?.active?.elapsed_seconds == 0, "Invalid reset")
    guard let next = store.state?.active else { fail("Reset dropped session") }
    store.send("discard_session", ["id": next.id])
    try await waitForReply()
    require(store.motionCue?.effect == .cancelled && store.state?.active == nil, "Invalid discard")

    guard let workspace = store.aiWorkspace else { fail("Missing workspace for plan validation") }
    let countBeforePlan = store.state?.quests.count
    let created = AIQuestBatchCreate(ref: "new:chapter", title: "Test chapter", outcome: "Complete the chapter",
      skill_id: quest.skill_id, minutes: 60, planned_sessions: 3, priority: 2, difficulty: 1,
      steps: ["Rewrite", "Examples", "Practice", "Extra practice"], dependencies: [])
    let plan = AIPendingPlan(id: UUID(), workspace: workspace,
      batch: AIQuestBatch(creates: [created], updates: [], deletes: []), archives: [], referenceTitles: [:])
    try await store.validateAIQuestPlan(plan)
    require(store.state?.quests.count == countBeforePlan, "Preview changed the profile")
    let receipt = try await store.applyAIQuestPlan(plan)
    let recovered = try await store.aiReceipt(for: plan)
    require(receipt.created == 1 && recovered?.quest_ids == receipt.quest_ids, "IPC lost the committed operation")
    require(store.state?.quests.last(where: { $0.title == created.title })?.sessionTarget == 3,
            "The typed IPC plan changed quest parameters")

    guard let state = store.state, let updatedWorkspace = store.aiWorkspace,
          let id = receipt.quest_ids.first?.id, let original = state.quest(id),
          let skill = state.skills.first(where: { $0.id != original.skill_id && $0.domain != "Recovery" }) else {
      fail("Missing profile records for the edit test")
    }
    let prompt = "Update the chapter and move it to the other skill"
    let arguments = """
      {"updates":[{"id":"\(id)","title":"Advanced chapter","outcome":"Complete the exercises","skill_id":"\(skill.id)",
      "kind":"Project","minutes":45,"planned_sessions":2,"priority":3,"difficulty":1.5,"bonus_milli":1000,
      "deadline":"2030-01-03","steps":["Read the chapter","Practice"],"completed_step_indices":[0],
      "dependencies":["\(quest.id)"],"status":"Paused"}]}
      """
    guard let raw = AIStreamParser.decodePlan(arguments) else { fail("Quest editor fields did not parse") }
    let context = try AIContext.plannerSnapshot(state: state, summary: store.summary, prompt: prompt, focusSkill: nil,
      referencedQuests: [id], dialogue: [])
    let edit = try AIContext.prepareProposal(raw, state: state, context: context, permissions: .all, scope: nil, prompt: prompt)
    let editPlan = AIPendingPlan(id: UUID(), workspace: updatedWorkspace, batch: edit.batch, archives: edit.archives, referenceTitles: [:])
    try await store.validateAIQuestPlan(editPlan)
    require(store.state?.quest(id) == original, "Validation wrote an unconfirmed quest edit")
    let editReceipt = try await store.applyAIQuestPlan(editPlan)
    guard let saved = store.state?.quest(id) else { fail("Missing edited quest") }
    require(editReceipt.updated == 1 && saved.title == "Advanced chapter" && saved.outcome == "Complete the exercises"
      && saved.skill_id == skill.id && saved.kind == "Project" && saved.estimate_minutes == 45 && saved.sessionTarget == 2
      && saved.priority == 3 && saved.difficulty == 1.5 && saved.bonus_milli == 1000 && saved.deadline == "2030-01-03"
      && saved.dependencies == [quest.id] && saved.status == "Paused"
      && saved.questSteps.map(\.title) == ["Read the chapter", "Practice"] && saved.questSteps.map(\.done) == [true, false],
      "The confirmed plan lost a quest editor field")
    mark("actual AI service request policy")
    RecoveryURLProtocol.status = 200
    RecoveryURLProtocol.resetCapture()
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [RecoveryURLProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let service = AIService(transport: AITransport(session: session),
      files: AIConversationFiles(directory: directory.appendingPathComponent("request-policy")),
      initialProvider: .apiKey, contextSharing: true, writeCredential: { _, _ in },
      readCredential: { $0 == "api-key" ? Data("isolated-test-key".utf8) : nil })
    service.attach(to: store, workspace: store.aiWorkspace)
    for _ in 0..<500 where service.loadingCredentials || service.loadingConversation || service.connecting {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    let count = store.state?.quests.count
    require(service.send("Explain how parallel prerequisites in my quests change what I can practice next.", store: store),
      "Actual service did not accept the informational request")
    for _ in 0..<500 where service.working { try await Task.sleep(nanoseconds: 10_000_000) }
    guard let bytes = RecoveryURLProtocol.capturedBody(),
          let wire = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { fail("Actual service never sent a request") }
    require((wire["tools"] as? [[String: Any]])?.isEmpty == false, "Shipped context-enabled planner policy drifted from its wire test")
    require(store.state?.quests.count == count && !service.hasProposal, "An informational response changed domain state")
    await service.prepareToTerminate()
  }

  @MainActor private static func credentialWriteTests(directory: URL) async throws {
    mark("delayed Keychain writes and deletion")
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [RecoveryURLProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let credentials = ChatGPTCredentials(clientID: "oaiapp_write_test", subject: "write-test", email: "",
      accessToken: "test-access", refreshToken: "test-refresh", idToken: "test-identity",
      expires: Date().addingTimeInterval(3600), scope: "chatgpt.tokens.use.direct")
    let data = try JSONEncoder().encode(credentials)
    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let ai = AIService(transport: AITransport(session: session),
      files: AIConversationFiles(directory: directory.appendingPathComponent("sign-out")),
      initialProvider: .chatGPT, autoLoadModels: false,
      writeCredential: { name, bytes in
        require(!Thread.isMainThread, "Keychain writes must not block drawing")
        require(name == "chatgpt", "Wrong credential changed during sign-out")
        let value = try JSONDecoder().decode(ChatGPTCredentials.self, from: bytes)
        require(value.accessToken.isEmpty && value.refreshToken.isEmpty && value.idToken.isEmpty,
          "Sign-out did not clear the stored secrets")
        entered.signal()
        require(release.wait(timeout: .now() + 5) == .success, "Main actor could not release Keychain write")
      }, readCredential: { $0 == "chatgpt" ? data : nil })
    // A zero-timeout semaphore probe never waits for a signal. Keep the
    // synchronous probe separate from the suspending polling loop.
    func tryAcquire(_ signal: DispatchSemaphore) -> Bool {
      signal.wait(timeout: .now()) == .success
    }
    func waitEntered(_ signal: DispatchSemaphore) async throws {
      for _ in 0..<500 {
        if tryAcquire(signal) { return }
        try await Task.sleep(nanoseconds: 5_000_000)
      }
      fail("Credential operation did not start")
    }
    for _ in 0..<500 where ai.loadingCredentials { try await Task.sleep(nanoseconds: 5_000_000) }
    ai.signOut()
    try await waitEntered(entered)
    require(ai.connecting && ai.connected, "Account changed before its Keychain write completed")
    ai.selectProvider(.apiKey)
    require(ai.provider == .chatGPT, "Provider changed during credential mutation")
    ai.cancelConnection()
    release.signal()
    for _ in 0..<500 where ai.connecting { try await Task.sleep(nanoseconds: 5_000_000) }
    require(!ai.connecting && !ai.connected && ai.credentials?.subject == credentials.subject,
      "Cancellation left memory inconsistent with the completed sign-out write")

    let writeEntered = DispatchSemaphore(value: 0), allowWrite = DispatchSemaphore(value: 0)
    let removeEntered = DispatchSemaphore(value: 0), allowRemove = DispatchSemaphore(value: 0)
    defer { allowWrite.signal(); allowRemove.signal() }
    let key = AIService(transport: AITransport(session: session),
      files: AIConversationFiles(directory: directory.appendingPathComponent("api-key")),
      initialProvider: .apiKey, autoLoadModels: false,
      writeCredential: { name, bytes in
        require(!Thread.isMainThread && name == "api-key" && bytes == Data("isolated-test-key".utf8),
          "API-key save bypassed asynchronous injected storage")
        writeEntered.signal()
        require(allowWrite.wait(timeout: .now() + 5) == .success, "Main actor blocked on API-key save")
      }, removeCredential: { name in
        require(!Thread.isMainThread && name == "api-key", "API-key deletion blocked the main thread")
        removeEntered.signal()
        require(allowRemove.wait(timeout: .now() + 5) == .success, "Main actor blocked on API-key deletion")
      }, readCredential: { _ in nil })
    for _ in 0..<500 where key.loadingCredentials { try await Task.sleep(nanoseconds: 5_000_000) }
    key.saveAPIKey("isolated-test-key")
    try await waitEntered(writeEntered)
    require(key.connecting && !key.hasKey, "API key appeared before persistence succeeded")
    key.cancelConnection()
    allowWrite.signal()
    for _ in 0..<500 where key.connecting { try await Task.sleep(nanoseconds: 5_000_000) }
    require(!key.connecting && key.hasKey, "Completed API-key write was lost after cancellation")
    key.removeAPIKey()
    try await waitEntered(removeEntered)
    require(key.connecting && key.hasKey, "API key disappeared before deletion succeeded")
    allowRemove.signal()
    for _ in 0..<500 where key.connecting { try await Task.sleep(nanoseconds: 5_000_000) }
    require(!key.connecting && !key.hasKey, "Successful Keychain deletion left the API key active")
    let quitEntered = DispatchSemaphore(value: 0), allowQuitWrite = DispatchSemaphore(value: 0)
    let didTerminate = DispatchSemaphore(value: 0)
    defer { allowQuitWrite.signal() }
    let quitting = AIService(transport: AITransport(session: session),
      files: AIConversationFiles(directory: directory.appendingPathComponent("quit")),
      initialProvider: .apiKey, autoLoadModels: false,
      writeCredential: { _, _ in
        require(!Thread.isMainThread, "Quit test writer blocked the main thread")
        quitEntered.signal()
        require(allowQuitWrite.wait(timeout: .now() + 5) == .success, "Quit blocked credential completion")
      }, readCredential: { _ in nil })
    for _ in 0..<500 where quitting.loadingCredentials { try await Task.sleep(nanoseconds: 5_000_000) }
    quitting.saveAPIKey("isolated-test-key")
    try await waitEntered(quitEntered)
    let termination = Task { @MainActor in
      await quitting.prepareToTerminate()
      didTerminate.signal()
    }
    try await Task.sleep(nanoseconds: 20_000_000)
    require(!tryAcquire(didTerminate), "Quit exited before an accepted credential write")
    allowQuitWrite.signal()
    await termination.value
    require(quitting.hasKey && !quitting.connecting, "Quit did not reconcile the completed credential write")
    quitting.saveAPIKey("another-isolated-key")
    require(!quitting.connecting, "AI accepted new credential work after termination preparation")

    let refreshConfig = URLSessionConfiguration.ephemeral
    refreshConfig.protocolClasses = [DelayedRefreshURLProtocol.self]
    let refreshSession = URLSession(configuration: refreshConfig)
    defer { refreshSession.invalidateAndCancel(); DelayedRefreshURLProtocol.release.signal() }
    var expired = credentials
    expired.expires = .distantPast
    let expiredData = try JSONEncoder().encode(expired)
    let rotated = AIService(transport: AITransport(session: refreshSession),
      files: AIConversationFiles(directory: directory.appendingPathComponent("rotation")),
      initialProvider: .chatGPT, autoLoadModels: false,
      writeCredential: { name, bytes in
        require(!Thread.isMainThread && name == "chatgpt", "Rotation bypassed background credential storage")
        let value = try JSONDecoder().decode(ChatGPTCredentials.self, from: bytes)
        require(value.refreshToken == "rotated-refresh", "Quit discarded the server's rotated token")
      }, readCredential: { $0 == "chatgpt" ? expiredData : nil })
    for _ in 0..<500 where rotated.loadingCredentials { try await Task.sleep(nanoseconds: 5_000_000) }
    rotated.loadModels(force: true)
    try await waitEntered(DelayedRefreshURLProtocol.entered)
    let rotationDrained = DispatchSemaphore(value: 0)
    let rotationQuit = Task { @MainActor in
      await rotated.prepareToTerminate()
      rotationDrained.signal()
    }
    try await Task.sleep(nanoseconds: 20_000_000)
    require(!tryAcquire(rotationDrained), "Quit abandoned an in-flight rotation")
    DelayedRefreshURLProtocol.release.signal()
    await rotationQuit.value
    require(rotated.credentials?.refreshToken == "rotated-refresh" && !rotated.connecting,
      "Cancelled caller prevented a valid refresh response from reaching Keychain")
    await ai.prepareToTerminate()
    await key.prepareToTerminate()
  }

  @MainActor private static func aiRecoveryTests(directory: URL) async throws {
    try await credentialWriteTests(directory: directory.appendingPathComponent("credential-writes"))
    mark("AI service recovery")
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [RecoveryURLProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let transport = AITransport(session: session)
    let credentials = ChatGPTCredentials(clientID: "oaiapp_test", subject: "test-subject", email: "test@example.invalid",
      accessToken: "expired-test-token", refreshToken: "test-refresh", idToken: "test-identity", expires: .distantPast,
      scope: "chatgpt.tokens.use.direct")
    let credentialData = try JSONEncoder().encode(credentials)
    let files = AIConversationFiles(directory: directory.appendingPathComponent("AI-recovery"))
    let workspace = AIWorkspace(scope: UUID(), revision: 0)
    let key = AIConversationFiles.key(profile: workspace.scope, provider: "ChatGPT", account: credentials.clientID + "\n" + credentials.subject)
    let original = AIConversation(messages: [AIMessage(role: "assistant", content: "Preserved history")], draft: "Recovered draft")
    files.save(original, key: key)
    await files.flush()
    let originalURL = directory.appendingPathComponent("AI-recovery/" + key + ".json")
    let validBytes = try Data(contentsOf: originalURL)
    let brokenBytes = Data("{broken recoverable document".utf8)
    try brokenBytes.write(to: originalURL)
    let store = Store(startMonitoring: false)
    defer { store.shutdown() }
    let ai = AIService(transport: transport, files: files, initialProvider: .chatGPT, autoLoadModels: false,
      writeCredential: { _, _ in }, readCredential: { $0 == "chatgpt" ? credentialData : nil })
    for _ in 0..<500 where ai.loadingCredentials { try await Task.sleep(nanoseconds: 5_000_000) }
    ai.attach(to: store, workspace: workspace)
    for _ in 0..<500 where ai.loadingConversation { try await Task.sleep(nanoseconds: 5_000_000) }
    require(ai.conversationLoadFailed, "Corrupt conversation was writable")
    ai.draft = "Do not overwrite original"
    await files.flush()
    require(try Data(contentsOf: originalURL) == brokenBytes, "Failed load autosave overwrote original bytes")
    try validBytes.write(to: originalURL)
    ai.attach(to: store, workspace: workspace)
    ai.retryConversation()
    for _ in 0..<500 where ai.loadingConversation { try await Task.sleep(nanoseconds: 5_000_000) }
    require(!ai.conversationLoadFailed && ai.messages.first?.content == "Preserved history", "Retry did not recover original history")
    RecoveryURLProtocol.status = 503
    ai.loadModels(force: true)
    for _ in 0..<500 where ai.connecting { try await Task.sleep(nanoseconds: 5_000_000) }
    require(ai.connected && ai.credentials?.refreshToken == "test-refresh", "Transient failure erased credentials")
    RecoveryURLProtocol.status = 400
    ai.loadModels(force: true)
    for _ in 0..<500 where ai.connecting { try await Task.sleep(nanoseconds: 5_000_000) }
    require(!ai.connected && ai.credentials?.clientID == credentials.clientID && ai.credentials?.subject == credentials.subject,
      "Terminal OAuth failure did not preserve registration and request reconnect")
    require(ai.messages.first?.content == "Preserved history" && FileManager.default.fileExists(atPath: originalURL.path), "Reconnect erased local history")
  }

  @MainActor static func run() async throws {
    mark("delayed Keychain")
    let allowRead = DispatchSemaphore(value: 0)
    let ai = AIService(readCredential: { account in
      precondition(!Thread.isMainThread, "Startup Keychain reads must not block drawing")
      if account == "chatgpt" {
        guard allowRead.wait(timeout: .now() + 5) == .success else { fail("Main thread blocked by Keychain") }
        throw CocoaError(.fileReadNoPermission)
      }
      return Data("test-key".utf8)
    })
    require(ai.loadingCredentials, "AI should wait for the account snapshot")
    allowRead.signal()
    for _ in 0..<250 where ai.loadingCredentials { try await Task.sleep(nanoseconds: 20_000_000) }
    require(!ai.loadingCredentials && ai.hasKey && ai.error != nil, "A failed provider hid the other account")
    mark("start")
    let args = CommandLine.arguments
    let python = URL(fileURLWithPath: args[1])
    let fixture = args[2]
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    mark("confirmed session effects")
    try await checkSessionEffects(in: directory.appendingPathComponent("motion-profile"))
    mark("failures")
    for mode in ["hang", "partial", "oversized", "malformed", "exit", "blocked_write"] {
      let engine = try EngineProcess(
        executableURL: python, arguments: [fixture, mode, "-"], timeout: 0.5, maxResponseBytes: 1024
      )
      let started = ProcessInfo.processInfo.systemUptime
      let result = await request(
        engine,
        [
          "command": "load",
          "text": mode == "blocked_write" ? String(repeating: "x", count: 2_000_000) : "",
        ])
      if case .failure = result {} else { require(false, "Expected bounded failure for \(mode)") }
      require(ProcessInfo.processInfo.systemUptime - started < 8, "Unbounded pipe wait: \(mode)")
      engine.shutdown()
    }
    mark("reload after lost reply")
    let restartLog = directory.appendingPathComponent("restart.jsonl")
    let recovering = Store(engine: try EngineProcess(executableURL: python,
      arguments: [fixture, "exit_after_write", restartLog.path]), startMonitoring: false)
    for _ in 0..<500 where recovering.busy { try await Task.sleep(nanoseconds: 10_000_000) }
    recovering.send("journal", ["text": "Once"])
    for _ in 0..<500 {
      if recovering.error != nil && !recovering.engineUnavailable && !recovering.busy { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    let frames = try String(contentsOf: restartLog, encoding: .utf8).split(separator: "\n").map {
      (try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["command"] as? String
    }
    require(!recovering.engineUnavailable && frames == ["load", "journal", "load"],
            "A lost reply must reload without resubmitting the write")
    recovering.shutdown()
    mark("healthy")
    let healthy = try EngineProcess(executableURL: python, arguments: [fixture, "slow", "-"])
    if case .failure = await request(healthy, ["command": "settings", "value": Double.nan]) {} else {
      require(false, "Non-finite values must fail before writing to the pipe")
    }
    if case .success = await request(healthy, ["command": "load"]) {} else {
      require(false, "Invalid form values must not shut down a healthy engine")
    }
    healthy.shutdown()

    // Cancellation wakes a blocked read, without blocking the main actor or leaking its owner.
    var transport: EngineProcess? = try EngineProcess(
      executableURL: python, arguments: [fixture, "hang", "-"], timeout: 30)
    let releasedTransport = WeakReference(transport)
    let cancellation = Task { @MainActor [engine = transport!] in
      await request(engine, ["command": "load"])
    }
    try await Task.sleep(nanoseconds: 100_000_000)
    transport?.shutdown()
    transport = nil
    if case .failure = await cancellation.value {} else {
      require(false, "Cancellation did not reach pending read")
    }
    try await waitReleased(releasedTransport, "IPC transport retained after cancellation")

    mark("deferred")
    var deferredStore: Store? = Store(startMonitoring: false)
    let releasedDeferredStore = WeakReference(deferredStore)
    deferredStore = nil
    try await waitReleased(releasedDeferredStore, "Deferred startup retained an unused Store")

    mark("shutdown resumes async requests")
    let interrupted = Store(engine: try EngineProcess(executableURL: python,
      arguments: [fixture, "hang_after_load", "-"], timeout: 30), startMonitoring: false)
    for _ in 0..<500 where interrupted.busy { try await Task.sleep(nanoseconds: 10_000_000) }
    require(!interrupted.busy, "Async shutdown fixture did not load")
    let receiptPlan = AIPendingPlan(id: UUID(), workspace: AIWorkspace(scope: UUID(), revision: 0),
      batch: AIQuestBatch(creates: [], updates: [], deletes: []), archives: [], referenceTitles: [:])
    var interruptedResults = 0
    var interruptedFailures = 0
    let requests = (0..<2).map { _ in
      Task { @MainActor in
        do { _ = try await interrupted.aiReceipt(for: receiptPlan) }
        catch { interruptedFailures += 1 }
        interruptedResults += 1
      }
    }
    try await Task.sleep(nanoseconds: 100_000_000)
    interrupted.shutdown()
    for _ in 0..<100 where interruptedResults != 2 { try await Task.sleep(nanoseconds: 10_000_000) }
    require(interruptedResults == 2 && interruptedFailures == 2,
      "Shutdown stranded an in-flight or queued async request")
    for request in requests { await request.value }

    mark("sheet completion scope")
    let sheets = Store(startMonitoring: false)
    sheets.sheet = .skill
    let firstPresentation = sheets.sheetGeneration
    sheets.sheet = nil
    sheets.sheet = .quest
    let currentPresentation = sheets.sheetGeneration
    sheets.dismissSheet(ifGeneration: firstPresentation)
    require(sheets.sheet != nil && sheets.sheetGeneration == currentPresentation,
      "A stale save dismissed the replacement form")
    sheets.dismissSheet(ifGeneration: currentPresentation)
    require(sheets.sheet == nil, "A successful save did not dismiss its own form")
    sheets.shutdown()

    mark("notes")
    let log = directory.appendingPathComponent("commands.jsonl")
    var store: Store? = Store(
      engine: try EngineProcess(executableURL: python, arguments: [fixture, "slow", log.path]),
      startMonitoring: false)
    let releasedStore = WeakReference(store)
    for index in 0..<10_000 { store?.send("notes", ["text": "note \(index)"]) }
    var finalAction = false
    store?.send("backup") { finalAction = true }
    require(store?.busy == true, "Backup did not mark the store busy")
    for _ in 0..<500 {
      if finalAction { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    require(finalAction && store?.busy == false, "Queue did not finish in order")
    let commands = try String(contentsOf: log).split(separator: "\n").map {
      try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
    }
    require(commands.count == 3, "Keystrokes created an unbounded IPC backlog")
    require(commands[1]["text"] as? String == "note 9999", "Latest note was not the one sent")
    require(commands[2]["command"] as? String == "backup", "Backup did not follow the coalesced note")
    for _ in 0..<20 { store?.send("pause") }
    while store?.busy == true { try await Task.sleep(nanoseconds: 20_000_000) }
    let toggleLog = try String(contentsOf: log).split(separator: "\n").filter { $0.contains("pause") }
    require(toggleLog.count == 1, "Rapid clicks enqueued duplicate toggle commands")
    store?.cancelImport()
    var importConfirmed = false
    store?.send("confirm_import") { importConfirmed = true }
    for _ in 0..<500 {
      if importConfirmed { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    require(importConfirmed, "Import confirmation did not reach the engine")
    let importLog = try String(contentsOf: log)
    require(
      !importLog.contains("cancel_import"), "Dismissal cancelled Replace before its action")
    store?.cancelImport()
    var cancelDelivered = false
    for _ in 0..<500 {
      cancelDelivered = try String(contentsOf: log).contains("cancel_import")
      if cancelDelivered { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    require(cancelDelivered, "Explicit cancel did not reach the engine")
    store?.skillSelection = ["one", "two", "three"]
    store?.deleteSelectedSkills()
    for _ in 0..<500 {
      if store?.skillSelection.isEmpty == true { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    require(store?.skillSelection.isEmpty == true, "Skill deletion did not clear the selection")
    store = nil
    try await waitReleased(releasedStore, "Store retained after recursive skill deletion")

    mark("presence")
    let presenceLog = directory.appendingPathComponent("presence.jsonl")
    var presenceStore: Store? = Store(
      engine: try EngineProcess(executableURL: python, arguments: [fixture, "slow", presenceLog.path]),
      startMonitoring: false)
    let releasedPresenceStore = WeakReference(presenceStore)
    for index in 0..<10_000 {
      presenceStore?.send("presence", ["id": "session", "present": index < 9999, "observed_at_ms": index])
    }
    var presenceFinished = false
    presenceStore?.send("backup") { presenceFinished = true }
    for _ in 0..<500 {
      if presenceFinished { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    require(presenceFinished, "Presence queue did not finish")
    let presenceCommands = try String(contentsOf: presenceLog).split(separator: "\n").map {
      try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
    }
    require(presenceCommands.count == 3, "Presence created an unbounded IPC backlog")
    require(presenceCommands[1]["present"] as? Bool == false, "A queued positive replaced the latest absence")
    require(presenceCommands[1]["observed_at_ms"] as? Int == 9999, "Latest presence observation was dropped")
    presenceStore = nil
    try await waitReleased(releasedPresenceStore, "Presence callback retained the Store")

    mark("journal drafts")
    let profile = UUID()
    let file = JournalDraftFile(directory: directory.path, profile: profile, entryID: nil)!
    let editing = JournalDraftFile(directory: directory.path, profile: profile, entryID: UUID().uuidString)!
    let otherProfile = JournalDraftFile(directory: directory.path, profile: UUID(), entryID: nil)!
    try file.save("Личный черновик")
    require(try file.load() == "Личный черновик", "Draft did not survive reopening")
    require(try editing.load() == nil && otherProfile.load() == nil, "Draft leaked across profile/editor scope")
    try file.clear(ifMatching: "old accepted text")
    require(try file.load() != nil, "An older save erased a newer draft")
    try file.clear(ifMatching: "Личный черновик")
    require(try file.load() == nil, "Successful save did not clear its draft")

    mark("accepted writes on exit")
    let drainLog = directory.appendingPathComponent("drain.jsonl")
    let drain = Store(engine: try EngineProcess(executableURL: python,
      arguments: [fixture, "slow", drainLog.path]), startMonitoring: false)
    var callbacks = 0
    drain.send("tick")
    for command in ["journal", "complete", "update_quest", "settings"] {
      drain.send(command, ["text": "accepted input"]) { callbacks += 1 }
    }
    let drained = await withCheckedContinuation { continuation in
      drain.prepareToTerminate { continuation.resume(returning: $0) }
    }
    require(drained && callbacks == 4, "Quit dropped an accepted mutation or callback")
    let drainCommands = try String(contentsOf: drainLog).split(separator: "\n").map {
      try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
    }.compactMap { $0["command"] as? String }
    require(drainCommands == ["load", "tick", "journal", "complete", "update_quest", "settings"], "Quit reordered accepted operations")
    mark("exit timeout cancels quit")
    let delayed = Store(engine: try EngineProcess(executableURL: python,
      arguments: [fixture, "very_slow", "-"], timeout: 10), startMonitoring: false)
    var accepted = false
    delayed.send("journal", ["text": "pending input"]) { accepted = true }
    let allowedQuit = await withCheckedContinuation { continuation in
      delayed.prepareToTerminate { continuation.resume(returning: $0) }
    }
    require(!allowedQuit, "Quit silently discarded pending input on deadline")
    for _ in 0..<500 where !accepted { try await Task.sleep(nanoseconds: 10_000_000) }
    require(accepted, "Cancelled Quit did not retain the accepted operation")
    delayed.shutdown()
    try await aiRecoveryTests(directory: directory)

    mark("exit")
    let exitLog = directory.appendingPathComponent("exit.jsonl")
    var exitStore: Store? = Store(
      engine: try EngineProcess(
        executableURL: python,
        arguments: [fixture, "slow", exitLog.path]), startMonitoring: false)
    let releasedExitStore = WeakReference(exitStore)
    for index in 0..<10_000 { exitStore?.send("notes", ["text": "exit note \(index)"]) }
    await withCheckedContinuation { continuation in
      exitStore?.prepareToTerminate { success in
        require(success, "Termination cancelled unexpectedly")
        continuation.resume()
      }
    }
    let saved = try String(contentsOf: exitLog)
    require(saved.contains("exit note 9999"), "Termination lost the coalesced draft")
    exitStore = nil
    try await waitReleased(releasedExitStore, "Termination retained the Store")

    mark("focus")
    // Browser automation must not strand utility threads or accumulate blocked pipes.
    let browserCases: [(String, FocusSiteObservation)] = [
      ("focus_ok", .observed("example.com")), ("focus_long_url", .observed("example.com")),
      ("focus_blank", .observed(nil)), ("focus_failed", .unavailable),
      ("focus_flood", .unavailable), ("focus_stubborn", .unavailable),
    ]
    for (mode, expected) in browserCases {
      let started = ProcessInfo.processInfo.systemUptime
      let observation = await withCheckedContinuation { continuation in
        FocusBrowser.readOutput(executable: python, arguments: [fixture, mode, "-"], timeout: 0.3) {
          continuation.resume(returning: $0)
        }
      }
      require(observation == expected, "Unexpected browser result for \(mode)")
      require(ProcessInfo.processInfo.systemUptime - started < 8, "Browser query hung: \(mode)")
    }
    var browser = "com.apple.Safari"
    var uptime: TimeInterval = 100
    var browserReply: ((FocusSiteObservation) -> Void)?
    var reportedSite: FocusSiteObservation?
    var reportedFocus: FocusReport?
    var wallTime: UInt64 = 100_000
    let reporter = FocusReporter(currentBundle: { browser }, now: { uptime }, wallTimeMS: { wallTime },
      readHost: { _, reply in browserReply = reply })
    reporter.onReport = { report in reportedSite = report.site; reportedFocus = report }
    reporter.sample(sessionID: "first", readSite: true)
    require(reportedSite == .unavailable, "A pending browser query was reported as observed")
    browserReply?(.observed("example.com"))
    require(reportedSite == .observed("example.com"), "Focus report did not record the site")
    reporter.sample(sessionID: "first", readSite: true)
    browserReply?(.unavailable)
    require(reportedSite == .unavailable, "A failed browser query retained the known site")
    reporter.sample(sessionID: "first", readSite: true)
    browserReply?(.observed(nil))
    require(reportedSite == .observed(nil), "A blank browser tab was reported as unavailable")
    uptime += 2.1
    reporter.sample(sessionID: "first", readSite: true)
    require(reportedSite == .unavailable, "Expired browser observations kept authorizing focus")
    uptime += 2.1
    browserReply?(.observed("example.com"))
    require(reportedSite == .unavailable, "A delayed browser response authorized stale focus")
    reporter.sample(sessionID: "first", readSite: true)
    browser = "com.apple.TextEdit"
    browserReply?(.observed("example.com"))
    require(reportedSite == .unavailable, "A browser response outlived the frontmost application")
    reporter.sample(sessionID: "first", readSite: true)
    require(reportedSite == .observed(nil), "A non-browser app unexpectedly needed a tab check")
    reporter.stop()
    browser = "com.apple.Safari"
    browserReply = nil
    reporter.sample(sessionID: "first", readSite: true, skipSiteFor: [browser])
    require(browserReply == nil && reportedSite == .observed(nil), "A listed browser triggered a tab check")

    reporter.sample(sessionID: "first", readSite: true)
    let previousSessionReply = browserReply
    reporter.sample(sessionID: "second", readSite: true)
    previousSessionReply?(.observed("previous.example"))
    require(reportedFocus?.sessionID == "second" && reportedSite == .unavailable,
      "A browser result authorized another session")
    wallTime += 200
    uptime += 0.2
    browserReply?(.observed("example.com"))
    require(reportedFocus?.observedAtMS == 100_000,
      "Browser latency was added to the focus observation's lifetime")
    wallTime += 300
    uptime += 0.3
    reporter.sample(sessionID: "second", readSite: true)
    require(reportedFocus?.observedAtMS == 100_000 && reportedSite == .observed("example.com"),
      "A cached focus report acquired a fresh timestamp")
    let beforePauseReply = browserReply
    reporter.invalidate()
    reporter.sample(sessionID: "second", readSite: true)
    beforePauseReply?(.observed("before-pause.example"))
    require(reportedSite == .unavailable, "A browser reply survived pause/resume invalidation")
    let queryTime = wallTime
    wallTime += 1_000
    uptime += 1
    reporter.sample(sessionID: "second", readSite: true)
    require(reportedSite == .unavailable && reportedFocus?.observedAtMS == queryTime,
      "A repeated pending sample superseded its own browser query")
    wallTime += 500
    uptime += 0.5
    browserReply?(.observed("example.com"))
    require(reportedSite == .observed("example.com") && reportedFocus?.observedAtMS == queryTime,
      "A browser query slower than one sample interval could never confirm focus")
    reporter.stop()

    mark("scoped")
    let scopedLog = directory.appendingPathComponent("scoped-notes.jsonl")
    let scopedStore = Store(engine: try EngineProcess(executableURL: python, arguments: [fixture, "slow", scopedLog.path]), startMonitoring: false)
    scopedStore.send("notes", ["id": "first", "text": "first draft"])
    scopedStore.send("notes", ["id": "second", "text": "second draft"])
    var scopedFinished = false
    scopedStore.send("backup") { scopedFinished = true }
    for _ in 0..<500 {
      if scopedFinished { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    let scopedCommands = try String(contentsOf: scopedLog)
    require(scopedCommands.contains("first draft") && scopedCommands.contains("second draft"), "Note coalescing crossed session boundaries")
    var importFinished = false
    scopedStore.send("confirm_import") { importFinished = true }
    for _ in 0..<500 {
      if importFinished { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    require(importFinished && scopedStore.profileGeneration == 1, "Import did not invalidate profile drafts")
    scopedStore.shutdown()

    mark("avatar")
    let png = try Data(contentsOf: URL(fileURLWithPath: args[3])).base64EncodedString()
    let cache = AvatarImages()
    guard let image = cache.image(for: png) else {
      fail("Avatar fixture did not decode")
    }
    for _ in 0..<10_000 {
      autoreleasepool { require(cache.image(for: png) === image, "Avatar cache allocated a new image") }
    }
    guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      fail("Avatar bitmap missing")
    }
    require(bitmap.width <= 512 && bitmap.height <= 512, "Avatar was not downscaled")
    require(cache.image(for: "not base64") == nil, "Invalid avatar text decoded")
    require(cache.image(for: String(repeating: "a", count: 1_048_577)) == nil, "Oversized avatar was decoded")
    mark("monitors")
    for _ in 0..<5 {
      var monitored: Store? = Store(
        engine: try EngineProcess(
          executableURL: python,
          arguments: [fixture, "slow", "-"]))
      let weakMonitored = WeakReference(monitored)
      try await Task.sleep(nanoseconds: 100_000_000)
      monitored = nil
      try await waitReleased(weakMonitored, "Timer/event monitor retained the Store")
    }
    mark("appearance")
    for _ in 0..<100 {
      var appearance: SystemAppearance? = SystemAppearance()
      let weakAppearance = WeakReference(appearance)
      appearance = nil
      require(weakAppearance.value == nil, "Appearance observer retained its owner")
    }
    // Let the bounded child watchdogs finish before the test process exits.
    try await Task.sleep(nanoseconds: 2_100_000_000)
    print(
      "Native stability OK: read/write timeouts, EOF, malformed/oversized frames, cancellation, 10k note edits, 10k coalesced presence signals, busy ordering, Store deallocation, bounded avatar reuse, bounded browser queries, fresh focus reports, scoped note edits, import draft invalidation"
    )
  }
}

private final class RecoveryURLProtocol: URLProtocol {
  static var status = 400
  private static let captureLock = NSLock()
  private static var responseBody: Data?
  static func resetCapture() { captureLock.lock(); defer { captureLock.unlock() }; responseBody = nil }
  static func capturedBody() -> Data? { captureLock.lock(); defer { captureLock.unlock() }; return responseBody }
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let isResponse = request.url!.path.hasSuffix("/responses")
    if isResponse {
      var body = request.httpBody
      if body == nil, let input = request.httpBodyStream {
        input.open(); defer { input.close() }
        var data = Data(), bytes = [UInt8](repeating: 0, count: 4096)
        while data.count <= 120_000 {
          let count = input.read(&bytes, maxLength: bytes.count)
          if count <= 0 { break }
          data.append(contentsOf: bytes.prefix(count))
        }
        body = data
      }
      Self.captureLock.lock(); Self.responseBody = body; Self.captureLock.unlock()
    }
    let type = isResponse ? "text/event-stream" : "application/json"
    let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: ["Content-Type":type])!
    let data: Data
    if Self.status == 200 && isResponse {
      let event: [String: Any] = ["type":"response.completed", "response":["id":"test_response", "status":"completed", "output":[
        ["id":"test_message", "type":"message", "role":"assistant", "content":[["type":"output_text", "text":"Dependencies determine the available parallel branches."]]]]]]
      let json = try! JSONSerialization.data(withJSONObject: event)
      data = Data("event: response.completed\ndata: ".utf8) + json + Data("\n\n".utf8)
    } else if Self.status == 200 {
      data = Data(#"{"data":[{"id":"gpt-6-luna"}]}"#.utf8)
    } else { data = Data(#"{"error":"invalid_grant"}"#.utf8) }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

private final class DelayedRefreshURLProtocol: URLProtocol {
  static let entered = DispatchSemaphore(value: 0)
  static let release = DispatchSemaphore(value: 0)
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    guard request.timeoutInterval <= 30 else {
      client?.urlProtocol(self, didFailWithError: AIProblem("OAuth inherited the streaming timeout."))
      return
    }
    let isToken = request.url!.path.hasSuffix("/oauth/token")
    if isToken {
      Self.entered.signal()
      guard Self.release.wait(timeout: .now() + 5) == .success else {
        client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
        return
      }
    }
    let data = isToken
      ? Data(#"{"access_token":"rotated-access","refresh_token":"rotated-refresh","expires_in":3600,"token_type":"Bearer","scope":"chatgpt.tokens.use.direct"}"#.utf8)
      : Data(#"{"models":[{"slug":"gpt-6-luna","visibility":"list"}]}"#.utf8)
    let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
      headerFields: ["Content-Type":"application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
