import CryptoKit
import Foundation

struct AIPendingPlan: Codable, Equatable, Sendable {
  let id: UUID
  let workspace: AIWorkspace
  let batch: AIQuestBatch
  let archives: Set<String>
  let referenceTitles: [String: String]
  var compactOutline: Bool? = nil // optional for saved conversations from older versions

  var bulkDeleteAll: Bool? = nil // local-only, never decoded from a model tool call

  struct BulkDeletion: Encodable {
    let deleted: Int
    let retained: Int
  }

  struct EnginePlan: Encodable {
    let creates: [AIQuestBatchCreate]
    let outline_creates: [AIEngineOutlineCreate]?
    let updates: [AIQuestBatchEdit]
    let deletes: [String]
    let archives: [String]
    var delete_all: BulkDeletion? = nil
  }

  var enginePlan: EnginePlan {
    if bulkDeleteAll == true {
      return EnginePlan(creates: [], outline_creates: nil, updates: [], deletes: [], archives: [],
                        delete_all: BulkDeletion(deleted: batch.deletes.count - archives.count, retained: archives.count))
    }
    let sparse = compactOutline == true && batch.creates.allSatisfy {
      $0.outcome.isEmpty && $0.steps.isEmpty && $0.completed_step_indices == nil && $0.kind != nil
    }
    return EnginePlan(creates: sparse ? [] : batch.creates,
               outline_creates: sparse ? batch.creates.map(AIEngineOutlineCreate.init) : nil,
               updates: batch.updates, deletes: batch.deletes.filter { !archives.contains($0) },
               archives: archives.sorted())
  }
}

struct AIConversation: Codable, Sendable {
  var messages: [AIMessage] = []
  var draft = ""
  var pending: AIPendingPlan?
  var applyAttempted = false
  // Model-generated historical memory is a bounded retrieval aid, never state or authority.
  var dialogueMemory: String? = nil

  // A crash or profile switch can interrupt a request after its user turn was saved.
  mutating func recoverInterruptedRequest() -> Bool {
    guard pending == nil, let last = messages.last, last.role == "user" else { return false }
    if draft.isEmpty { draft = last.content }
    messages = Self.bounded(messages + [AIMessage(role: "assistant", content: L("AI request did not complete."), localOnly: true, requestOutcome: .interrupted)]).messages
    return true
  }

  static func bounded(_ messages: [AIMessage]) -> (messages: [AIMessage], removed: Int) {
    var bytes = 0
    let kept = messages.suffix(1_000).reversed().prefix { message in
      bytes += message.content.utf8.count + (message.questDetails?.utf8.count ?? 0) + (message.questReferences?.reduce(0) { $0 + $1.utf8.count } ?? 0)
      bytes += message.createdSchedules?.reduce(0) { $0 + $1.budgetBytes } ?? 0
      bytes += message.editFocus?.budgetBytes ?? 0
      return bytes <= 1_000_000
    }
    return (Array(kept.reversed()), messages.count - kept.count)
  }
}

final class AIConversationFiles: Sendable {
  private let directory: URL
  private let queue = DispatchQueue(label: "ascend.ai.conversation", qos: .utility)

  init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("ASCEND/AI", isDirectory: true)) {
    self.directory = directory
  }

  static func accountKey(provider: String, account: String) -> String {
    SHA256.hash(data: Data((provider + "\n" + account).utf8))
      .map { String(format: "%02x", $0) }.joined()
  }

  static func key(profile: UUID, provider: String, account: String) -> String {
    accountKey(provider: provider, account: account) + "-" + profile.uuidString.lowercased()
  }

  private func url(_ key: String) -> URL { directory.appendingPathComponent(key).appendingPathExtension("json") }

  func load(_ key: String) async throws -> AIConversation {
    try await withCheckedThrowingContinuation { continuation in
      queue.async {
        continuation.resume(with: Result {
          do {
            let file = self.url(key)
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 4_000_000 else { throw AIProblem("Cannot read AI conversation.") }
            return try JSONDecoder().decode(AIConversation.self, from: Data(contentsOf: file))
          } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return AIConversation()
          }
        })
      }
    }
  }

  // Enqueue snapshots on the main actor in mutation order. The serial writer also orders
  // a subsequent read or clear behind already-enqueued changes.
  @discardableResult
  func save(_ value: AIConversation, key: String, completion: (@Sendable (Bool) -> Void)? = nil) -> DispatchWorkItem {
    let write = DispatchWorkItem {
      do {
        try self.prepareDirectory()
        let encoder = JSONEncoder()
        let data = try encoder.encode(value)
        guard data.count <= 4_000_000 else { throw AIProblem("Cannot save AI conversation.") }
        try data.write(to: self.url(key), options: .atomic)
        completion?(true)
      } catch {
        completion?(false)
      }
    }
    queue.async(execute: write)
    return write
  }

  func remove(_ key: String, completion: @escaping @Sendable (Bool) -> Void) {
    queue.async {
      do {
        try FileManager.default.removeItem(at: self.url(key))
        completion(true)
      } catch let error as CocoaError where error.code == .fileNoSuchFile {
        completion(true)
      } catch {
        completion(false)
      }
    }
  }

  func removeAccount(_ accountKey: String, completion: @escaping @Sendable (Bool) -> Void) {
    queue.async {
      do {
        let files = try FileManager.default.contentsOfDirectory(at: self.directory, includingPropertiesForKeys: nil)
        for file in files where file.lastPathComponent.hasPrefix(accountKey + "-") && file.pathExtension == "json" {
          try FileManager.default.removeItem(at: file)
        }
        completion(true)
      } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
        completion(true)
      } catch {
        completion(false)
      }
    }
  }

  // Legacy entries have no owner. Keep them locally without attaching them to a live account.
  func archiveLegacy(_ values: [String: Data], completion: @escaping @Sendable (Bool) -> Void) {
    queue.async {
      do {
        try self.prepareDirectory()
        let archive = self.url("unassigned-legacy-conversations")
        let existing = FileManager.default.fileExists(atPath: archive.path)
          ? try JSONDecoder().decode([String: Data].self, from: Data(contentsOf: archive)) : [:]
        try JSONEncoder().encode(existing.merging(values) { old, _ in old }).write(to: archive, options: .atomic)
        completion(true)
      } catch {
        completion(false)
      }
    }
  }

  func flush() async {
    await withCheckedContinuation { continuation in
      queue.async { continuation.resume() }
    }
  }

  private func prepareDirectory() throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
  }
}
