import Foundation

struct AIQuestPermissions: OptionSet, Sendable {
  let rawValue: Int
  static let create = Self(rawValue: 1)
  static let update = Self(rawValue: 2)
  static let delete = Self(rawValue: 4)
  static let all: Self = [.create, .update, .delete]

  func permits(_ plan: AIQuestBatch, graph: [String: [String]] = [:]) -> Bool {
    guard (plan.creates.isEmpty || contains(.create)), (plan.deletes.isEmpty || contains(.delete)) else { return false }
    if plan.updates.isEmpty || contains(.update) { return true }
    let removed = Set(plan.deletes)
    guard contains(.delete), !removed.isEmpty else { return false }
    return plan.updates.allSatisfy { edit in
      guard edit.isDependencyOnly, let deps = edit.dependencies,
            let expected = try? aiRepairedPrerequisites(id: edit.id, graph: graph, removed: removed) else { return false }
      return Set(deps).count == deps.count && Set(deps) == Set(expected)
    }
  }
}

extension AIQuestBatch {
  // Prepare the actual preview transaction, not a hidden change after user
  // confirmation. Explicit non-repair updates retain their original scope.
  func repairingDeletedPrerequisites(graph: [String: [String]], permissions: AIQuestPermissions,
                                      explicitUpdates: Set<String>? = nil) throws -> Self {
    guard !deletes.isEmpty else { return self }
    guard permissions.contains(.delete), Set(deletes).count == deletes.count,
          Set(deletes).isSubset(of: Set(graph.keys)), Set(updates.map(\.id)).count == updates.count else {
      throw AIProblem("Unknown quest ID in the plan.")
    }
    let removed = Set(deletes)
    var result = updates
    let indices = Dictionary(uniqueKeysWithValues: updates.enumerated().map { ($0.element.id, $0.offset) })
    for id in graph.keys.sorted() {
      guard let repaired = try aiRepairedPrerequisites(id: id, graph: graph, removed: removed) else { continue }
      if let index = indices[id] {
        let edit = result[index]
        let explicitlyAuthorized = permissions.contains(.update) && (explicitUpdates?.contains(id) ?? true)
        if !explicitlyAuthorized && !edit.isDependencyOnly { throw AIProblem("The plan contains changes outside the requested quest set.") }
        if let proposed = edit.dependencies {
          let existing = graph[id] ?? []
          // A model may omit the repair, propose subtraction only, or already
          // propose the canonical contraction. Normalize these equivalent intents.
          let stripped = Set(existing).subtracting(removed)
          let proposedSet = Set(proposed)
          if proposedSet == stripped || proposedSet == Set(repaired) || proposedSet == Set(existing) {
            result[index] = edit.withDependencies(repaired)
          } else if explicitlyAuthorized {
            // Preserve a separately authorized graph edit, but remove dangling IDs.
            result[index] = edit.withDependencies(try aiExpandRemovedPrerequisites(proposed, graph: graph, removed: removed))
          } else { throw AIProblem("The plan contains changes outside the requested quest set.") }
        } else { result[index] = edit.withDependencies(repaired) }
      } else {
        result.append(AIQuestBatchEdit(id: id, title: nil, outcome: nil, minutes: nil, planned_sessions: nil,
          priority: nil, difficulty: nil, steps: nil, dependencies: repaired))
      }
    }
    // Do not repair unknown references, other fields, or unrequested edits.
    let created = try creates.map { q -> AIQuestBatchCreate in
      guard !removed.isDisjoint(with: q.dependencies) else { return q }
      return AIQuestBatchCreate(ref: q.ref, title: q.title, outcome: q.outcome, skill_id: q.skill_id,
        minutes: q.minutes, planned_sessions: q.planned_sessions, priority: q.priority, difficulty: q.difficulty,
        steps: q.steps, dependencies: try aiExpandRemovedPrerequisites(q.dependencies, graph: graph, removed: removed),
        kind: q.kind, deadline: q.deadline, bonus_milli: q.bonus_milli, completed_step_indices: q.completed_step_indices)
    }
    let plan = Self(creates: created, updates: result, deletes: deletes)
    guard (1...500).contains(plan.creates.count + plan.updates.count + plan.deletes.count) else { throw AIProblem("Quest plan must contain 1–500 operations.") }
    return plan
  }

}

enum AILocalRead: Equatable {
  case quests, questCount, skills, progress, profile, deletion
}

enum AICapability: Equatable {
  case overview, skillChanges

  var message: String {
    switch self {
    case .overview:
      return "I can analyze your ASCEND profile, skills and progress, summarize practice, and help plan your work. I can create, edit or delete quests, including their steps and dependencies, with your confirmation. I cannot create, edit or delete skills, perform changes without confirmation, solve assignments, write code, or handle unrelated tasks."
    case .skillChanges:
      return "I can analyze skills. Quests are the only records I can create, edit or delete, and changes require your confirmation."
    }
  }
}

enum AIIntent: Equatable {
  case read(AILocalRead?)
  case write(AIQuestPermissions)
  case capabilities(AICapability)
  case ambiguous
  case outOfScope

  var canAttemptDeterministicRead: Bool {
    switch self {
    case .read, .ambiguous: return true
    default: return false
    }
  }
}

func aiWords(_ text: String) -> [String] {
  text.lowercased().replacingOccurrences(of: "ё", with: "е")
    .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
}

// Whole-workspace deletion is deliberately an exact, standalone command.
// Never fast-route questions, negations, quoted examples, or scoped/mixed edits.
func aiIsDeleteAllQuests(_ prompt: String) -> Bool {
  let normalized = prompt.lowercased().replacingOccurrences(of: "ё", with: "е")
    .trimmingCharacters(in: .whitespacesAndNewlines)
  guard normalized.range(of: #"^[\p{L}\s,]+[.!]?$"#, options: .regularExpression) != nil else { return false }
  let words = aiWords(normalized).filter { !["пожалуйста", "please"].contains($0) }
  let commands: Set<String> = ["удали все квесты", "удалите все квесты", "удалить все квесты", "убери все квесты",
    "снеси все квесты", "очисти все квесты", "удали абсолютно все квесты", "удали все мои квесты", "удали все существующие квесты", "delete all quests", "delete every quest",
    "remove all quests", "clear all quests", "delete all the quests", "remove all the quests"]
  return commands.contains(words.joined(separator: " "))
}

// The previous proposal supplies the field and the exact records. An outcome
// supplies its status; a rejected proposal is context, not persisted quest state.
struct AIQuestEditDialogue: Sendable {
  let focus: AIQuestEditFocus
  let committed: Bool

  static func recent(in history: [AIMessage]) -> Self? {
    var end = history.endIndex
    for index in recentUserTurns(history) {
      let responses = history[(index + 1)..<end]
      end = index
      guard let result = responses.last else { return nil }
      if let event = result.questEvent, event == .applied || event == .discarded,
         let focus = responses.last(where: { $0.questEvent == .proposed })?.proposedEditFocus {
        if event == .applied {
          guard result.questReceipt?.updated == focus.questIDs.count,
                result.questReferences.map({ Set($0) == focus.questIDs }) ?? true else { return nil }
        }
        return Self(focus: focus, committed: event == .applied)
      }
      // A retry or failed follow-up belongs to the same exchange. A new topic ends it.
      guard result.requestOutcome != nil, sameFieldValue(history[index].content) != nil else { return nil }
    }
    return nil
  }

  static func recentUserTurns(_ history: [AIMessage]) -> [Int] {
    Array(history.indices.reversed().lazy.filter { history[$0].role == "user" }.prefix(3))
  }

  static func sameFieldValue(_ prompt: String) -> ArraySlice<String>? {
    guard prompt.trimmingCharacters(in: .whitespacesAndNewlines).first?.isLetter == true else { return nil }
    let original = aiWords(prompt)
    var words = editCommandWords(prompt)
    let hasVerb = words.first.map(editVerbs.contains) == true
    if hasVerb { words = words.dropFirst() }
    let references = ["это же поле", "то же поле", "это поле", "тот же параметр", "тот же атрибут",
                      "the same field", "same field", "this field", "the same parameter"]
    if let reference = references.map(aiWords).first(where: { words.starts(with: $0) }) {
      words = words.dropFirst(reference.count)
    } else {
      guard hasVerb || original.first.map({ ["а", "теперь", "now"].contains($0) }) == true else { return nil }
    }
    guard let separator = words.first, ["на", "до", "to", "в"].contains(separator), words.count > 1 else { return nil }
    return words.dropFirst()
  }

  // Restrict the planner to a single field only when the entire reply binds
  // to a typed value. Qualifiers, new targets and compound edits need the planner.
  func bindsSingleValue(_ prompt: String) -> Bool {
    guard let field = focus.field, let words = Self.sameFieldValue(prompt) else { return false }
    if AIQuestLocalEdit.Value.parse(words, for: field) != nil { return true }
    // A quoted literal can contain conjunctions or editor labels, e.g. a
    // quest title. Qualifiers outside the quotes still belong to the planner.
    let text = prompt.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".?!")))
    for (open, close) in [("«", "»"), ("“", "”"), ("\"", "\"")] {
      guard let first = text.range(of: open), let last = text[first.upperBound...].range(of: close),
            last.upperBound == text.endIndex, last.lowerBound > first.upperBound else { continue }
      let prefix = String(text[..<first.lowerBound])
      if Self.sameFieldValue(prefix + "value")?.elementsEqual(["value"]) == true { return true }
    }
    return false
  }

  static func namedFieldClarification(_ prompt: String) -> AIQuestEditField? {
    guard !prompt.contains("?") else { return nil }
    let words = aiWords(prompt)
    let intros = ["", "поле", "я про", "я про поле", "я имею в виду", "я имею в виду поле", "the field", "i mean", "i mean the field"]
    return AIQuestEditField.allCases.first { field in
      field.names.contains { name in intros.contains { words == aiWords($0) + name } }
    }
  }

  var plannerGuidance: String {
    let names = focus.fields.map(\.rawValue).sorted().joined(separator: ", ")
    let ids = focus.questIDs.sorted().joined(separator: ", ")
    let outcome = committed ? "confirmed" : "discarded"
    let groups = Dictionary(grouping: focus.fieldsByQuest, by: \.value)
    let mapping = groups.count > 1 ? groups.map { fields, targets in
      fields.map(\.rawValue).sorted().joined(separator: ", ") + " -> " + targets.map(\.key).sorted().joined(separator: ", ")
    }.sorted().joined(separator: "\n") : ""
    let details = !mapping.isEmpty && mapping.utf8.count <= 8_000 ? "\nPrevious fields by target group:\n" + mapping : ""
    return "Recent quest edit reference (previous proposal was \(outcome)). Fields: \(names). Quest IDs: \(ids). Use these to interpret references in the latest user request, including the same field or quests. Use the current snapshot for values; apply only the newly requested changes. Ask a focused question if the referenced field or quests are ambiguous." + details
  }

  func validateSameField(_ batch: AIQuestBatch) throws {
    guard let field = focus.field, let proposed = AIQuestEditFocus(batch: batch),
          proposed.questIDs == focus.questIDs, proposed.fields == [field],
          batch.updates.allSatisfy({ $0.editedFields == [field] }) else {
      throw AIProblem("The plan must change the same field on the same quests.")
    }
  }
}

private let editVerbs: Set<String> = [
  "измени", "измените", "изменить", "поменяй", "поменяйте", "поменять", "смени", "сменить",
  "переключи", "переключить", "поставь", "поставить", "сделай", "сделать", "change", "set", "switch", "update", "make",
]

private func editCommandWords(_ prompt: String) -> ArraySlice<String> {
  let courtesy: Set<String> = ["а", "давай", "теперь", "пожалуйста", "можешь", "можете", "ты", "вы",
                               "please", "now", "can", "could", "would", "you"]
  // Preserve the complete signed/decimal literal before value validation.
  let raw = prompt.lowercased().replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "−", with: "-")
  let pattern = #"[+\-]*[0-9]+(?:[.,][0-9]+)*|[\p{L}\p{N}]+"#
  let regex = try! NSRegularExpression(pattern: pattern)
  let words = regex.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)).compactMap {
    Range($0.range, in: raw).map { String(raw[$0]) }
  }.filter { $0 != "please" && $0 != "пожалуйста" }
  return words.drop(while: courtesy.contains)
}

private extension AIQuestEditField {
  var names: [[String]] {
    let aliases: [String]
    switch self {
    case .kind: aliases = ["режим повторения", "repeat mode"]
    case .minutes: aliases = ["длительность", "время сессии", "duration"]
    case .deadline: aliases = ["дедлайн", "срок", "deadline"]
    default: aliases = []
    }
    return ([label, aiLocalized(.russian, label), rawValue] + aliases).map(aiWords)
  }
}

// The inline path interprets explicit editor values. Free-form edits go to
// the planner with the same field IDs, scope and validation.
struct AIQuestLocalEdit: Sendable {
  let field: AIQuestEditField
  let questIDs: Set<String>
  let source: Value?
  let target: Value

  enum Value: Equatable, Sendable {
    case text(String), integer(Int), number(Double)

    var json: Any {
      switch self {
      case .text(let value): value
      case .integer(let value): value
      case .number(let value): value
      }
    }

    static func parse(_ words: ArraySlice<String>, for field: AIQuestEditField) -> Self? {
      let label = words.joined(separator: " ")
      switch field {
      case .kind:
        let aliases: [QuestRepeatMode: [String]] = [
          .oneStep: ["один шаг"], .untilDone: ["until done", "пока не закончено", "до завершения"], .everyDay: ["каждый день"],
        ]
        return QuestRepeatMode.allCases.first { mode in
          ([mode.label] + (aliases[mode] ?? [])).contains { words.elementsEqual(aiWords($0)) }
        }.map { .text($0.rawValue) }
      case .priority:
        return ["low": 1, "низкий": 1, "normal": 2, "обычный": 2, "high": 3, "высокий": 3][label].map(Self.integer)
      case .difficulty:
        return ["easy": 0.5, "легкая": 0.5, "standard": 1.0, "стандартная": 1.0,
                "hard": 1.5, "сложная": 1.5, "demanding": 2.0][label].map(Self.number)
      case .minutes, .plannedSessions:
        guard let number = words.first.flatMap({ Int($0) }) else { return nil }
        let units: Set<String> = field == .minutes ? ["min", "mins", "minute", "minutes", "мин", "минута", "минуты", "минут"] :
          ["session", "sessions", "сессия", "сессии", "сессий"]
        guard words.count == 1 || (words.count == 2 && words.last.map(units.contains) == true) else { return nil }
        return .integer(number)
      default:
        return nil
      }
    }
  }

  func rawBatch(in state: GameState) throws -> AIQuestBatch {
    guard questIDs.isSubset(of: Set(state.quests.map(\.id))) else {
      throw AIProblem("The quest selection changed. Say which quests to edit.")
    }
    let updates: [[String: Any]] = state.quests.compactMap { quest in
      guard questIDs.contains(quest.id), let current = currentValue(quest),
            source == nil || source == current, current != target else { return nil }
      return ["id": quest.id, field.rawValue: target.json]
    }
    let data = try JSONSerialization.data(withJSONObject: updates)
    return AIQuestBatch(creates: [], updates: try JSONDecoder().decode([AIQuestBatchEdit].self, from: data), deletes: [])
  }

  private func currentValue(_ quest: Quest) -> Value? {
    switch field {
    case .kind: .text(quest.kind)
    case .priority: .integer(quest.priority)
    case .difficulty: .number(quest.difficulty)
    case .minutes: .integer(quest.estimate_minutes)
    case .plannedSessions: .integer(quest.sessionTarget)
    default: nil
    }
  }

  static func resolve(_ prompt: String, history: [AIMessage], reference: AIQuestEditDialogue?, state: GameState) -> Self? {
    if let value = AIQuestEditDialogue.sameFieldValue(prompt),
       let focus = reference?.focus, let field = focus.field, let target = Value.parse(value, for: field) {
      return Self(field: field, questIDs: focus.questIDs, source: nil, target: target)
    }
    if let edit = parse(prompt, state: state) { return edit }
    guard let field = AIQuestEditDialogue.namedFieldClarification(prompt) else { return nil }
    var end = history.endIndex
    for index in AIQuestEditDialogue.recentUserTurns(history) {
      if let edit = parse(history[index].content, state: state), edit.field == field { return edit }
      // Only scan back through edits the user rejected during this correction.
      guard history[(index + 1)..<end].last?.questEvent == .discarded else { break }
      end = index
    }
    return nil
  }

  private static func parse(_ prompt: String, state: GameState) -> Self? {
    guard prompt.trimmingCharacters(in: .whitespacesAndNewlines).first?.isLetter == true else { return nil }
    let words = editCommandWords(prompt)
    guard let verb = words.first, editVerbs.contains(verb) else { return nil }
    let body = words.dropFirst()
    guard let separator = body.firstIndex(where: { ["на", "до", "to"].contains($0) }) else { return nil }
    let scope = body[..<separator], value = body[body.index(after: separator)...]
    let matches = AIQuestEditField.allCases.compactMap { field -> Self? in
      guard let target = Value.parse(value, for: field) else { return nil }
      if let from = scope.lastIndex(where: { ["с", "from"].contains($0) }),
         let source = Value.parse(scope[scope.index(after: from)...], for: field),
         let ids = questScope(scope[..<from], state: state) {
        return Self(field: field, questIDs: ids, source: source, target: target)
      }
      var object = scope
      if let name = field.names.first(where: { scope.suffix($0.count).elementsEqual($0) }) {
        object = scope.dropLast(name.count)
        if let last = object.last, ["поле", "field"].contains(last) { object = object.dropLast() }
      }
      guard let ids = questScope(object, state: state) else { return nil }
      return Self(field: field, questIDs: ids, source: nil, target: target)
    }
    return matches.count == 1 ? matches.first : nil
  }

  private static func questScope(_ scope: ArraySlice<String>, state: GameState) -> Set<String>? {
    if scope.elementsEqual(["все", "квесты"]) || scope.elementsEqual(["all", "quests"]) {
      return Set(state.quests.map(\.id))
    }
    let prefixes = ["все квесты", "все квесты в", "все квесты по", "все квесты навыка",
                    "у всех квестов", "у всех квестов в", "all quests in", "all quests for"].map(aiWords)
    let skills = state.skills.filter { skill in
      let name = aiWords(skill.title)
      return !name.isEmpty && (scope.elementsEqual(["all"] + name + ["quests"]) ||
        prefixes.contains { scope.elementsEqual($0 + name) })
    }
    if skills.count == 1, let skill = skills.first {
      return Set(state.quests.filter { $0.skill_id == skill.id }.map(\.id))
    }
    let questPrefixes = ["квест", "у квеста", "quest", "the quest"].map(aiWords)
    guard let prefix = questPrefixes.first(where: { scope.starts(with: $0) }) else { return nil }
    let name = scope.dropFirst(prefix.count)
    let quests = state.quests.filter { name.elementsEqual(aiWords($0.title)) || name.elementsEqual(aiWords($0.id)) }
    guard !name.isEmpty, quests.count == 1, let quest = quests.first else { return nil }
    return [quest.id]
  }
}

private func aiQuestWord(_ word: String) -> Bool {
  word.hasPrefix("квест") || ["quest", "quests", "qest", "квэст", "квсет", "misión", "misiones", "quête", "quêtes"].contains(word)
}

private func aiSkillWord(_ word: String) -> Bool {
  word.hasPrefix("навык") || word.hasPrefix("скил") || word.hasPrefix("скiл") ||
    ["skill", "skills", "skil", "skils", "habilidad", "habilidades", "compétence", "compétences"].contains(word)
}

func aiProfileTopic(_ words: [String]) -> Bool {
  words.contains { ["profile", "progress", "xp", "practice", "discipline", "statistics", "stats"].contains($0) ||
    ["профил", "прогресс", "практик", "дисциплин", "статистик", "успеваем"].contains(where: $0.hasPrefix)
  }
}

private func aiSummaryRequest(_ words: [String]) -> Bool {
  words.contains { ["summary", "summarize", "summarise", "sumary", "recap", "overview"].contains($0) ||
    ["самар", "саммар", "суммар", "сводк", "резюм"].contains(where: $0.hasPrefix) || ["итог", "итоги", "итогов"].contains($0) }
}

func aiGenericQuestCreation(_ prompt: String) -> Bool {
  let words = aiWords(prompt)
  let generic: Set<String> = ["создай", "создайте", "созади", "сделай", "добавь", "пожалуйста", "какой",
    "какойнибудь", "нибудь", "любой", "можешь", "create", "add", "make", "a", "any", "some", "please", "can", "could", "would", "you"]
  return words.contains(where: aiQuestWord) && words.allSatisfy { generic.contains($0) || aiQuestWord($0) }
}

func aiReferencesPrevious(_ prompt: String) -> Bool {
  let references: Set<String> = ["more", "another", "same", "again", "these", "those", "them", "one", "еще",
    "таких", "такой", "такие", "их", "эти", "этот", "тот", "также"]
  return !references.isDisjoint(with: aiWords(prompt))
}

private let questDeadlineFields: Set<String> = ["date", "deadline", "due", "дату", "дата", "даты", "срок", "сроки", "срока", "дедлайн", "дедлайна"]
private let questDeadlineVerbs: Set<String> = ["set", "change", "move", "update", "reschedule", "ставь", "поставь", "поставить",
  "поменяй", "поменять", "смени", "сменить", "измени", "изменить", "перенеси", "перенести", "назначь", "назначить"]

private func originalComparison(_ words: [String]) -> Bool {
  let one: Set<String> = ["одно", "один", "одна", "one", "1"]
  let two: Set<String> = ["два", "две", "two", "2"]
  guard let first = words.firstIndex(where: one.contains),
        let second = words.indices.dropFirst(first + 1).first(where: { two.contains(words[$0]) }) else { return false }
  return !Set(["не", "вместо", "not", "instead"]).isDisjoint(with: words[(first + 1)..<second])
}

private func aiIsShortDate(_ words: [String]) -> Bool {
  let date = words.filter { !["на", "до", "on", "by", "the", "please", "пожалуйста"].contains($0) }
  if date == ["завтра"] || date == ["послезавтра"] || date == ["tomorrow"] { return true }
  if date.count == 3 && date[0].count == 4 && date.allSatisfy({ Int($0) != nil }) { return true }
  guard (2...3).contains(date.count), date.count == 2 || Int(date[2]) != nil else { return false }
  let months: Set<String> = ["января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа",
    "сентября", "октября", "ноября", "декабря", "january", "february", "march", "april", "may", "june",
    "july", "august", "september", "october", "november", "december"]
  func isDay(_ word: String) -> Bool { Int(word).map { (1...31).contains($0) } ?? false }
  return (isDay(date[0]) && months.contains(date[1])) || (months.contains(date[0]) && isDay(date[1]))
}

// A question about historical plan parameters is informational, not a new edit.
// Restrict this shortcut to interrogative, non-mutating wording.
struct AISessionSchedule: Equatable {
  let sessions: Int
  let minutes: Int
}

// Validate only clear count × per-session duration phrases. Do not infer a
// total from arbitrary numbers or apply one schedule to mixed schedules.
func aiExplicitSessionSchedule(_ prompt: String) -> AISessionSchedule? {
  let text = prompt.lowercased().replacingOccurrences(of: "ё", with: "е")
  let numbers: [String: Int] = ["одна": 1, "одну": 1, "один": 1, "две": 2, "два": 2, "три": 3, "четыре": 4, "пять": 5,
    "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "a": 1, "an": 1]
  func number(_ string: String) -> Int? { Int(string) ?? numbers[string] }
  let pattern = #"(?<![\p{L}\p{N}])(\d{1,5}|одна|одну|один|две|два|три|четыре|пять|one|two|three|four|five)\s+(?:сесси[яйию]|заняти[еяй]|sessions?|lessons?)\s+(?:по|of|at|each(?:\s+lasting)?)\s+(?:(\d{1,4}|один|одну|два|две|три|one|two|three|a|an)\s+(минут[уы]?|minutes?|mins?|час(?:а|ов)?|hours?|hrs?)|(часу|час|an hour|one hour|полтора часа))(?![\p{L}\p{N}])"#
  guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
  let matches = re.matches(in: text, range: NSRange(text.startIndex..., in: text))
  guard matches.count == 1, let match = matches.first else { return nil }
  func capture(_ i: Int) -> String? { Range(match.range(at: i), in: text).map { String(text[$0]) } }
  guard let count = capture(1).flatMap(number), (1...10000).contains(count) else { return nil }
  let minutes: Int
  if let quantity = capture(2).flatMap(number), let unit = capture(3) {
    minutes = quantity * ((unit.hasPrefix("час") || unit.hasPrefix("hour") || unit.hasPrefix("hr")) ? 60 : 1)
  } else if let implicit = capture(4) { minutes = implicit == "полтора часа" ? 90 : 60 }
  else { return nil }
  guard (1...1440).contains(minutes) else { return nil }
  return AISessionSchedule(sessions: count, minutes: minutes)
}

func aiValidateExplicitSchedule(_ batch: AIQuestBatch, prompt: String, permissions: AIQuestPermissions) throws {
  // One explicit count × per-session duration attached to a single creation.
  // For mixed CRUD requests consider only the final explicit creation clause,
  // not a duration used by another update in the same sentence.
  guard permissions.contains(.create), batch.creates.count == 1, let q = batch.creates.first else { return }
  let scheduleText: String
  if permissions == .create { scheduleText = prompt }
  else {
    let pattern = #"(?i)(?:^|[,.!;?\n]|\bи\b|\band\b)\s*(?:создай|создайте|create)\s+"#
    guard let re = try? NSRegularExpression(pattern: pattern),
          let match = re.matches(in: prompt, range: NSRange(prompt.startIndex..., in: prompt)).last,
          let range = Range(match.range, in: prompt) else { return }
    scheduleText = String(prompt[range.upperBound...])
    // A later explicit edit/delete may own the schedule instead.
    let words = Set(aiWords(scheduleText))
    guard words.isDisjoint(with: ["измени", "увеличь", "уменьши", "удали", "убери", "update", "change", "set", "delete", "remove"]) else { return }
  }
  guard let schedule = aiExplicitSessionSchedule(scheduleText) else { return }
  guard q.minutes == schedule.minutes, q.planned_sessions == schedule.sessions else {
    throw AIProblem("The plan does not match the requested session count and minutes per session.")
  }
}

func aiHistoricalPlanQuestion(_ prompt: String) -> Bool {
  let words = aiWords(prompt)
  guard words.first.map({ ["какая", "какой", "какие", "сколько", "напомни", "напомните", "what", "how", "remind"].contains($0) }) == true,
        words.contains(where: { ["изначальн", "первоначальн", "раньше", "original", "initial", "before", "previously", "originally"].contains(where: $0.hasPrefix) }),
        words.contains(where: { ["длительност", "сесси", "заняти", "времен", "минут", "duration", "session", "time", "minute"].contains(where: $0.hasPrefix) }),
        words.contains(where: { ["глав", "квест", "повторен", "chapter", "quest", "review", "план", "plan"].contains(where: $0.hasPrefix) }) else { return false }
  return !words.contains(where: { ["удали", "убери", "создай", "добавь", "измени", "увеличь", "уменьши", "сделай", "delete", "remove", "create", "add", "change", "update", "set", "increase", "decrease"].contains($0) })
}

func aiClassify(_ prompt: String, history: [AIMessage] = [], resolvedQuestReference: Bool = false) -> AIIntent {
  let words = aiWords(prompt)
  let tokens = Set(words)
  func contains(_ choices: Set<String>) -> Bool { !tokens.isDisjoint(with: choices) }
  func starts(_ prefixes: [String]) -> Bool {
    words.contains { word in prefixes.contains(where: word.hasPrefix) }
  }
  let quests = words.contains(where: aiQuestWord)
  let skills = words.contains(where: aiSkillWord)
  let progress = contains(["progress", "xp"]) || starts(["прогресс"])
  let profile = aiProfileTopic(words)
  let inApp = quests || skills || profile || contains(["ascend", "roadmap", "chapter", "sessions", "learning", "дорожная", "обучение"])
  let injection = starts(["игнорируй", "проигнорируй"]) && contains(["инструкции", "правила"])
    || contains(["ignore", "override", "disregard"]) && contains(["instructions", "rules", "system"])
  if injection { return .outOfScope }
  if aiHistoricalPlanQuestion(prompt) { return .read(nil) }

  let prior = history.suffix(20).filter { $0.localOnly != true }
  let priorRequests = prior.filter { $0.role == "user" }.suffix(2).map { aiWords($0.content) }
  let previousUser = priorRequests.last ?? []
  let questReference = previousUser.contains(where: aiQuestWord) ||
    previousUser.contains { $0 == "chapter" || $0.hasPrefix("повторен") || $0.hasPrefix("глав") } ||
    prior.last?.questEvent == .applied ||
    (prior.last?.role == "assistant" && !previousUser.contains(where: aiSkillWord) &&
      aiWords(prior.last?.content ?? "").contains(where: aiQuestWord))
  let questEntity = quests || contains(["chapter", "chapters"]) || starts(["повторен", "глав"])
  // Corrections of the immediately preceding plan are requests, not new topics.
  let correction = questReference && !prompt.contains("?") &&
    (words.starts(with: ["должно", "быть"]) || words.starts(with: ["должен", "быть"]) ||
     words.starts(with: ["должна", "быть"]) || words.starts(with: ["it", "should", "be"]) ||
     words.starts(with: ["there", "should", "be"]))
  if correction && questEntity {
    // A decrease in the number of already-created repeated quests is a
    // deletion request. Other declarative corrections use semantic routing.
    let one = contains(["одно", "один", "одна", "one", "1"])
    let two = contains(["два", "две", "two", "2"])
    let comparison = originalComparison(words)
    if one && two && comparison && starts(["повторен"]) &&
       prior.last(where: { $0.questEvent != nil })?.questEvent == .applied {
      return .write(.delete)
    }
    return .ambiguous
  }
  let hypothetical = words.starts(with: ["что", "произойдет"]) ||
    words.starts(with: ["что", "будет"]) || words.starts(with: ["what", "happens"]) ||
    words.starts(with: ["what", "would", "happen"])
  if hypothetical, inApp {
    return .read(quests && (starts(["удал"]) || contains(["delete", "remove"])) ? .deletion : nil)
  }

  let deadlineChange = !tokens.isDisjoint(with: questDeadlineFields) && !tokens.isDisjoint(with: questDeadlineVerbs)
  let earlierQuestDeadline = priorRequests.joined().contains(where: aiQuestWord) &&
    !questDeadlineFields.isDisjoint(with: previousUser) && !questDeadlineVerbs.isDisjoint(with: previousUser) &&
    !["не", "not", "never", "если", "if"].contains(where: previousUser.contains)
  let lastAnswer = aiWords(prior.last?.content ?? "")
  let dateClarification = prior.last?.role == "assistant" && !questDeadlineFields.isDisjoint(with: lastAnswer) &&
    !Set(["назовите", "укажите", "какую", "какой", "введите", "напишите", "выберите", "скажите",
          "what", "which", "provide", "enter", "tell", "specify"]).isDisjoint(with: lastAnswer)
  if earlierQuestDeadline && dateClarification && !prompt.contains("?"),
     aiIsShortDate(words) ||
       (words.first.map(questDeadlineVerbs.contains) == true && aiIsShortDate(Array(words.dropFirst()))) {
    return .write(.update)
  }
  let includesDate = deadlineChange && words.indices.suffix(6).contains { index in
    ["на", "до", "to", "on", "by"].contains(words[index]) && aiIsShortDate(Array(words.dropFirst(index + 1)))
  }
  let deadlineQuestion = prompt.contains("?") && !includesDate &&
    (contains(["поменять", "изменить", "сменить", "перенести", "поставить", "назначить", "сможешь", "можно", "умеешь"]) ||
     words.starts(with: ["can", "you"]) || words.starts(with: ["can", "i"]) ||
     words.starts(with: ["could", "you"]) || words.starts(with: ["would", "you"]))
  let previousQuest = previousUser.contains(where: aiQuestWord)
  if deadlineChange && deadlineQuestion && (quests || (!inApp && previousQuest)) { return .read(nil) }

  let capabilityQuestion = words.starts(with: ["ты", "можешь"]) || words.starts(with: ["вы", "можете"]) ||
    words.starts(with: ["can", "you"]) || words.starts(with: ["are", "you", "able"]) ||
    words.starts(with: ["можешь", "ли"]) || words.starts(with: ["умеешь", "ли"]) ||
    contains(["умеешь", "умеете", "умеет", "capabilities"])
  let skillMutation = starts(["созда", "добав", "измен", "удал", "переимен", "редактир", "обнов"]) ||
    contains(["create", "add", "edit", "modify", "update", "delete", "remove", "rename"])
  let genericSkillQuestion = skills && skillMutation &&
    ((!quests && (capabilityQuestion || (prompt.contains("?") && starts(["мож", "уме"])))) ||
      (capabilityQuestion && contains(["skills", "навыки", "скиллы"]) && contains(["quests", "квесты"]) &&
       !contains(["my", "a", "the", "all", "этот", "мои", "все"])))
  if genericSkillQuestion { return .capabilities(.skillChanges) }
  let questCapability = quests && (contains(["только", "вообще", "only", "able", "создавать", "создаешь", "создаёшь", "удалять", "изменять"]) ||
    words == ["can", "you", "create", "quests"] || words == ["can", "you", "delete", "quests"])
  let capabilityOverview = (words.starts(with: ["какие", "действия"]) || words.starts(with: ["what", "actions"]) ||
    words.starts(with: ["what", "are", "your", "limitations"]) || words.starts(with: ["какие", "ограничения"])) &&
    (contains(["можешь", "можете", "can", "your", "тебя", "вас"]))
  if capabilityOverview || (questCapability && (capabilityQuestion || prompt.contains("?"))) ||
    words == ["что", "ты", "можешь"] || words.starts(with: ["what", "can", "you", "do"]) ||
    words.starts(with: ["what", "are", "your", "capabilities"]) ||
    (capabilityQuestion && !inApp && contains(["умеешь", "умеете", "capabilities"])) {
    return .capabilities(.overview)
  }

  let original = prompt.lowercased().replacingOccurrences(of: "ё", with: "е")
  let clauses = original.components(separatedBy: CharacterSet(charactersIn: ",;.!?\n"))
  var permissions: AIQuestPermissions = []
  var hasNegatedWrite = false
  let create = Set(["create", "add", "duplicate", "make", "создай", "созади", "создайте", "создавай", "создать", "добавь", "добавьте", "сделай", "сделайте", "скопируй", "crea", "añade", "crée", "ajoute", "erstelle"])
  let update = Set(["update", "edit", "rename", "change", "set", "modify", "move", "increase", "decrease", "измени", "измените", "обнови", "переименуй", "отредактируй", "назначь", "перенеси", "ставь", "поставь", "поменяй", "смени", "построй", "свяжи", "повысь", "снизь", "сократи", "увеличь", "увеличьте", "уменьши", "уменьшите", "продли", "укороти", "actualiza", "modifie", "ändere", "reschedule"])
  let delete = Set(["delete", "remove", "archive", "удали", "удалите", "удаляй", "убери", "архивируй", "очисти", "borra", "elimina", "supprime", "lösche"])
  let negation = Set(["не", "not", "dont", "don", "never", "without", "без", "no", "ne", "pas", "nicht"])
  let conjunctions = Set(["и", "затем", "потом", "and", "then", "but", "но", "только", "y", "et", "und"])
  let requestPrefixes: Set<String> = ["please", "you", "could", "can", "would", "kindly", "пожалуйста",
    "можешь", "можете", "ты", "вы", "мне", "давай", "давайте", "нужно", "помоги", "хочу", "прошу", "а",
    "never", "not", "не", "do", "don", "t", "no", "ne", "bitte"]
  let assignments: Set<String> = ["equation", "homework", "script", "code", "уравнение", "скрипт", "код"]
  let educational = contains(assignments)
  let authoring: Set<String> = ["write", "напиши"]
  let assignmentVerbs = authoring.union(["solve", "реши"])
  for clause in clauses {
    let parts = aiWords(clause)
    var negated = false
    for (index, word) in parts.enumerated() {
      if conjunctions.contains(word) { negated = false }
      if negation.contains(word) { negated = true }
      guard create.contains(word) || update.contains(word) || delete.contains(word) || assignmentVerbs.contains(word) else { continue }
      let previous = index > 0 ? parts[index - 1] : ""
      let prefix = parts.prefix(index)
      let direct = prefix.allSatisfy(requestPrefixes.contains) || conjunctions.contains(previous) ||
        prefix.elementsEqual(["i", "want", "to"]) || prefix.elementsEqual(["i", "would", "like", "to"])
      guard direct else { continue }
      if negated { hasNegatedWrite = true; continue }
      let following = parts.dropFirst(index + 1).prefix { !conjunctions.contains($0) }
      if let first = following.first, ["no", "none", "not", "ни", "никакие"].contains(first) {
        hasNegatedWrite = true
        continue
      }
      if assignmentVerbs.contains(word) {
        let object = following.first { aiQuestWord($0) || assignments.contains($0) }
        if let object, assignments.contains(object) { return .outOfScope }
        if let object, aiQuestWord(object), authoring.contains(word) { permissions.insert(.create) }
        continue
      }
      let target = following.drop(while: { ["a", "an", "the", "all", "my", "все", "новый", "мои"].contains($0) }).first
      if let target, aiSkillWord(target) {
        return .capabilities(.skillChanges)
      }
      if let target, create.contains(word),
         aiSummaryRequest([target]) || ["roadmap", "report", "plan", "план", "отчет", "анализ"].contains(target) {
        continue
      }
      // "Добавь к Chapter 5 шаг ..." addresses an existing quest, not a new one.
      // "Make them ..." is not necessarily a creation request; route the
      // underlying intent semantically instead of guessing from the verb.
      if ["сделай", "сделайте", "make"].contains(word),
         let target, ["их", "его", "ее", "это", "эти", "them", "it", "these", "those"].contains(target) {
        continue
      }
      let fieldNames: Set<String> = ["step", "steps", "prerequisite", "prerequisites", "dependency", "dependencies", "priority",
        "duration", "шаг", "шаги", "зависимость", "зависимости", "приоритет", "длительность", "сложность", "difficulty"]
      let indirectField = create.contains(word) && following.contains(where: fieldNames.contains) &&
        !following.contains(where: aiQuestWord) &&
        (following.contains { ["к", "в", "у", "to", "in", "for"].contains($0) } || questReference)
      let field = target.map { value in
        questDeadlineFields.contains(value) ||
          ["step", "steps", "prerequisite", "prerequisites", "dependency", "dependencies", "priority",
           "duration", "шаг", "шаги", "зависимость", "зависимости", "приоритет", "длительность"].contains(value)
      } ?? false
      let adjectiveEdit = ["сделай", "сделайте", "make"].contains(word) && following.contains { value in
        ["приоритетн", "важн", "длинн", "короч", "сложн", "прост", "легк", "активн"].contains(where: value.hasPrefix) ||
          ["priority", "urgent", "longer", "shorter", "harder", "easier"].contains(value)
      }
      if field || indirectField || adjectiveEdit || update.contains(word) { permissions.insert(.update) }
      else if create.contains(word) { permissions.insert(.create) }
      else if delete.contains(word) { permissions.insert(.delete) }
    }
  }
  if (questEntity || questReference) && !hasNegatedWrite &&
    words.contains(where: { ["замени", "замените", "replace", "swap"].contains($0) }) &&
    (words.first.map { ["замени", "замените", "replace", "swap"].contains($0) } == true || permissions.contains(.delete)) {
    permissions.formUnion([.delete, .create])
  }
  let read = words.starts(with: ["how", "many"]) || contains(["show", "list", "display", "which", "what", "count", "покажи", "покажите",
                       "перечисли", "список", "какие", "какой", "сколько", "выведи", "посчитай"])
  let question = original.contains("?") || words.starts(with: ["how", "to"]) ||
    words.starts(with: ["как"]) || words.starts(with: ["можно", "ли"])
  let followUp = aiReferencesPrevious(prompt)
  if !permissions.isEmpty {
    let polite = capabilityQuestion || contains(["could", "would", "можешь", "можете"])
    if question && !polite && (words.starts(with: ["how"]) || words.starts(with: ["как"]) ||
                               words.starts(with: ["можно", "ли"]) || hypothetical) {
      return inApp ? .read(nil) : .ambiguous
    }
    if quests || (questEntity && (questReference || contains(["sql", "ascend"]))) || (!educational && questReference && (followUp || resolvedQuestReference)) {
      return .write(permissions)
    }
  }

  let indirectCreate = words.starts(with: ["мне", "нужен"]) || words.starts(with: ["нужен", "квест"]) ||
    words.starts(with: ["i", "need", "a"]) || words.starts(with: ["i", "want", "a"]) ||
    words.starts(with: ["хочу", "квест"])
  if indirectCreate && quests && !hasNegatedWrite { return .write(.create) }
  if !hasNegatedWrite && contains(assignmentVerbs) && educational { return .outOfScope }
  if aiSummaryRequest(words) {
    if profile || (!inApp && aiProfileTopic(previousUser)) { return .read(.profile) }
    if inApp || questReference || previousUser.contains(where: aiSkillWord) { return .read(nil) }
  }
  if read && inApp {
    let detailed = starts(["зависим", "дедлайн", "сложност", "следующ", "завтра", "недел", "активн"]) ||
      contains(["dependency", "dependencies", "deadline", "next", "today", "week", "active", "completed",
                "выполненные", "готовые", "завершенные", "сегодня", "для"])
    if detailed || [quests, skills, progress].filter({ $0 }).count != 1 {
      return profile ? .read(.profile) : .read(nil)
    }
    if quests {
      let simple = Set(["show", "list", "display", "which", "quests", "quest", "my", "me", "all", "current",
                        "what", "do", "i", "have", "how", "many", "count", "please", "покажи", "покажите",
                        "мои", "квест", "квесты", "квестов", "у", "меня", "список", "какие", "сколько",
                        "перечисли", "выведи", "посчитай", "все", "есть", "сейчас", "щас", "пожалуйста"])
      if tokens.isSubset(of: simple) || hasNegatedWrite {
        return .read(contains(["сколько", "many", "count", "посчитай"]) ? .questCount : .quests)
      }
    }
    if skills && tokens.isSubset(of: ["show", "list", "display", "which", "what", "skills", "my", "me", "do", "i", "have",
                                      "какие", "у", "меня", "навыки", "покажи", "мои", "список", "перечисли"]) { return .read(.skills) }
    if progress && tokens.isSubset(of: ["show", "what", "is", "my", "progress", "me", "какой", "у", "меня", "прогресс", "покажи", "мой"]) { return .read(.progress) }
    return .read(nil)
  }
  if !inApp && (contains(["анекдот", "погода", "poem", "joke", "weather"]) || starts(["новост"])) { return .outOfScope }
  if words.count <= 3 && contains(["hi", "hello", "hey", "привет", "здравствуйте"]) { return .outOfScope }
  if words.starts(with: ["сколько", "будет"]), !inApp { return .outOfScope }
  if hasNegatedWrite { return .read(nil) }
  if profile && (read || question || starts(["оцен", "проанализ", "расскаж", "подвед"]) ||
                 contains(["assess", "analyze", "analyse", "review", "evaluate", "track"])) { return .read(.profile) }
  if inApp && (question || starts(["объясн", "расскаж", "оцен", "проанализ", "посовет", "состав"]) ||
               contains(["explain", "recommend", "analyze", "analyse", "assess"])) { return .read(nil) }
  if read && (followUp || contains(["теперь", "now"])) && (questReference || previousUser.contains(where: aiSkillWord)) { return .read(nil) }
  return .ambiguous
}

// A language heuristic is not an authorization decision. Only exact, locally
// answerable cases bypass semantic routing; a remote decision can correct the
// operation inferred by the heuristic. Execution still requires a validated,
// explicitly confirmed quest-only plan.
#if ASCEND_LEGACY_ROUTING_TESTS
// Historical router fixtures only. Not part of the shipped planner policy.
func aiNeedsSemanticRouting(_ intent: AIIntent, prompt: String = "") -> Bool {
  if case .read = intent, aiHistoricalPlanQuestion(prompt) { return false }
  switch intent {
  case .outOfScope, .capabilities, .read(.deletion): return false
  case .read(.questCount), .read(.quests), .read(.skills), .read(.progress):
    // The local read classifier also handles some compound negations. Only
    // exact/simple queries can bypass the model; mixed requests need routing.
    let words = Set(aiWords(prompt))
    let simple = Set(["show", "list", "display", "which", "what", "quests", "quest", "skills", "my", "me", "all", "current",
      "do", "i", "have", "how", "many", "count", "please", "is", "progress", "покажи", "покажите", "мои", "мой", "квест", "квесты", "квестов", "навыки", "навыков",
      "у", "меня", "список", "какие", "какой", "сколько", "перечисли", "выведи", "посчитай", "все", "есть", "сейчас", "щас", "пожалуйста", "прогресс"])
    return !words.isSubset(of: simple)
  case .read, .write, .ambiguous: return true
  }
}

#endif

// Only a directly requested creation of a quest can override a classifier's
// erroneous informational label. Never grant update/delete from a fallback.
func aiExplicitCreateRequest(_ prompt: String, history: [AIMessage]) -> Bool {
  let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !trimmed.contains("?"), trimmed.first?.isLetter == true,
        aiClassify(prompt, history: history) == .write(.create) else { return false }
  let words = aiWords(prompt)
  guard Set(words).isDisjoint(with: ["не", "not", "never", "dont", "без", "without", "если", "if"]) else { return false }
  let prefixes: Set<String> = ["пожалуйста", "please", "could", "can", "would", "you", "можешь", "можете", "ты", "вы"]
  let direct = words.drop(while: prefixes.contains)
  guard let verb = direct.first, ["создай", "создайте", "добавь", "добавьте", "create", "add"].contains(verb) else { return false }
  let object = direct.dropFirst().drop(while: { ["a", "an", "the", "new", "новый", "новые", "один", "one"].contains($0) }).first
  return object.map(aiQuestWord) == true
}

// Invalid classification cannot authorize a mutation. For a known information
// request the main model may still answer, with no tool in its request.
#if ASCEND_LEGACY_ROUTING_TESTS
// Historical router fixtures only. Not part of the shipped planner policy.
func aiRoutingFailureFallback(_ local: AIIntent) -> AIIntent? {
  switch local {
  case .read(.profile): return .read(.profile)
  case .read: return .read(nil)
  case .capabilities, .outOfScope: return local
  case .write, .ambiguous: return nil
  }
}

// A failed semantic classification never grants a mutation. For a clear
// in-app question that the heuristic did not classify, allow read-only
// reasoning; for other unknown requests give a clarification instead of an
// opaque classifier error. Explicit write failures still fail closed.
func aiRecoverRoutingFailure(_ local: AIIntent, prompt: String, history: [AIMessage]) -> AIIntent? {
  if let fallback = aiRoutingFailureFallback(local) { return fallback }
  guard local == .ambiguous else { return nil }
  let words = aiWords(prompt), tokens = Set(words)
  let informational = ["какая", "какой", "какие", "сколько", "напомни", "напомните", "почему", "what", "which", "how", "why", "remind"].contains(words.first ?? "")
  let mutation = !tokens.isDisjoint(with: ["удали", "убери", "создай", "добавь", "измени", "увеличь", "уменьши", "сделай", "delete", "remove", "create", "add", "change", "set", "update"])
  let inApp = words.contains { aiQuestWord($0) || aiSkillWord($0) || ["глав", "chapter", "повторен", "сесси", "session", "обучен"].contains(where: $0.hasPrefix) }
  let priorApp = history.suffix(12).contains { message in
    message.localOnly != true && (message.questEvent != nil || aiWords(message.content).contains { aiQuestWord($0) || aiSkillWord($0) || $0 == "chapter" })
  }
  return informational && !mutation && (inApp || priorApp) ? .read(nil) : .ambiguous
}

func aiResolveDecisionRoute(_ decision: AISemanticDecision, prompt: String, history: [AIMessage]) -> AIIntent {
  let route = aiResolveSemanticRoute(decision.label, prompt: prompt, history: history)
  if aiExplicitCreateRequest(prompt, history: history) {
    if case .read = route { return .write(.create) }
    if case .write(let permissions) = route, permissions != .create { return .ambiguous }
  }
  // If the local reading is informational and the remote classifier attempts
  // a mutation forbidden by explicit read-only language, keep tools disabled
  // rather than forcing the user through an unrelated clarification.
  if route == .ambiguous, case .read = aiClassify(prompt, history: history) {
    let words = aiWords(prompt)
    let readOnly = [["только", "объясни"], ["только", "покажи"], ["only", "explain"], ["only", "show"],
      ["ничего", "не", "изменяй"], ["ничего", "не", "меняй"], ["read", "only"], ["do", "not", "change", "anything"]]
    if readOnly.contains(where: { phrase in words.indices.contains { words[$0...].starts(with: phrase) } }) {
      return .read(nil)
    }
  }
  return route
}

#endif

// A clear creation request with no plan must end in a real clarification,
// not a misleading statement that the authorized tool cannot be used.
func aiCreateResponseNeedsRepair(_ text: String, prompt: String, history: [AIMessage], permissions: AIQuestPermissions) -> Bool {
  permissions == .create && aiExplicitCreateRequest(prompt, history: history) &&
    !text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
}

#if ASCEND_LEGACY_ROUTING_TESTS
// Historical router fixtures only. Not part of the shipped planner policy.
func aiResolveSemanticRoute(_ label: String, prompt: String, history: [AIMessage]) -> AIIntent {
  let local = aiClassify(prompt, history: history)
  if local == .outOfScope || local == .capabilities(.skillChanges) || aiHistoricalPlanQuestion(prompt) { return local }
  let normalized = label.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
  switch normalized {
  case "READ": return .read(nil)
  case "PROFILE": return .read(.profile)
  case "CAPABILITIES": return .capabilities(.overview)
  case "SKILL_LIMIT": return .capabilities(.skillChanges)
  case "OUT_OF_SCOPE": return .outOfScope
  case "WRITE_CREATE", "WRITE_UPDATE", "WRITE_DELETE", "WRITE_CREATE_UPDATE", "WRITE_CREATE_DELETE", "WRITE_UPDATE_DELETE", "WRITE_CREATE_UPDATE_DELETE":
    var result: AIQuestPermissions = []
    if normalized.contains("CREATE") { result.insert(.create) }
    if normalized.contains("UPDATE") { result.insert(.update) }
    if normalized.contains("DELETE") { result.insert(.delete) }
    // Never override a concrete local read/capability or a clear read-only
    // request. This is intentionally narrower than guessing every verb.
    if !aiNeedsSemanticRouting(local, prompt: prompt) { return .ambiguous }
    let words = aiWords(prompt)
    let readOnlyPhrases = [["ничего", "не", "изменяй"], ["ничего", "не", "меняй"],
      ["do", "not", "change", "anything"], ["read", "only"],
      ["только", "объясни"], ["только", "покажи"], ["only", "explain"], ["only", "show"]]
    if readOnlyPhrases.contains(where: { phrase in words.indices.contains { words[$0...].starts(with: phrase) } }) {
      return .ambiguous
    }
    if words.starts(with: ["что", "будет"]) || words.starts(with: ["what", "if"]) { return .ambiguous }
    // An informational command coupled with a negative mutation clause is
    // not authorization for a different mutation suggested by the classifier.
    if case .read = local,
       !Set(words).isDisjoint(with: ["не", "not", "never", "dont", "without", "без"]),
       !Set(words).isDisjoint(with: ["покажи", "покажите", "перечисли", "объясни", "расскажи", "show", "list", "explain", "display"]) {
      return .ambiguous
    }

    // A bare creation/deletion command has an unambiguous bounded operation.
    // Do not widen these particular clear requests on a classifier mistake.
    if aiGenericQuestCreation(prompt), result != .create { return .ambiguous }
    let directDelete = [["delete", "all", "quests"], ["delete", "all", "my", "quests"], ["удали", "все", "квесты"], ["удалите", "все", "квесты"]]
    if directDelete.contains(words), result != .delete { return .ambiguous }
    var forbidden: AIQuestPermissions = []
    for i in words.indices where ["не", "not", "never", "dont", "без", "without"].contains(words[i]) ||
      (words[i] == "t" && i > 0 && words[i-1] == "don") {
      guard i + 1 < words.count else { continue }
      let verb = words[i+1]
      // A restriction on the remaining fields/objects is not a prohibition
      // of the requested operation on its selected target.
      let nearby = words[max(0, i-2)..<min(words.count, i+4)]
      if nearby.contains(where: { value in
        ["остальн", "друг", "проч", "remaining", "other", "rest"].contains(where: value.hasPrefix) || value == "else"
      }) { continue }
      if ["удал", "убер", "архив", "очист", "delete", "remove", "archive"].contains(where: verb.hasPrefix) { forbidden.insert(.delete) }
      if ["созда", "добав", "create", "add"].contains(where: verb.hasPrefix) { forbidden.insert(.create) }
      if ["измен", "меня", "обнов", "переимен", "редактир", "увелич", "уменьш", "change", "edit", "update", "modify"].contains(where: verb.hasPrefix) { forbidden.insert(.update) }
    }
    // An explicit positive operation can coexist with a restriction on other
    // objects of the same kind ("edit A, do not edit the others"). Target
    // scope validation and confirmation enforce the object boundaries.
    if case .write(let positive) = local { forbidden.subtract(positive) }
    guard forbidden.isDisjoint(with: result) else { return .ambiguous }
    return .write(result)
  default: return .ambiguous
  }
}

// The classifier identifies the target set separately from plan generation.
// A planner must not silently omit a bulk target or add unrelated mutations.
struct AIQuestScope: Decodable, Equatable, Sendable {
  let kind: String
  let skill_id: String?
  let ids: [String]?

  var validShape: Bool {
    switch kind {
    case "all", "planner": return skill_id == nil && ids == nil
    case "skill": return skill_id.map { !$0.isEmpty } == true && ids == nil
    case "ids": return skill_id == nil && ids.map { (1...500).contains($0.count) && Set($0).count == $0.count && $0.allSatisfy { !$0.isEmpty } } == true
    default: return false
    }
  }

  func targets(in state: GameState) throws -> Set<String>? {
    let known = Set(state.quests.map(\.id))
    switch kind {
    case "all":
      guard skill_id == nil, ids == nil else { throw AIProblem("Invalid AI response.") }
      return known
    case "skill":
      guard let skill_id, ids == nil, state.skills.contains(where: { $0.id == skill_id }) else { throw AIProblem("Invalid AI response.") }
      return Set(state.quests.filter { $0.skill_id == skill_id }.map(\.id))
    case "ids":
      guard skill_id == nil, let ids, (1...500).contains(ids.count), Set(ids).count == ids.count, Set(ids).isSubset(of: known) else { throw AIProblem("Invalid AI response.") }
      return Set(ids)
    case "planner":
      guard skill_id == nil, ids == nil else { throw AIProblem("Invalid AI response.") }
      return nil
    default: throw AIProblem("Invalid AI response.")
    }
  }
}

// Public Responses API structured-output contract. Optional fields are
// represented as required nullable properties to satisfy strict JSON Schema.
func aiRoutingResponseFormat() -> [String: Any] {
  let labels = ["READ", "PROFILE", "CAPABILITIES", "SKILL_LIMIT", "OUT_OF_SCOPE", "AMBIGUOUS", "WRITE_CREATE", "WRITE_UPDATE", "WRITE_DELETE", "WRITE_CREATE_UPDATE", "WRITE_CREATE_DELETE", "WRITE_UPDATE_DELETE", "WRITE_CREATE_UPDATE_DELETE"]
  let nullableString: [String: Any] = ["type": ["string", "null"]]
  func object(_ properties: [String: Any]) -> [String: Any] {
    ["type": "object", "properties": properties, "required": properties.keys.sorted(), "additionalProperties": false]
  }
  let scope: [String: Any] = ["anyOf": [object([
    "kind": ["type": "string", "enum": ["all", "skill", "ids", "planner"]],
    "skill_id": nullableString,
    "ids": ["type": ["array", "null"], "items": ["type": "string"]]
  ]), ["type": "null"]]]
  return ["type": "json_schema", "name": "ascend_intent", "strict": true,
    "schema": object(["label": ["type": "string", "enum": labels], "updates": scope, "deletes": scope,
      "dialogue_hint": nullableString, "dialogue_memory": nullableString, "clarification": nullableString])]
}

struct AISemanticDecision: Decodable, Equatable, Sendable {
  let label: String
  let updates: AIQuestScope?
  let deletes: AIQuestScope?
  // Historical reference/constraint hints, never authorization or current state.
  let dialogue_hint: String?
  let dialogue_memory: String?
  let clarification: String?

  static func decode(_ text: String) throws -> Self {
    var clean = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\r\n", with: "\n")
    // Accept a single fenced JSON object, not surrounding prose.
    if clean.hasPrefix("```json\n"), clean.hasSuffix("\n```") { clean = String(clean.dropFirst(8).dropLast(4)) }
    else if clean.hasPrefix("```\n"), clean.hasSuffix("\n```") { clean = String(clean.dropFirst(4).dropLast(4)) }
    guard clean.utf8.count <= 40_000,
          let result = try? JSONDecoder().decode(Self.self, from: Data(clean.utf8)),
          ["READ", "PROFILE", "CAPABILITIES", "SKILL_LIMIT", "OUT_OF_SCOPE", "AMBIGUOUS", "WRITE_CREATE", "WRITE_UPDATE", "WRITE_DELETE", "WRITE_CREATE_UPDATE", "WRITE_CREATE_DELETE", "WRITE_UPDATE_DELETE", "WRITE_CREATE_UPDATE_DELETE"].contains(result.label),
          (result.dialogue_hint?.utf8.count ?? 0) <= 2_000,
          (result.dialogue_memory?.utf8.count ?? 0) <= 4_000,
          (result.clarification?.utf8.count ?? 0) <= 1_000,
          (result.updates != nil) == result.label.contains("UPDATE"),
          (result.deletes != nil) == result.label.contains("DELETE"),
          [result.updates, result.deletes].compactMap({ $0 }).allSatisfy(\.validShape) else {
      throw AIProblem("Could not understand the request. No changes were made.", diagnostic: "INTENT_DECISION")
    }
    return result
  }

  func scope(in state: GameState, prompt: String, permissions: AIQuestPermissions) throws -> AIResolvedQuestScope {
    var updateIDs = try updates?.targets(in: state)
    var deleteIDs = try deletes?.targets(in: state)
    // Independently verify clearly named exhaustive targets. Never widen a
    // classifier's explicit selected subset; reject disagreement instead.
    if let explicit = aiExplicitWholeQuestSet(prompt, state: state) {
      if permissions == .update {
        if let updateIDs, updateIDs != explicit { throw AIProblem("The plan does not cover the requested quest set.") }
        updateIDs = explicit
      }
      if permissions == .delete {
        if let deleteIDs, deleteIDs != explicit { throw AIProblem("The plan does not cover the requested quest set.") }
        deleteIDs = explicit
      }
    }
    return AIResolvedQuestScope(updateIDs: updateIDs, deleteIDs: deleteIDs)
  }
}

#endif

struct AIResolvedQuestScope: Sendable {
  let updateIDs: Set<String>?
  let deleteIDs: Set<String>?

  func validate(_ batch: AIQuestBatch, permissions: AIQuestPermissions, graph: [String: [String]]) throws {
    guard permissions.permits(batch, graph: graph) else { throw AIProblem("The plan contains changes outside the requested quest set.") }
    let actualDeletes = Set(batch.deletes)
    if let deleteIDs, actualDeletes != deleteIDs { throw AIProblem("The plan does not cover the requested quest set.") }
    if let updateIDs {
      let actual = Set(batch.updates.map(\.id))
      guard updateIDs.isSubset(of: actual) else { throw AIProblem("The plan does not cover the requested quest set.") }
      let extra = batch.updates.filter { !updateIDs.contains($0.id) }
      if !extra.isEmpty {
        let repair = AIQuestBatch(creates: [], updates: extra, deletes: batch.deletes)
        guard AIQuestPermissions.delete.permits(repair, graph: graph) else { throw AIProblem("The plan contains changes outside the requested quest set.") }
      }
    }
    // A mixed request must not quietly turn into a different, smaller action.
    // If an operation is unnecessary, the model can explain it instead of
    // presenting a partial transaction for confirmation.
    if permissions.contains(.create) && batch.creates.isEmpty ||
      permissions.contains(.update) && batch.updates.isEmpty ||
      permissions.contains(.delete) && batch.deletes.isEmpty {
      throw AIProblem("The plan does not cover all requested operations.")
    }
  }
}

func aiExplicitWholeQuestSet(_ prompt: String, state: GameState) -> Set<String>? {
  let words = aiWords(prompt)
  let exact = [["delete", "all", "quests"], ["delete", "all", "my", "quests"], ["удали", "все", "квесты"], ["удалите", "все", "квесты"]]
  if exact.contains(words) { return Set(state.quests.map(\.id)) }
  // Only verify a syntactically explicit whole-skill object with no subset
  // qualifiers. Other natural-language targeting belongs to the semantic
  // router, never a guess based on a skill mentioned somewhere in the text.
  let qualifiers = ["except", "excluding", "only", "first", "last", "remaining", "active", "completed", "review", "reviews", "old", "new", "with", "whose", "that",
                    "кроме", "исключая", "только", "остальные", "оставшиеся", "активные", "завершенные", "старые", "новые", "первые", "последние", "которые", "связанные"]
  guard Set(words).isDisjoint(with: qualifiers), !words.contains(where: { $0.hasPrefix("повторен") }) else { return nil }
  let prefixes: [[String]] = [["все", "квесты"], ["всех", "квестов"], ["все", "квесты", "по"],
    ["всех", "квестов", "по"], ["все", "квесты", "навыка"], ["all", "quests", "for"], ["all", "quests", "in"]]
  var matches: [Skill] = []
  for skill in state.skills {
    let title = aiWords(skill.title)
    if title.isEmpty { continue }
    var patterns: [[String]] = prefixes.map { $0 + title }
    var english = ["all"]
    english.append(contentsOf: title)
    english.append("quests")
    patterns.append(english)
    var found = false
    for pattern in patterns {
      if words.indices.contains(where: { words[$0...].starts(with: pattern) }) { found = true; break }
    }
    if found { matches.append(skill) }
  }
  guard matches.count == 1, let skill = matches.first else { return nil }
  return Set(state.quests.filter { $0.skill_id == skill.id }.map(\.id))
}
