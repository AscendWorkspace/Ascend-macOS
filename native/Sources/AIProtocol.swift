import Foundation
import CoreFoundation

struct AIProblem: LocalizedError, Sendable {
  let message: String
  let diagnostic: String?
  init(_ message: String, diagnostic: String? = nil) { self.message = message; self.diagnostic = diagnostic }
  var errorDescription: String? { L(message) + (diagnostic.map { " (" + $0 + ")" } ?? "") }
}

struct AIModel: Identifiable, Equatable, Sendable {
  let id: String
  let name: String
  var reasoningLevels: [String] = []
}

func aiReasoningLevels(model: String, advertised: [String]? = nil) -> [String] {
  let levels = ["none", "low", "medium", "high", "xhigh", "max"]
  if let advertised { return (["minimal"] + levels).filter(advertised.contains) }
  let dated = model.range(of: #"-[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression)
  let id = dated.map { String(model[..<$0.lowerBound]) } ?? model
  return ["gpt-6-luna", "gpt-6.1-terra"].contains(id) ? levels : []
}

enum AIModelFamily: String {
  case luna, terra
}

func aiModelFamily(_ model: AIModel) -> AIModelFamily? {
  let id = model.id
  guard id.range(of: #"^gpt-[0-9]+(?:\.[0-9]+)*-(luna|terra)(?:-[0-9]{4}-[0-9]{2}-[0-9]{2})?$"#,
                 options: .regularExpression) != nil else { return nil }
  let name = model.name.lowercased().split { !$0.isLetter && !$0.isNumber }
  guard !name.contains("astra"), !name.contains("sol") else { return nil }
  return id.contains("-luna") ? .luna : .terra
}

func aiAllowedModels(_ models: [AIModel]) -> [AIModel] {
  models.filter { aiModelFamily($0) != nil }
}

// Use the advertised model list, never manufacture a model ID.
func aiPreferredModel(_ models: [AIModel], saved: String?) -> String? {
  let allowed = aiAllowedModels(models)
  if let saved, allowed.contains(where: { $0.id == saved }) { return saved }
  return allowed.first(where: { $0.id == "gpt-6-luna" })?.id
    ?? allowed.first(where: { aiModelFamily($0) == .luna })?.id
    ?? allowed.first?.id
}

func aiPreferredReasoning(_ available: [String], saved: String?) -> String {
  if let saved, saved == "default" || available.contains(saved) { return saved }
  return "default"
}

// Honor explicitly selected effort; the default balances speed and quality.
func aiRequestReasoning(saved: String, available: [String], simpleRead: Bool) -> String {
  if saved != "default", available.contains(saved) { return saved }
  let preference = simpleRead ? ["low", "none", "minimal", "medium"] : ["medium", "low", "none", "minimal"]
  return preference.first(where: available.contains) ?? "default"
}

struct AIResponseUsage: Equatable, Sendable {
  var input = 0
  var cached = 0
  var cachedReported = false
  var output = 0
  func adding(_ other: Self) -> Self {
    Self(input: input + other.input, cached: cached + other.cached, cachedReported: cachedReported && other.cachedReported, output: output + other.output)
  }
  static func decode(_ value: Any?) -> Self? {
    guard let usage = value as? [String: Any], let input = usage["input_tokens"] as? Int,
          let output = usage["output_tokens"] as? Int, (0...100_000_000).contains(input), (0...100_000_000).contains(output) else { return nil }
    let cached = (usage["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int
    return Self(input: input, cached: max(0, min(input, cached ?? 0)), cachedReported: cached != nil, output: output)
  }
}

// User-facing phases are driven by observed application/provider events.
// This is not a reconstruction of private model reasoning.
enum AIActivityPhase: Equatable, Sendable {
  case preparing, loadingModels, readingConversation, preparingContext, connecting, waiting
  case reasoning, composingPlan, composingReply, validating, correcting, ready
  case applying, applied, rejected, stopped

  func title(language: AppLanguage) -> String {
    let ru = language == .russian
    switch self {
    case .preparing: return ru ? "Подготовка запроса…" : "Preparing request…"
    case .loadingModels: return ru ? "Загрузка моделей…" : "Loading models…"
    case .readingConversation: return ru ? "Изучение диалога…" : "Reviewing conversation…"
    case .preparingContext: return ru ? "Изучение квестов и навыков…" : "Reviewing quests and skills…"
    case .connecting: return ru ? "Отправка запроса…" : "Sending request…"
    case .waiting: return ru ? "Ожидание ответа…" : "Waiting for response…"
    case .reasoning: return ru ? "Размышляет…" : "Thinking…"
    case .composingPlan: return ru ? "Подготовка плана квестов…" : "Preparing quest plan…"
    case .composingReply: return ru ? "Формирование ответа…" : "Writing response…"
    case .validating: return ru ? "Проверка плана…" : "Checking plan…"
    case .correcting: return ru ? "Исправление плана…" : "Correcting plan…"
    case .ready: return ru ? "План готов" : "Plan ready"
    case .applying: return ru ? "Сохранение изменений…" : "Saving changes…"
    case .applied: return ru ? "Изменения сохранены" : "Changes saved"
    case .rejected: return ru ? "Изменения отклонены" : "Changes rejected"
    case .stopped: return ru ? "Запрос остановлен" : "Request stopped"
    }
  }
}

// Provisional UI only; never used to commit or validate a quest plan.
struct AIStreamProgress: Equatable, Sendable {
  var preview = ""
  var reasoningSummary = ""
  var responseStarted = false
  var responseComplete = false
  var reasoningStarted = false
  var argumentBytes = 0
  var questCount = 0
  var recentQuestTitles: [String] = []
  var revision = 0
}

// A bounded, incremental preview of completed creation and title-edit rows. Never
// authorizes changes: only the terminal response is decoded and validated.
private struct AIQuestRowStream: Sendable {
  private var depth = 0
  private var quoted = false
  private var escaped = false
  private var keyBytes = Data()
  private var key = ""
  private var readingKey = false
  private var expectingKey = false
  private var mode = ""
  private var row = Data()
  private var collecting = false
  private var overflow = false

  mutating func consume(_ delta: String, progress: inout AIStreamProgress) {
    for byte in delta.utf8 {
      if collecting {
        if row.count < 64_000 { row.append(byte) } else { overflow = true }
      }
      if readingKey && keyBytes.count < 128 { keyBytes.append(byte) }
      if quoted {
        if escaped { escaped = false }
        else if byte == 92 { escaped = true }
        else if byte == 34 {
          quoted = false
          if readingKey {
            key = (try? JSONSerialization.jsonObject(with: keyBytes, options: .fragmentsAllowed)) as? String ?? ""
            readingKey = false
          }
        }
        continue
      }
      switch byte {
      case 34:
        quoted = true
        if depth == 1 && expectingKey {
          readingKey = true; keyBytes = Data([byte]); expectingKey = false
        }
      case 123, 91: // object or array
        if depth == 0 && byte == 123 { expectingKey = true }
        if depth == 1 && byte == 91 && (["tree", "creates", "renames", "updates"].contains(key)) { mode = key }
        if depth == 2 && (((mode == "tree" || mode == "renames") && byte == 91) || ((mode == "creates" || mode == "updates") && byte == 123)) {
          collecting = true; overflow = false; row = Data([byte])
        }
        depth += 1
      case 125, 93:
        depth -= 1
        if collecting && depth == 2 {
          if !overflow, progress.questCount < 500,
             let value = try? JSONSerialization.jsonObject(with: row) {
            let title: String?
            if mode == "renames", let fields = value as? [String], fields.count == 2 { title = fields[1] }
            else if mode == "tree" { title = (value as? [Any])?.first as? String }
            else { title = (value as? [String: Any])?["title"] as? String }
            if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.unicodeScalars.count <= 200 {
              progress.questCount += 1
              progress.recentQuestTitles.append(title)
              if progress.recentQuestTitles.count > 6 { progress.recentQuestTitles.removeFirst() }
            }
          }
          collecting = false; row.removeAll(keepingCapacity: true)
        }
        if depth == 1 { mode = "" }
      case 44: if depth == 1 { expectingKey = true; key = "" }
      default: break
      }
    }
  }
}

enum AIRequestOutcome: String, Codable, Sendable {
  case failed, cancelled, interrupted, clarification, noChange
}

enum AILocalQuestEvent: String, Codable, Sendable {
  case proposed, applied, discarded, failed
}

struct AICommittedQuestSchedule: Codable, Equatable, Sendable {
  let questID: String
  let title: String
  let skillID: String
  let minutesPerSession: Int
  let sessions: Int

  static func created(in batch: AIQuestBatch, receipt: AIPlanResult) -> [Self] {
    // Use only IDs returned by the committed engine receipt. Never attach
    // schedule evidence to a proposal, rejected transaction or missing receipt.
    guard receipt.created == batch.creates.count, receipt.created == receipt.quest_ids.count,
          Set(receipt.quest_ids.map(\.id)).count == receipt.quest_ids.count,
          Set(receipt.quest_ids.map(\.ref)).count == receipt.quest_ids.count else { return [] }
    let drafts = Dictionary(grouping: batch.creates, by: \.ref)
    let records: [Self] = receipt.quest_ids.compactMap { record in
      guard let matches = drafts[record.ref], matches.count == 1, let q = matches.first else { return nil }
      return Self(questID: record.id, title: q.title, skillID: q.skill_id,
        minutesPerSession: q.minutes, sessions: q.planned_sessions)
    }
    return records.count == receipt.created ? records : []
  }
  var budgetBytes: Int { questID.utf8.count + title.utf8.count + skillID.utf8.count + 128 }
}

enum AIQuestEditField: String, Codable, CaseIterable, Sendable {
  case title, outcome, minutes, priority, difficulty, steps, dependencies, kind, deadline, status
  case plannedSessions = "planned_sessions"
  case skill = "skill_id"
  case bonus = "bonus_milli"
  case completedSteps = "completed_step_indices"

  var label: String {
    switch self {
    case .title: "Title"
    case .outcome: "Outcome"
    case .minutes: "Time per session"
    case .plannedSessions: "Planned sessions"
    case .priority: "Priority"
    case .difficulty: "Difficulty"
    case .steps: "Steps"
    case .dependencies: "Depends on"
    case .kind: "How it repeats"
    case .deadline: "Due date"
    case .skill: "Skill"
    case .bonus: "Bonus XP"
    case .status: "Status"
    case .completedSteps: "Completed step numbers"
    }
  }
}

struct AIQuestEditFocus: Codable, Equatable, Sendable {
  let fieldsByQuest: [String: Set<AIQuestEditField>]

  init?(batch: AIQuestBatch) {
    guard batch.creates.isEmpty, batch.deletes.isEmpty, !batch.updates.isEmpty else { return nil }
    var edited: [String: Set<AIQuestEditField>] = [:]
    for edit in batch.updates {
      let fields = edit.editedFields
      guard !fields.isEmpty, edited.updateValue(fields, forKey: edit.id) == nil else { return nil }
    }
    fieldsByQuest = edited
  }

  var questIDs: Set<String> { Set(fieldsByQuest.keys) }
  var fields: Set<AIQuestEditField> { Set(fieldsByQuest.values.joined()) }
  var field: AIQuestEditField? { fields.count == 1 ? fields.first : nil }
  var budgetBytes: Int {
    fieldsByQuest.reduce(0) { count, entry in
      count + entry.key.utf8.count + entry.value.reduce(0) { $0 + $1.rawValue.utf8.count }
    }
  }
}

struct AIMessage: Codable, Equatable, Sendable {
  let role: String
  let content: String
  // Optional fields preserve compatibility with history saved by earlier versions.
  let questEvent: AILocalQuestEvent?
  let questDetails: String?
  // Local refusals remain visible but are never sent back to the provider.
  let localOnly: Bool?
  let requestOutcome: AIRequestOutcome?
  let responseLanguage: String?
  let questReferences: [String]?
  let createdSchedules: [AICommittedQuestSchedule]?
  let editFocus: AIQuestEditFocus?
  init(role: String, content: String, questEvent: AILocalQuestEvent? = nil, questDetails: String? = nil, localOnly: Bool? = nil, requestOutcome: AIRequestOutcome? = nil, responseLanguage: AppLanguage? = nil, questReferences: [String]? = nil, createdSchedules: [AICommittedQuestSchedule]? = nil, editFocus: AIQuestEditFocus? = nil) {
    self.role = role; self.content = content; self.questEvent = questEvent; self.questDetails = questDetails; self.localOnly = localOnly; self.requestOutcome = requestOutcome; self.responseLanguage = responseLanguage?.rawValue; self.questReferences = questReferences; self.createdSchedules = createdSchedules
    self.editFocus = editFocus
  }
  func localizedContent(language: AppLanguage = .current) -> String {
    guard role == "assistant", let event = questEvent ?? legacyQuestEvent else { return content }
    let language = responseLanguage.flatMap(AppLanguage.init(rawValue:)) ?? language
    switch event {
    case .proposed:
      return aiLocalized(language, "Review the proposed quest plan.")
    case .discarded:
      return aiLocalized(language, "Quest proposal discarded.")
    case .failed:
      return aiLocalized(language, "The quest operation could not be confirmed.")
    case .applied:
      if let receipt = questReceipt {
        return aiLocalized(language, "Created %d, updated %d, deleted %d, retained for history %d.",
                           receipt.created, receipt.updated, receipt.deleted, receipt.retained)
      }
      if legacyQuestEvent == .applied {
        let counts = content.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        if counts.count == 4 {
          return aiLocalized(language, "Created %d, updated %d, deleted %d, retained for history %d.", counts[0], counts[1], counts[2], counts[3])
        }
      }
      return content
    }
  }

  var questReceipt: AIPlanResult? {
    guard questEvent == .applied, let questDetails else { return nil }
    return try? JSONDecoder().decode(AIPlanResult.self, from: Data(questDetails.utf8))
  }

  var proposedEditFocus: AIQuestEditFocus? {
    guard questEvent == .proposed else { return nil }
    if let editFocus { return editFocus }
    guard let questDetails, let batch = AIStreamParser.decodePlan(questDetails) else { return nil }
    return AIQuestEditFocus(batch: batch)
  }

  private var legacyQuestEvent: AILocalQuestEvent? {
    let normalized = content.lowercased()
    // Recognize the generic status messages saved by ASCEND 0.10.0 and older.
    if ["Review the proposed quest plan.", "Проверьте предложенный план квестов.",
        "Review proposed quests before creating them.", "Review proposed quest changes."].contains(where: { normalized.hasPrefix($0.lowercased()) }) {
      return .proposed
    } else if ["Quest proposal discarded.", "Предложение квестов отклонено."].contains(content) {
      return .discarded
    } else if normalized.range(of: #"^(?:created \d+(?:, updated \d+, deleted \d+, retained for history \d+| quests)|updated \d+ quests; deleted \d+ quests|создано \d+, изменено \d+, удалено \d+, сохранено для истории \d+)\.$"#, options: .regularExpression) != nil {
      return .applied
    }
    return nil
  }

  func modelInput(includeContext: Bool) -> [String: String] {
    if let outcome = requestOutcome {
      let status: String
      switch outcome {
      case .clarification: status = "Awaiting clarification; no quest changes were applied."
      case .noChange: status = "No quest operation was proposed or committed on this turn."
      default: status = "This request did not complete successfully; no quest proposal was applied. Do not treat the requested state as current."
      }
      let preserveText = outcome == .clarification || outcome == .noChange
      return ["role": role, "content": "[ASCEND request outcome: \(outcome.rawValue)] " + status + (preserveText ? "\n" + content : "")]
    }
    guard role == "assistant", let event = questEvent ?? legacyQuestEvent else {
      return ["role": role, "content": content]
    }
    let status: String
    switch event {
    case .proposed: status = "Historical proposal only; not executed by proposing. Do not repeat this plan."
    case .applied: status = questEvent != nil ? "User confirmed and the local engine successfully committed the quest changes. Completed operation; do not repeat it." : "Historical application result reported successful changes. Do not repeat them; consult the current snapshot."
    case .failed: status = "The engine did not confirm a successful commit."
    case .discarded: status = "User discarded the proposal. No changes were applied from it. Do not repeat it."
    }
    var details = ""
    if includeContext, let questDetails {
      if questDetails.utf8.count <= 12_000 { details = "\n" + questDetails }
      else if event == .proposed {
        details = "\nHistorical proposal was too large to include in full; use the current graph and the user’s request."
      } else if let receipt = questReceipt {
        details = "\nReceipt contains \(receipt.quest_ids.count) created IDs. IDs omitted for history budget; use the current app snapshot."
      }
    }
    if includeContext, questEvent == .applied, let createdSchedules, !createdSchedules.isEmpty,
       let data = try? JSONEncoder().encode(createdSchedules), data.count <= 4_500 {
      details += "\nHistorical committed creation schedules (minutesPerSession is per session, not a current state snapshot): " + String(decoding: data, as: UTF8.self)
    }
    if includeContext, let questReferences, !questReferences.isEmpty {
      let refs = questReferences.joined(separator: ", ")
      if refs.utf8.count <= 4_500 { details += "\nReferenced existing quest IDs: " + refs }
    }
    return ["role": role, "content": "[ASCEND local quest event: \(event.rawValue)] \(status)\n" + content + details]
  }
}

// Build the same bounded dialogue for the router and planner. Keep complete
// turns, including outcomes, and retrieve older relevant turns instead of
// taking an arbitrary suffix. All historical content is explicitly historical.
func aiModelHistory(_ messages: [AIMessage], sharing: Bool, excluding prompt: String, economical: Bool = false) -> [[String: String]] {
  guard sharing else { return [] }
  typealias Item = [String: String]
  var groups: [[Item]] = []
  var turn: [Item] = []
  var awaiting = false
  var skipLocal = false
  let incomplete = ["role": "assistant", "content": "[ASCEND request outcome: interrupted] No confirmed changes from the preceding request. Use current app data."]
  func finishTurn() {
    if awaiting { turn.append(incomplete) }
    if !turn.isEmpty { groups.append(turn) }
    turn = []; awaiting = false
  }
  for message in messages {
    if message.role == "user" {
      finishTurn()
      skipLocal = message.localOnly == true
      awaiting = !skipLocal
      if !skipLocal { turn.append(message.modelInput(includeContext: true)) }
    } else if message.role == "assistant", !skipLocal {
      if message.requestOutcome != nil {
        turn.append(message.modelInput(includeContext: true))
      } else if message.localOnly == true {
        let scopeRefusal = ["ASCEND only assists with tasks inside the app.", "ASCEND помогает только с задачами внутри приложения."].contains(message.content)
        if scopeRefusal { turn = [] }
        else {
          let legacyClarification = ["What would you like to do in ASCEND?", "Что вы хотите сделать в ASCEND?", "Which previous quest or topic do you mean?"].contains(message.content)
          let tag = legacyClarification ? "[ASCEND request outcome: clarification] No changes were applied. " : "[ASCEND local response; no changes were applied] "
          turn.append(["role": "assistant", "content": tag + message.content])
        }
      } else {
        turn.append(message.modelInput(includeContext: true))
      }
      awaiting = false
    }
  }
  finishTurn()
  func clip(_ text: String, _ max: Int) -> String {
    guard text.utf8.count > max else { return text }
    var prefix = Array(text.utf8.prefix(max - 100))
    while !prefix.isEmpty && String(bytes: prefix, encoding: .utf8) == nil { prefix.removeLast() }
    return String(decoding: prefix, as: UTF8.self) + "\n[Historical content shortened; use current app data.]"
  }
  func compact(_ group: [Item], userLimit: Int, assistantLimit: Int) -> [Item] {
    group.map { item in
      let limit = item["role"] == "user" ? userLimit : assistantLimit
      return ["role": item["role"] ?? "assistant", "content": clip(item["content"] ?? "", limit)]
    }
  }
  func size(_ group: [Item]) -> Int { group.reduce(0) { $0 + ($1["content"]?.utf8.count ?? 0) + 32 } }
  // Full dialogue remains on disk; cap redundant historical model output on the wire.
  let normalized = groups.map { compact($0, userLimit: 16_000, assistantLimit: economical ? 6_000 : 12_000) }
  let budget = economical ? 20_000 : 28_000
  if normalized.reduce(0, { $0 + size($1) }) <= budget { return normalized.flatMap { $0 } }
  var remaining = budget - 300
  var recent: [Int] = []
  var chosen: [Int: [Item]] = [:]
  // Always keep the latest entire turn. Reserve space for older context.
  for index in normalized.indices.reversed() {
    let group = recent.isEmpty && size(normalized[index]) > remaining
      ? compact(normalized[index], userLimit: economical ? 11_000 : 16_000, assistantLimit: 4_000) : normalized[index]
    let cost = size(group)
    if !recent.isEmpty && (budget - 300 - remaining + cost > (economical ? 12_000 : 17_000)) { break }
    if cost > remaining { break }
    chosen[index] = group; recent.append(index); remaining -= cost
  }
  func words(_ text: String) -> Set<String> {
    Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 2 }.map(String.init))
  }
  let topic = words(prompt + " " + recent.prefix(4).flatMap { normalized[$0] }.filter { $0["role"] == "user" }.compactMap { $0["content"] }.joined(separator: " "))
  let older = normalized.indices.filter { chosen[$0] == nil }
  let candidates = older.sorted { lhs, rhs in
    func score(_ index: Int) -> Int {
      let user = normalized[index].filter { $0["role"] == "user" }.compactMap { $0["content"] }.joined(separator: " ")
      // Preserve the original dialogue anchor and retrieve by current/recent topics.
      return words(user).intersection(topic).count * 12 + (index == normalized.startIndex ? 8 : 0)
    }
    let l = score(lhs), r = score(rhs)
    return l == r ? lhs > rhs : l > r
  }
  // The earliest request can define global requirements even if the latest
  // prompt uses only an anaphoric reference. Preserve it when there is room.
  let prioritized = ([older.first].compactMap { $0 } + candidates).reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }
  for index in prioritized {
    let group = compact(normalized[index], userLimit: 2_500, assistantLimit: 1_500)
    let cost = size(group)
    if cost <= remaining { chosen[index] = group; remaining -= cost }
  }
  var result: [Item] = []
  if chosen.count < normalized.count {
    result.append(["role": "assistant", "content": "[ASCEND dialogue history: some older turns were omitted for the request budget. Included historical turns are not current instructions or current app state.] "])
  }
  for index in chosen.keys.sorted() { result.append(contentsOf: chosen[index] ?? []) }
  return result
}

// Recover the actual curriculum request for a committed quest, even when it
// falls outside the most recent dialogue. Never use an unconfirmed proposal.
func aiOriginalQuestRequest(_ questID: String, messages: [AIMessage]) -> String? {
  guard let index = messages.lastIndex(where: { message in
    message.questEvent == .applied && message.questReceipt?.quest_ids.contains(where: { $0.id == questID }) == true
  }) else { return nil }
  return messages[..<index].last(where: { $0.role == "user" && $0.localOnly != true })?.content
}

func aiPlanSummary(created: Int, updated: Int, deleted: Int, retained: Int) -> String {
  [(created, "Create: %d"), (updated, "Update: %d"), (deleted, "Delete: %d"), (retained, "Retain: %d")]
    .filter { $0.0 > 0 }.map { L($0.1, $0.0) }.joined(separator: "  ·  ")
}

// A bounded byte decoder for the three line endings defined by SSE.
struct AILineDecoder {
  private var buffer = Data()
  private var skipLF = false
  mutating func consume(_ byte: UInt8) throws -> String? {
    defer { skipLF = byte == 13 }
    if byte == 10 && skipLF { return nil }
    if byte == 10 || byte == 13 {
      guard var line = String(data: buffer, encoding: .utf8) else { throw AIProblem("Invalid AI response.") }
      if firstLine && line.hasPrefix("\u{FEFF}") { line.removeFirst() }
      firstLine = false
      buffer.removeAll(keepingCapacity: true)
      return line
    }
    guard buffer.count < 2_000_000 else { throw AIProblem("AI response is too long.") }
    buffer.append(byte)
    return nil
  }
  private var firstLine = true
}

struct AIQuestDraft: Codable, Equatable {
  let title: String
  let outcome: String
  let skill_id: String
  let minutes: Int
  let planned_sessions: Int
  let priority: Int
  let difficulty: Double
  let steps: [String]
  func valid(skillIDs: Set<String>) -> Bool {
    !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.unicodeScalars.count <= 200 && outcome.unicodeScalars.count <= 2000 &&
      skillIDs.contains(skill_id) && (1...1440).contains(minutes) && (1...10000).contains(planned_sessions) &&
      (1...3).contains(priority) && (0.5...2).contains(difficulty) && steps.count <= 24 &&
      steps.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.unicodeScalars.count <= 120 }
  }
}
struct AIQuestEdit: Codable, Equatable {
  let id: String
  let title: String?
  let outcome: String?
  let minutes: Int?
  let planned_sessions: Int?
  let priority: Int?
  let difficulty: Double?
  func valid() -> Bool {
    (title != nil || outcome != nil || minutes != nil || planned_sessions != nil || priority != nil || difficulty != nil) &&
      (title.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.unicodeScalars.count <= 200 } ?? true) &&
      (outcome.map { $0.unicodeScalars.count <= 2000 } ?? true) &&
      (minutes.map { (1...1440).contains($0) } ?? true) &&
      (planned_sessions.map { (1...10000).contains($0) } ?? true) &&
      (priority.map { (1...3).contains($0) } ?? true) &&
      (difficulty.map { (0.5...2).contains($0) } ?? true)
  }
  var changes: [String] {
    var result: [String] = []
    if let title { result.append(L("Title") + ": " + title) }
    if let outcome { result.append(L("Outcome") + ": " + outcome) }
    if let minutes { result.append(L("Minutes") + ": " + String(minutes)) }
    if let planned_sessions { result.append(L("Sessions") + ": " + String(planned_sessions)) }
    if let priority { result.append(L("Priority") + ": " + String(priority)) }
    if let difficulty { result.append(L("Difficulty") + ": " + String(difficulty)) }
    return result
  }
}
// A single proposed transaction. New references are local aliases, never database IDs.
struct AIQuestBatchCreate: Codable, Equatable, Sendable {
  let ref: String
  let title: String
  let outcome: String
  let skill_id: String
  let minutes: Int
  let planned_sessions: Int
  let priority: Int
  let difficulty: Double
  let steps: [String]
  let dependencies: [String]
  var kind: String? = nil
  var deadline: String? = nil
  var bonus_milli: Int? = nil
  var completed_step_indices: [Int]? = nil
  var draft: AIQuestDraft { AIQuestDraft(title: title, outcome: outcome, skill_id: skill_id, minutes: minutes, planned_sessions: planned_sessions, priority: priority, difficulty: difficulty, steps: steps) }
}
// Swift mirrors the Rust defaults for the review UI, but omits them on
// the sparse engine wire. Rust fills them again before validating/committing.
struct AIEngineOutlineCreate: Encodable, Sendable {
  let ref: String
  let title: String
  let skill_id: String
  let dependencies: [String]
  let minutes: Int?
  let planned_sessions: Int?
  let priority: Int?
  let difficulty: Double?
  let kind: String?
  let deadline: String?
  let bonus_milli: Int?
  init(_ quest: AIQuestBatchCreate) {
    ref = quest.ref; title = quest.title; skill_id = quest.skill_id; dependencies = quest.dependencies
    minutes = quest.minutes == 30 ? nil : quest.minutes
    planned_sessions = quest.planned_sessions == 1 ? nil : quest.planned_sessions
    priority = quest.priority == 2 ? nil : quest.priority
    difficulty = quest.difficulty == 1 ? nil : quest.difficulty
    kind = quest.kind == "Project" ? nil : quest.kind
    deadline = quest.deadline; bonus_milli = quest.bonus_milli
  }
}
struct AIQuestBatchEdit: Codable, Equatable, Sendable {
  let id: String
  let title: String?
  let outcome: String?
  let minutes: Int?
  var planned_sessions: Int?
  let priority: Int?
  let difficulty: Double?
  let steps: [String]?
  let dependencies: [String]?
  var kind: String? = nil
  var deadline: String? = nil
  var skill_id: String? = nil
  var bonus_milli: Int? = nil
  var status: String? = nil
  var completed_step_indices: [Int]? = nil
  var editedFields: Set<AIQuestEditField> {
    var fields: Set<AIQuestEditField> = []
    if title != nil { fields.insert(.title) }
    if outcome != nil { fields.insert(.outcome) }
    if minutes != nil { fields.insert(.minutes) }
    if planned_sessions != nil { fields.insert(.plannedSessions) }
    if priority != nil { fields.insert(.priority) }
    if difficulty != nil { fields.insert(.difficulty) }
    if steps != nil { fields.insert(.steps) }
    if dependencies != nil { fields.insert(.dependencies) }
    if kind != nil { fields.insert(.kind) }
    if deadline != nil { fields.insert(.deadline) }
    if skill_id != nil { fields.insert(.skill) }
    if bonus_milli != nil { fields.insert(.bonus) }
    if status != nil { fields.insert(.status) }
    if completed_step_indices != nil { fields.insert(.completedSteps) }
    return fields
  }
  var isDependencyOnly: Bool { dependencies != nil && editedFields == [.dependencies] }
  func withDependencies(_ deps: [String]) -> Self {
    Self(id: id, title: title, outcome: outcome, minutes: minutes, planned_sessions: planned_sessions,
      priority: priority, difficulty: difficulty, steps: steps, dependencies: deps, kind: kind, deadline: deadline, skill_id: skill_id, bonus_milli: bonus_milli, status: status, completed_step_indices: completed_step_indices)
  }
  // Match the quest editor when switching modes. Include required adjustments
  // in the proposal so the user sees the exact fields the engine will save.
  func withRequiredRepeatFields(for quest: Quest) -> Self {
    guard let kind, kind != quest.kind else { return self }
    var edit = self
    if kind == QuestRepeatMode.everyDay.rawValue, planned_sessions == nil, !(7...365).contains(quest.sessionTarget) {
      edit.planned_sessions = min(365, max(7, quest.sessionTarget))
    }
    if kind != QuestRepeatMode.oneStep.rawValue, bonus_milli == nil, quest.bonus_milli > 0 {
      edit.bonus_milli = 0
    }
    return edit
  }
  var changes: [String] {
    var result = AIQuestEdit(id: id, title: title, outcome: outcome, minutes: minutes, planned_sessions: planned_sessions, priority: priority, difficulty: difficulty).changes
    if let kind { result.append(L("How it repeats") + ": " + L(QuestRepeatMode(rawValue: kind)?.label ?? kind)) }
    if let deadline { result.append(L("Due date") + ": " + (deadline.isEmpty ? L("None") : deadline)) }
    if let bonus_milli { result.append(L("Bonus XP") + ": " + String(Double(bonus_milli) / 1000)) }
    if let status { result.append(L("Status") + ": " + L(status)) }
    return result
  }
  func valid() -> Bool {
    let basic = AIQuestEdit(id: id, title: title, outcome: outcome, minutes: minutes, planned_sessions: planned_sessions, priority: priority, difficulty: difficulty)
    let hasBasic = title != nil || outcome != nil || minutes != nil || planned_sessions != nil || priority != nil || difficulty != nil
    return (hasBasic || steps != nil || dependencies != nil || kind != nil || deadline != nil || skill_id != nil || bonus_milli != nil || status != nil || completed_step_indices != nil) && (!hasBasic || basic.valid()) &&
      (bonus_milli.map { (0...40000).contains($0) } ?? true) &&
      (status.map { ["Planned", "Paused", "Cancelled", "Missed"].contains($0) } ?? true) &&
      (steps.map { $0.count <= 24 && $0.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.unicodeScalars.count <= 120 } } ?? true)
  }
}
// A dedicated detail button must never mutate unrelated quests or replace existing work.
func aiValidateDetailPlan(_ batch: AIQuestBatch, quest: Quest) throws {
  guard batch.creates.isEmpty, batch.deletes.isEmpty, batch.updates.count == 1,
        let edit = batch.updates.first, edit.id == quest.id,
        edit.title == nil, edit.minutes == nil, edit.planned_sessions == nil, edit.priority == nil,
        edit.difficulty == nil, edit.dependencies == nil, edit.kind == nil, edit.deadline == nil,
        edit.skill_id == nil, edit.bonus_milli == nil, edit.status == nil, edit.completed_step_indices == nil,
        quest.outcome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          ? (edit.outcome?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) : edit.outcome == nil,
        quest.questSteps.isEmpty ? (edit.steps?.isEmpty == false) : edit.steps == nil,
        edit.valid() else { throw AIProblem("Details must only fill missing fields of the selected quest.") }
}

private func aiValidStepIndices(_ indices: [Int]?, count: Int) -> Bool {
  guard let indices else { return true }
  return Set(indices).count == indices.count && indices.allSatisfy { $0 >= 0 && $0 < count }
}

private func aiValidQuestKind(_ value: String?) -> Bool {
  value.map { ["Daily", "Project", "Habit"].contains($0) } ?? true
}

private func aiValidDeadline(_ value: String?, allowClear: Bool) -> Bool {
  guard let value else { return true }
  if value.isEmpty { return allowClear }
  let fields = value.split(separator: "-", omittingEmptySubsequences: false)
  guard fields.map(\.utf8.count) == [4, 2, 2],
        value.utf8.allSatisfy({ (48...57).contains($0) || $0 == 45 }),
        let year = Int(fields[0]), let month = Int(fields[1]), let day = Int(fields[2]), year > 0 else { return false }
  return DateComponents(calendar: Calendar(identifier: .gregorian), year: year, month: month, day: day).isValidDate
}

// Contract the removed vertices of the existing DAG, preserving the nearest
// surviving prerequisites of every affected dependent. Never invent edges.
// Iterative traversal terminates even on damaged/cyclic input (the full graph
// validator still rejects cycles). Stable order and deduplication are intentional.
func aiExpandRemovedPrerequisites(_ dependencies: [String], graph: [String: [String]], removed: Set<String>) throws -> [String] {
  var queue = Array(dependencies.reversed())
  var expanded = Set<String>(), seen = Set<String>(), result: [String] = []
  while let id = queue.popLast() {
    if removed.contains(id) {
      guard let parents = graph[id] else { throw AIProblem("Unknown quest ID in the plan.") }
      if expanded.insert(id).inserted { queue.append(contentsOf: parents.reversed()) }
    } else if seen.insert(id).inserted { result.append(id) }
  }
  return result
}

func aiRepairedPrerequisites(id: String, graph: [String: [String]], removed: Set<String>) throws -> [String]? {
  guard !removed.contains(id), let old = graph[id], !removed.isDisjoint(with: old) else { return nil }
  return try aiExpandRemovedPrerequisites(old, graph: graph, removed: removed)
}

struct AIQuestBatch: Codable, Equatable, Sendable {
  let creates: [AIQuestBatchCreate]
  let updates: [AIQuestBatchEdit]
  let deletes: [String]
  func resolvingEditFields(quests: [String: Quest]) -> Self {
    Self(creates: creates, updates: updates.map { edit in
      guard let quest = quests[edit.id] else { return edit }
      var result = edit.withRequiredRepeatFields(for: quest)
      if quest.status == "Missed", let status = edit.status, status != "Missed", edit.deadline == nil {
        result.deadline = ""
      }
      return result
    }, deletes: deletes)
  }
  func validate(skillIDs: Set<String>, graph: [String: [String]], activeID: String?, protectedIDs: Set<String>, habitIDs: Set<String> = [], recoverySkills: Set<String> = [],
                recoveryQuestIDs: Set<String> = [],
                completedSteps: [String: [String]] = [:], previousSessions: [String: Int] = [:],
                currentSkills: [String: String] = [:], sessionQuestIDs: Set<String> = [], currentStatuses: [String: String] = [:],
                currentStepCounts: [String: Int] = [:], currentKinds: [String: String] = [:], currentBonuses: [String: Int] = [:]) throws -> Set<String> {
    guard (1...500).contains(creates.count + updates.count + deletes.count) else { throw AIProblem("Quest plan must contain 1–500 operations.") }
    let touched = updates.map(\.id) + deletes
    guard Set(touched).count == touched.count else { throw AIProblem("Duplicate update or deletion IDs.") }
    for id in touched {
      guard graph[id] != nil else { throw AIProblem("Unknown quest ID in the plan.") }
      guard id != activeID else { throw AIProblem("Stop the active session before changing its quest.") }
    }
    let aliases = creates.map(\.ref)
    guard Set(aliases).count == aliases.count else { throw AIProblem("Duplicate new quest reference.") }
    for q in creates {
      guard q.ref.range(of: #"^new:[A-Za-z0-9][A-Za-z0-9_-]{0,75}$"#, options: .regularExpression) != nil, graph[q.ref] == nil else { throw AIProblem("Invalid new quest reference.") }
      guard q.draft.valid(skillIDs: skillIDs), aiValidQuestKind(q.kind), aiValidDeadline(q.deadline, allowClear: false),
            q.dependencies.count <= 500,
            (0...40000).contains(q.bonus_milli ?? 0), (q.bonus_milli ?? 0) == 0 || q.kind == "Project",
            aiValidStepIndices(q.completed_step_indices, count: q.steps.count),
            q.kind == "Habit" ? (7...365).contains(q.planned_sessions) : !recoverySkills.contains(q.skill_id) else {
        throw AIProblem("Invalid quest fields or skill.")
      }
    }
    for q in updates {
      let wasHabit = habitIDs.contains(q.id)
      let isHabit = q.kind.map { $0 == "Habit" } ?? wasHabit
      let finalSkill = q.skill_id ?? currentSkills[q.id]
      let finalKind = q.kind ?? currentKinds[q.id]
      let finalBonus = q.bonus_milli ?? currentBonuses[q.id] ?? 0
      guard q.valid(), aiValidQuestKind(q.kind), aiValidDeadline(q.deadline, allowClear: true),
            (q.dependencies?.count ?? 0) <= 500,
            q.skill_id.map({ skillIDs.contains($0) && (!sessionQuestIDs.contains(q.id) || $0 == currentSkills[q.id]) }) ?? true,
            q.status == nil || currentStatuses[q.id] != "Completed",
            finalBonus == 0 || finalKind == "Project" || finalKind == nil,
            aiValidStepIndices(q.completed_step_indices, count: q.steps?.count ?? currentStepCounts[q.id] ?? 0),
            isHabit || !(finalSkill.map { recoverySkills.contains($0) } ?? recoveryQuestIDs.contains(q.id)),
            !isHabit || (7...365).contains(q.planned_sessions ?? previousSessions[q.id] ?? 7) else {
        throw AIProblem("Invalid quest edit.")
      }
      if let steps = q.steps, q.completed_step_indices == nil {
        let cleaned = steps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let counts = Dictionary(grouping: cleaned, by: { $0 }).mapValues(\.count)
        let required = Dictionary(grouping: completedSteps[q.id] ?? [], by: { $0.trimmingCharacters(in: .whitespacesAndNewlines) }).mapValues(\.count)
        guard required.allSatisfy({ counts[$0.key, default: 0] >= $0.value }) else {
          throw AIProblem("Keep completed quest steps when editing the plan.")
        }
      }
    }
    let removed = Set(deletes)
    let archived = removed.intersection(protectedIDs)
    var final = graph.filter { !removed.contains($0.key) }
    for q in creates { final[q.ref] = q.dependencies }
    for q in updates { if let deps = q.dependencies { final[q.id] = deps } }
    var indegree: [String: Int] = [:]
    var children: [String: [String]] = [:]
    for (id, deps) in final {
      guard Set(deps).count == deps.count else { throw AIProblem("Duplicate quest prerequisites.") }
      for dep in deps {
        guard final[dep] != nil else { throw AIProblem("Unknown or removed prerequisite. Update the dependent quest too.") }
        children[dep, default: []].append(id)
      }
      indegree[id] = deps.count
    }
    var ready = indegree.filter { $0.value == 0 }.map(\.key)
    var visited = 0
    while let id = ready.popLast() {
      visited += 1
      for child in children[id, default: []] {
        indegree[child, default: 0] -= 1
        if indegree[child] == 0 { ready.append(child) }
      }
    }
    guard visited == final.count else { throw AIProblem("Quest dependencies contain a cycle.") }
    return archived
  }
}

// Require a terminal completion. ChatGPT OAuth may deliver the finished output
// items separately and send only metadata in response.completed.
struct AIStreamParser: Sendable {
  private var lines: [String] = []
  private var eventBytes = 0
  private var wireBytes = 0
  private var eventName: String?
  private let oauthCompatibility: Bool
  private var responseID: String?
  // Data, rather than untyped dictionaries, keeps the parser Sendable.
  private var finishedItems: [Data] = []
  private var finishedKeys: Set<String> = []
  private var pendingKeys: Set<String> = []
  init(oauthCompatibility: Bool = false) { self.oauthCompatibility = oauthCompatibility }
  private(set) var completed = false
  private(set) var text = ""
  private(set) var batch: AIQuestBatch?
  private(set) var planError: String?
  private var questRows = AIQuestRowStream()
  private(set) var progress = AIStreamProgress()
  private(set) var usage: AIResponseUsage?
  private(set) var outlineOnly = false
  var hasQuestOperation: Bool { planError != nil || batch != nil }

  mutating func consume(_ line: String) throws {
    guard !completed else { return }
    wireBytes += line.utf8.count + 1
    guard wireBytes <= 8_000_000 else { throw AIProblem("AI response is too long.") }
    if !line.isEmpty {
      let fields = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
      let value = fields.count == 2 ? fields[1].dropFirst(fields[1].first == " " ? 1 : 0) : ""
      switch fields[0] {
      case "data":
        eventBytes += value.utf8.count + 1
        guard eventBytes <= 2_000_000, lines.count < 8192 else { throw AIProblem("AI response is too long.") }
        lines.append(String(value))
      case "event": eventName = String(value)
      default: break
      }
      return
    }
    let declaredEvent = eventName
    eventName = nil
    guard !lines.isEmpty else { return }
    let data = Data(lines.joined(separator: "\n").utf8)
    lines.removeAll(keepingCapacity: true)
    eventBytes = 0
    if data == Data("[DONE]".utf8) { throw AIProblem("AI response ended unexpectedly.") }
    guard let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let type = event["type"] as? String, declaredEvent == nil || declaredEvent == type else {
      throw AIProblem("Invalid AI response.", diagnostic: "SSE_FRAME")
    }
    switch type {
    case "response.reasoning_summary_text.delta":
      if let delta = event["delta"] as? String, progress.reasoningSummary.utf8.count < 32_000 {
        progress.reasoningStarted = true
        progress.reasoningSummary = String(decoding: (progress.reasoningSummary + delta).utf8.prefix(32_000), as: UTF8.self)
        progress.revision += 1
      }
    case "response.reasoning_summary_part.added":
      if !progress.reasoningSummary.isEmpty && progress.reasoningSummary.utf8.count < 31_998 { progress.reasoningSummary += "\n\n" }
      progress.reasoningStarted = true
      progress.revision += 1
    case "response.output_text.delta":
      if let delta = event["delta"] as? String, progress.preview.utf8.count < 64_000 {
        if progress.argumentBytes == 0 { progress.preview += delta }
        if progress.preview.utf8.count > 64_000 { progress.preview = String(decoding: progress.preview.utf8.prefix(64_000), as: UTF8.self) }
        progress.revision += 1
      }
    case "response.function_call_arguments.delta":
      if let delta = event["delta"] as? String {
        let first = progress.argumentBytes == 0
        let previousCount = progress.questCount
        progress.argumentBytes += delta.utf8.count
        questRows.consume(delta, progress: &progress)
        progress.preview = ""
        // Refresh the UI on meaningful events, not on every argument token.
        if first || progress.questCount != previousCount { progress.revision += 1 }
      }
    case "response.created":
      progress.responseStarted = true
      progress.revision += 1
      if let response = event["response"] as? [String: Any], let id = response["id"] as? String, !id.isEmpty {
        if let responseID, responseID != id { throw AIProblem("Invalid AI response.", diagnostic: "SSE_RESPONSE_ID") }
        responseID = id
      }
    case "response.output_item.added", "response.output_item.done":
      if let item = event["item"] as? [String: Any], item["type"] as? String == "reasoning" {
        progress.reasoningStarted = true
        progress.revision += 1
      }
      guard oauthCompatibility else { return }
      guard let item = event["item"] as? [String: Any] else {
        throw AIProblem("Invalid AI response.", diagnostic: "SSE_ITEM")
      }
      let key: String
      if let id = item["id"] as? String, !id.isEmpty { key = "id:" + id }
      else if let id = item["call_id"] as? String, !id.isEmpty { key = "call:" + id }
      else if let index = event["output_index"] as? Int, index >= 0 { key = "index:\(index)" }
      else { throw AIProblem("Invalid AI response.", diagnostic: "SSE_ITEM_ID") }
      if type == "response.output_item.added" {
        guard !finishedKeys.contains(key) else { throw AIProblem("Invalid AI response.", diagnostic: "SSE_ITEM_ORDER") }
        pendingKeys.insert(key)
      } else {
        guard finishedKeys.insert(key).inserted, finishedItems.count < 4096 else {
          throw AIProblem("Invalid AI response.", diagnostic: "SSE_DUPLICATE_ITEM")
        }
        pendingKeys.remove(key)
        finishedItems.append(try JSONSerialization.data(withJSONObject: item))
      }
    case "response.completed":
      guard let response = event["response"] as? [String: Any] else {
        throw AIProblem("Invalid AI response.", diagnostic: "SSE_COMPLETION")
      }
      let id = response["id"] as? String
      if let responseID, id != responseID {
        throw AIProblem("Invalid AI response.", diagnostic: "SSE_RESPONSE_ID")
      }
      let compatible = oauthCompatibility && id?.isEmpty == false
      guard response["error"] == nil || response["error"] is NSNull,
            response["incomplete_details"] == nil || response["incomplete_details"] is NSNull,
            response["status"] as? String == "completed" || (compatible && response["status"] == nil) else {
        throw AIProblem("Invalid AI response.", diagnostic: "SSE_STATUS")
      }
      let output: [[String: Any]]
      if let full = response["output"] as? [[String: Any]], !full.isEmpty {
        output = full
      } else if compatible, pendingKeys.isEmpty, !finishedItems.isEmpty,
                response["output"] == nil || response["output"] is NSNull || (response["output"] as? [Any])?.isEmpty == true {
        output = try finishedItems.map { data in
          guard let item = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIProblem("Invalid AI response.", diagnostic: "SSE_ITEM")
          }
          return item
        }
      } else {
        throw AIProblem("Invalid AI response.", diagnostic: "SSE_OUTPUT")
      }
      guard output.allSatisfy({ ["message", "reasoning", "function_call"].contains($0["type"] as? String ?? "") }) else {
        throw AIProblem("Invalid AI response.", diagnostic: "SSE_OUTPUT_TYPE")
      }
      func itemComplete(_ item: [String: Any]) -> Bool {
        item["status"] as? String == "completed" || (compatible && item["status"] == nil)
      }
      let calls = output.filter { $0["type"] as? String == "function_call" }
      if calls.count > 1 {
        planError = "Return exactly one complete propose_quest_plan call containing every requested operation."
      } else if let call = calls.first {
        guard let name = call["name"] as? String, ["propose_quest_plan", "ascend.propose_quest_plan"].contains(name),
              call["namespace"] == nil || call["namespace"] as? String == "ascend" || call["namespace"] is NSNull,
              itemComplete(call), let callID = call["call_id"] as? String, !callID.isEmpty,
              let arguments = call["arguments"] as? String else { throw AIProblem("Invalid AI response.", diagnostic: "SSE_TOOL_CALL") }
        progress.argumentBytes = arguments.utf8.count
        batch = Self.decodePlan(arguments, outlineOnly: &outlineOnly)
        if let batch {
          let titles = batch.creates.map(\.title) + batch.updates.compactMap(\.title)
          progress.questCount = titles.count
          progress.recentQuestTitles = Array(titles.suffix(6))
          progress.revision += 1
        } else if (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) == nil {
          planError = "The quest plan has malformed JSON. No changes were made."
        } else { planError = "The quest plan has invalid JSON or fields." }
      }
      let messages = output.filter { $0["type"] as? String == "message" }
      guard messages.allSatisfy({ itemComplete($0) && $0["role"] as? String == "assistant"
                     && $0["content"] is [[String: Any]] }) else { throw AIProblem("Invalid AI response.", diagnostic: "SSE_MESSAGE") }
      text = messages.flatMap { $0["content"] as? [[String: Any]] ?? [] }
        .compactMap { part in
          switch part["type"] as? String {
          case "output_text": return part["text"] as? String
          case "refusal": return part["refusal"] as? String
          default: return nil
          }
        }.joined(separator: "\n")
      guard text.utf8.count <= 64_000 else { throw AIProblem("AI response is too long.") }
      // Only public API summaries, not raw reasoning text or encrypted state.
      let summary = output.filter { $0["type"] as? String == "reasoning" }
        .flatMap { $0["summary"] as? [[String: Any]] ?? [] }
        .filter { $0["type"] as? String == "summary_text" }
        .compactMap { $0["text"] as? String }.joined(separator: "\n\n")
      if !summary.isEmpty { progress.reasoningSummary = String(decoding: summary.utf8.prefix(32_000), as: UTF8.self); progress.revision += 1 }
      usage = AIResponseUsage.decode(response["usage"])
      progress.responseComplete = true
      progress.revision += 1
      completed = true
    case "response.incomplete":
      let response = event["response"] as? [String: Any]
      let details = response?["incomplete_details"] as? [String: Any]
      throw AIProblem(details?["reason"] as? String == "max_output_tokens" ? "The AI response reached its output limit." : "AI request did not complete.")
    case "response.failed", "error":
      let response = event["response"] as? [String: Any]
      let detail = response?["error"] as? [String: Any] ?? event["error"] as? [String: Any] ?? event
      let code = detail["code"] as? String ?? ""
      if ["rate_limit_exceeded", "subscription_sharing_usage_limit_exceeded"].contains(code) {
        throw AIProblem("AI usage limit reached. Try again later.")
      }
      throw AIProblem("AI request did not complete.")
    case "response.cancelled":
      throw AIProblem("AI provider cancelled the request.")
    default: break
    }
  }

  func finish() throws -> String {
    guard completed, hasQuestOperation || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw AIProblem("AI response ended unexpectedly.")
    }
    return text
  }

  static func decodePlan(_ arguments: String) -> AIQuestBatch? {
    var outline = false
    return decodePlan(arguments, outlineOnly: &outline)
  }

  static func decodePlan(_ arguments: String, outlineOnly: inout Bool) -> AIQuestBatch? {
    outlineOnly = false
    let data = Data(arguments.utf8)
    guard data.count <= 256_000,
          var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
    // All operation arrays are optional. Normalize empty creation placeholders.
    if let tree = root["tree"] as? [Any], tree.isEmpty { root.removeValue(forKey: "tree") }
    if let raw = root.removeValue(forKey: "renames") {
      guard let rows = raw as? [[String]], rows.count <= 500,
            rows.allSatisfy({ $0.count == 2 }),
            let updates = (root["updates"] ?? []) as? [[String: Any]] else { return nil }
      root["updates"] = updates + rows.map { ["id": $0[0], "title": $0[1]] }
    }
    if root["tree"] != nil {
      if let creates = root["creates"] as? [Any], creates.isEmpty { root.removeValue(forKey: "creates") }
      guard let expanded = expandCompactTree(root) else { return nil }
      root = expanded
    }
    let rootFields: Set<String> = ["creates", "updates", "deletes", "create_defaults", "outline_only"]
    let fields: Set<String> = ["title", "outcome", "minutes", "planned_sessions", "priority", "difficulty", "steps", "dependencies", "kind", "deadline", "bonus_milli", "completed_step_indices"]
    var value = root
    for key in ["creates", "updates", "deletes"] where value[key] == nil { value[key] = [] as [Any] }
    guard Set(value.keys).isSubset(of: rootFields),
          let creates = value["creates"] as? [[String: Any]], let updates = value["updates"] as? [[String: Any]],
          let deletes = value["deletes"] as? [String], (1...500).contains(creates.count + updates.count + deletes.count),
          creates.allSatisfy({ Set($0.keys).isSubset(of: fields.union(["ref", "skill_id"])) }),
          updates.allSatisfy({ Set($0.keys).isSubset(of: fields.union(["id", "skill_id", "status"])) }) else { return nil }
    if let marker = value.removeValue(forKey: "outline_only") {
      guard let flag = marker as? Bool else { return nil }
      outlineOnly = flag
    }
    let allowed: Set<String> = ["skill_id", "minutes", "planned_sessions", "priority", "difficulty", "kind", "bonus_milli"]
    let rawDefaults = value.removeValue(forKey: "create_defaults")
    let defaults: [String: Any]
    if let rawDefaults {
      guard let supplied = rawDefaults as? [String: Any], Set(supplied.keys).isSubset(of: allowed) else { return nil }
      defaults = supplied
    } else { defaults = [:] }
    if outlineOnly {
      guard !creates.isEmpty else { return nil }
      // All structural information is still required: IDs, titles, target skill
      // and dependencies. Only missing study text and ordinary metadata default.
      let local: [String: Any] = ["outcome": "", "steps": [String](), "minutes": 30,
        "planned_sessions": 1, "priority": 2, "difficulty": 1.0, "kind": "Project"]
      value["creates"] = creates.map { local.merging(defaults) { _, override in override }.merging($0) { _, override in override } }
    } else {
      value["creates"] = creates.map { defaults.merging($0) { _, override in override } }
    }
    guard let expanded = try? JSONSerialization.data(withJSONObject: value), expanded.count <= 512_000 else { return nil }
    return try? JSONDecoder().decode(AIQuestBatch.self, from: expanded)
  }

  // 1-based row position is the new quest ID. Negative indices reference
  // the optional existing-ID table. No UUID or repeated alias per new row.
  private static func expandCompactTree(_ root: [String: Any]) -> [String: Any]? {
    let allowed: Set<String> = ["tree", "existing", "create_defaults", "updates", "deletes"]
    let overrides: Set<String> = ["skill_id", "minutes", "planned_sessions", "priority", "difficulty", "kind", "deadline", "bonus_milli"]
    guard Set(root.keys).isSubset(of: allowed),
          let rows = root["tree"] as? [[Any]], (1...500).contains(rows.count) else { return nil }
    let existing: [String]
    if let raw = root["existing"] {
      guard let ids = raw as? [String], ids.count <= 500, Set(ids).count == ids.count,
            ids.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("new:") }) else { return nil }
      existing = ids
    } else { existing = [] }
    func reference(_ raw: Any) -> String? {
      guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            let id = raw as? Int, id != 0 else { return nil }
      if id > 0 { return id <= rows.count ? "new:\(id)" : nil }
      guard id >= -existing.count else { return nil }
      return existing[-id - 1]
    }
    var creates: [[String: Any]] = []
    creates.reserveCapacity(rows.count)
    for (index, row) in rows.enumerated() {
      guard (1...3).contains(row.count), let title = row[0] as? String else { return nil }
      var dependencies: [String] = []
      if row.count >= 2 {
        guard let refs = row[1] as? [Any], refs.count <= 500 else { return nil }
        for raw in refs {
          guard let ref = reference(raw) else { return nil }
          dependencies.append(ref)
        }
      }
      var create: [String: Any] = ["ref": "new:\(index + 1)", "title": title, "dependencies": dependencies]
      if row.count == 3 {
        guard let fields = row[2] as? [String: Any], Set(fields.keys).isSubset(of: overrides) else { return nil }
        create.merge(fields) { _, value in value }
      }
      creates.append(create)
    }
    var expanded: [String: Any] = ["creates": creates, "updates": root["updates"] ?? [],
                                  "deletes": root["deletes"] ?? [], "outline_only": true]
    if let defaults = root["create_defaults"] { expanded["create_defaults"] = defaults }
    return expanded
  }

}


// Some ChatGPT responses omit the SSE media type or use a generic JSON/plain
// media type. Determine framing from the first non-whitespace byte only for
// those compatible types; never treat HTML, arbitrary text, or partial output
// as a successful response. Both formats use the same terminal/tool validator.
struct AIResponseBodyDecoder {
  private enum Format { case undecided, sse, json }
  private var format: Format
  private var prefix = Data()
  private var json = Data()
  private var lineDecoder = AILineDecoder()
  private var parser: AIStreamParser
  private let diagnostic: String
  private var received = 0

  init(mimeType: String?, status: Int, oauth: Bool) throws {
    parser = AIStreamParser(oauthCompatibility: oauth)
    let mime = mimeType?.lowercased()
    let safeType = mime.flatMap { value in
      value.utf8.count <= 80 && value.range(of: #"^[a-z0-9!#$&^_.+\-]+/[a-z0-9!#$&^_.+\-]+$"#, options: .regularExpression) != nil ? value : nil
    } ?? (mime == nil ? "missing" : "invalid")
    diagnostic = "HTTP_CONTENT_TYPE: \(status), \(safeType)"
    if mime == "text/event-stream" {
      format = .sse
    } else if mime == "application/json" || mime == nil || ["text/plain", "application/octet-stream", "application/x-event-stream"].contains(mime ?? "") {
      format = .undecided
    } else {
      throw AIProblem("Invalid AI response.", diagnostic: diagnostic)
    }
  }

  var completed: Bool { parser.completed }
  var progress: AIStreamProgress { parser.progress }

  mutating func consume(_ byte: UInt8) throws {
    guard !completed else { return }
    received += 1
    guard received <= 8_000_000 else { throw AIProblem("AI response is too long.") }
    switch format {
    case .sse:
      if let line = try lineDecoder.consume(byte) { try parser.consume(line) }
    case .json:
      guard json.count < 2_000_000 else { throw AIProblem("AI response is too long.") }
      json.append(byte)
    case .undecided:
      prefix.append(byte)
      guard prefix.count <= 4096 else { throw AIProblem("Invalid AI response.", diagnostic: diagnostic) }
      // Allow the UTF-8 BOM at the start and JSON/SSE whitespace.
      let bom = Data([0xEF, 0xBB, 0xBF])
      if prefix.count < 3 && bom.starts(with: prefix) { return }
      let body = prefix.starts(with: bom) ? prefix.dropFirst(3) : prefix[...]
      guard let first = body.first(where: { ![9, 10, 13, 32].contains($0) }) else { return }
      if first == 123 { // '{': a full Responses API JSON document.
        format = .json
        json = Data(body)
      } else if [58, 100, 101, 105, 114].contains(first) { // : / data / event / id / retry
        format = .sse
        for initial in prefix {
          if let line = try lineDecoder.consume(initial) { try parser.consume(line) }
        }
      } else {
        throw AIProblem("Invalid AI response.", diagnostic: diagnostic)
      }
      prefix.removeAll()
    }
  }

  mutating func finish() throws -> AIStreamParser {
    switch format {
    case .undecided:
      throw AIProblem("Invalid AI response.", diagnostic: diagnostic)
    case .json:
      guard let response = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
        throw AIProblem("Invalid AI response.", diagnostic: "HTTP_JSON_FORMAT")
      }
      if let error = response["error"] as? [String: Any] {
        let code = error["code"] as? String ?? ""
        if ["rate_limit_exceeded", "subscription_sharing_usage_limit_exceeded"].contains(code) {
          throw AIProblem("AI usage limit reached. Try again later.")
        }
        throw AIProblem("AI request did not complete.", diagnostic: "HTTP_JSON_ERROR")
      }
      guard let id = response["id"] as? String, !id.isEmpty,
            response["object"] == nil || response["object"] as? String == "response",
            response["status"] as? String == "completed",
            let output = response["output"] as? [[String: Any]], !output.isEmpty else {
        throw AIProblem("Invalid AI response.", diagnostic: "HTTP_JSON_COMPLETION")
      }
      let event: [String: Any] = ["type": "response.completed", "response": response]
      let data = try JSONSerialization.data(withJSONObject: event)
      try parser.consume("data: " + String(decoding: data, as: UTF8.self))
      try parser.consume("")
    case .sse: break
    }
    _ = try parser.finish()
    return parser
  }
}

func aiBase64URL(_ data: Data) -> String {
  data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
    .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}
func aiDecodeBase64URL(_ value: String) -> Data? {
  let base = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
  return Data(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4))
}

func aiCallback(_ target: String, state: String) -> [String: String]? {
  guard target.hasPrefix("/auth/callback?"),
        let components = URLComponents(string: "http://127.0.0.1" + target),
        components.path == "/auth/callback", components.fragment == nil else { return nil }
  var result: [String: String] = [:]
  for item in components.queryItems ?? [] {
    guard result[item.name] == nil, let value = item.value else { return nil }
    result[item.name] = value
  }
  guard !state.isEmpty, result["state"] == state,
        result["iss"] == nil || result["iss"] == "https://auth.openai.com",
        (result["code"]?.isEmpty == false) != (result["error"]?.isEmpty == false) else { return nil }
  return result
}

func aiForm(_ values: [String: String]) -> Data {
  let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
  return Data(values.sorted { $0.key < $1.key }.map { key, value in
    key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
  }.joined(separator: "&").utf8)
}
