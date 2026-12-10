import Foundation

/// What the user was looking at when they sent the message. Keep UI order
/// separate from retrieval order and keep display references separate from edit scope.
struct AIWorkspaceViewContext: Encodable, Sendable {
  let page: String
  let treeSkillID: String?
  let detailQuestID: String?
  let timerQuestID: String?
  let practiceQuestIDs: [String]?
  let practiceCount: Int?
  let activeQuestID: String?
  let elapsedSeconds: Int?
  let counting: Bool?

  init(page: Page?, treeSkillID: String?, detailQuestID: String?, state: GameState, summary: Summary?) {
    self.page = (page ?? .dashboard).rawValue
    self.treeSkillID = page == .skillTree ? treeSkillID : nil
    self.detailQuestID = detailQuestID
    let practice = summary.map { DashboardPractice(state: state, summary: $0) }
    timerQuestID = state.active?.quest_id ?? practice?.timerQuest?.id
    practiceQuestIDs = practice.map { $0.ordered.prefix(20).map(\.id) }
    practiceCount = practice?.ordered.count
    activeQuestID = state.active?.quest_id
    elapsedSeconds = state.active?.elapsed_seconds
    counting = state.active?.isCounting
  }

  var focalQuestIDs: Set<String> { Set([detailQuestID, timerQuestID].compactMap { $0 }) }

  func modelInput() throws -> [String: String] {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(["ascend_view_context": self])
    return ["role": "user", "content": String(decoding: data, as: UTF8.self)]
  }
}

struct AIContext: Sendable {
  let data: String
  let skillIDs: Set<String>
  let questIDs: Set<String>

  static func snapshot(state: GameState, summary: Summary?, prompt: String, bulk: Bool,
                       profile: Bool = false, focusSkill: String? = nil, referencedQuests: Set<String> = [],
                       dialogue: [[String: String]] = [], complete: Bool = false,
                       requiredScope: AIResolvedQuestScope? = nil, questFilter: Set<String>? = nil,
                       compactUntouched: Bool = false, includeProfileStats: Bool = false,
                       economical: Bool = false, visibleQuestIDs: Set<String> = []) throws -> Self {
    let words = Set(aiWords(prompt))
    let topic = dialogue.filter { $0["role"] == "user" }.suffix(3).flatMap { aiWords($0["content"] ?? "") }
    let topicWords = Set(topic)
    func relevance(_ title: String) -> Int {
      let titleWords = Set(aiWords(title))
      return titleWords.intersection(words).count * 4 + titleWords.intersection(topicWords).count
    }
    let eligibleSkills = state.skills.filter { complete || focusSkill == nil || $0.id == focusSkill }
    let scoredSkills: [(Int, Skill)] = eligibleSkills.map { (relevance($0.title), $0) }
    let skills = scoredSkills.sorted { a, b in
      if a.0 == b.0 { return a.1.id < b.1.id }
      return a.0 > b.0
    }.map { $0.1 }
    let skillScores = Dictionary(uniqueKeysWithValues: skills.map { ($0.id, relevance($0.title)) })
    let fulfilled = profile || includeProfileStats ? state.fulfilledQuestIDs : []
    let open = profile || includeProfileStats ? state.quests.filter { !$0.closed && !fulfilled.contains($0.id) } : []
    let active = open.filter { $0.status == "Active" || $0.id == state.active?.quest_id }
    let proposed = Set(summary?.proposed ?? [])
    let priorities = open.filter { $0.status != "Paused" }.sorted {
      if proposed.contains($0.id) != proposed.contains($1.id) { return proposed.contains($0.id) }
      return $0.priority > $1.priority
    }.prefix(8)
    let quests: [Quest]
    if profile {
      var seen = Set<String>()
      let completed = state.quests.filter { fulfilled.contains($0.id) }
      quests = (Array(active.prefix(8)) + Array(completed.suffix(8).reversed()) + Array(priorities) + open)
        .filter { seen.insert($0.id).inserted }
    } else {
      let eligibleQuests = state.quests.filter { (questFilter?.contains($0.id) ?? true) && (complete || focusSkill == nil || $0.skill_id == focusSkill) }
      let scoredQuests: [(Int, Quest)] = eligibleQuests.map { quest in
        let score = relevance(quest.title) * 2 + skillScores[quest.skill_id, default: 0]
        let target = requiredScope?.updateIDs?.contains(quest.id) == true || requiredScope?.deleteIDs?.contains(quest.id) == true
        return (score * 2 + (target ? 4_000 : 0) + (referencedQuests.contains(quest.id) ? 2_000 : 0) +
          (visibleQuestIDs.contains(quest.id) ? 1 : 0), quest)
      }
      quests = scoredQuests.sorted { a, b in
        if a.0 == b.0 { return a.1.id < b.1.id }
        return a.0 > b.0
      }.map { $0.1 }
    }
    let protected = profile ? [] : protectedQuests(state)
    // Read-only graph facts must be computed from the full state, even when
    // a presentation snapshot has to omit records for its byte budget.
    var dependentCounts: [String: Int] = [:]
    if !bulk && (!compactUntouched || economical) {
      for quest in state.quests {
        for id in Set(quest.dependencies) { dependentCounts[id, default: 0] += 1 }
      }
    }

    var snapshot: [String: Any] = ["daily_minutes": state.settings.daily_minutes,
      "quests_total": state.quests.count, "skills_total": state.skills.count]
    if let summary { snapshot["today"] = summary.today }
    // These are exact aggregates from current records, never model estimates.
    let bySkill = Dictionary(grouping: state.quests.filter { $0.status != "Cancelled" && $0.status != "Missed" }, by: \.skill_id)
    let totals = skills.prefix(complete ? 500 : 16).map { skill -> [String: Any] in
      let rows = bySkill[skill.id] ?? []
      let total = planTotals(rows)
      return ["skill_id": skill.id, "title": aiBoundedText(skill.title, bytes: 160),
              "quests_total": total.quests, "planned_sessions_total": total.sessions,
              "planned_minutes_total": total.minutes]
    }
    if !bulk {
      snapshot["skill_plan_totals"] = totals
      let total = planTotals(state.quests)
      snapshot["profile_plan_totals"] = ["quests_total": total.quests, "planned_sessions_total": total.sessions, "planned_minutes_total": total.minutes]
    }
    if let updateIDs = requiredScope?.updateIDs {
      if updateIDs.count == state.quests.count { snapshot["required_update_all"] = true }
      else { snapshot["required_update_ids"] = updateIDs.sorted() }
    }
    if let deleteIDs = requiredScope?.deleteIDs {
      if deleteIDs.count == state.quests.count { snapshot["required_delete_all"] = true }
      else { snapshot["required_delete_ids"] = deleteIDs.sorted() }
    }
    if let focusSkill { snapshot["suggested_skill_id"] = focusSkill }
    if !referencedQuests.isEmpty {
      let recent = quests.filter { referencedQuests.contains($0.id) }
      snapshot["recent_quest_reference_ids"] = recent.prefix(100).map(\.id)
      snapshot["recent_quest_references_total"] = recent.count
    }
    if profile || includeProfileStats {
      snapshot["xp"] = Double(state.character_xp_milli) / 1_000
      snapshot["quests_open"] = open.count
      snapshot["quests_active"] = active.count
      snapshot["quests_completed"] = fulfilled.count
      snapshot["priority_quest_ids"] = priorities.map(\.id)
      snapshot["sessions_total"] = state.sessions.count
      snapshot["practice_minutes_total"] = state.sessions.reduce(0.0) { $0 + Double($1.seconds) / 60 }
      snapshot["practice_days_total"] = Set(state.sessions.map(\.day)).count
      if let summary {
        snapshot["level"] = summary.level
        snapshot["level_xp"] = summary.level_xp
        snapshot["next_level_xp"] = summary.next_xp
        snapshot["discipline"] = summary.discipline.map { $0 as Any } ?? NSNull()
        snapshot["discipline_preliminary"] = summary.preliminary
        snapshot["recent_practice"] = summary.history.sorted { $0.day < $1.day }.suffix(7).map {
          ["day": $0.day, "minutes": $0.minutes, "xp": $0.xp] as [String: Any]
        }
      }
    }

    // Bound serialized bytes, not character counts. For explicit bulk removal give
    // priority to identifiers and prerequisite edges over descriptions.
    var remaining = (complete ? 60_000 : bulk ? 66_000 : 19_000) - (try JSONSerialization.data(withJSONObject: snapshot).count)
    func bounded<T>(_ items: [T], record: (T) -> [String: Any]) throws -> ([[String: Any]], Set<String>) {
      var rows: [[String: Any]] = []
      var ids = Set<String>()
      for item in items {
        let row = record(item)
        let bytes = try JSONSerialization.data(withJSONObject: row).count + 1
        guard remaining >= bytes else { break }
        rows.append(row)
        if let id = row["id"] as? String { ids.insert(id) }
        remaining -= bytes
      }
      return (rows, ids)
    }
    let (skillRows, skillIDs) = try bounded(Array(skills.prefix(complete ? 500 : bulk ? 25 : 16))) { skill in
      var row: [String: Any] = ["id": skill.id, "title": aiBoundedText(skill.title, bytes: 160),
        "mastery": skill.mastery, "domain": skill.domain]
      if profile || includeProfileStats { row["xp"] = Double(skill.xp_milli) / 1_000 }
      if !profile { row["prerequisites"] = Array(skill.prerequisites.prefix(12)) }
      return row
    }
    let candidateQuests = Array(quests.prefix(complete || bulk ? 500 : max(24, min(referencedQuests.count, 100))))
    let detailHints = Set(candidateQuests.prefix(12).map(\.id))
    let detailedSkills = Set(focusSkill.map { [$0] } ?? [])
    let current = aiWords(prompt)
    let directQuestMatches = economical ? Set(candidateQuests.filter { quest in
      let title = aiWords(quest.title)
      return !title.isEmpty && current.indices.contains { current[$0...].starts(with: title) }
    }.map(\.id)) : []
    let (questRows, questIDs) = try bounded(candidateQuests) { quest in
      if profile {
        return ["id": quest.id, "title": aiBoundedText(quest.title, bytes: 160), "skill_id": quest.skill_id,
          "status": quest.status, "fulfilled": fulfilled.contains(quest.id), "priority": quest.priority,
          "deadline": quest.deadline ?? ""]
      }
      var row: [String: Any] = ["id": quest.id, "title": complete && !bulk ? quest.title : aiBoundedText(quest.title, bytes: bulk ? 75 : 200),
        "status": quest.status, "skill_id": quest.skill_id, "dependencies": quest.dependencies,
        "has_history": protected.contains(quest.id), "active_session": state.active?.quest_id == quest.id]
      if !bulk { row["kind"] = quest.kind }
      if !bulk && (!compactUntouched || economical) { row["dependent_count"] = dependentCounts[quest.id, default: 0] }
      if economical && !bulk {
        // Keep exact graph and schedule facts even for compact records.
        row["minutes_per_session"] = quest.estimate_minutes
        row["planned_sessions"] = quest.sessionTarget
        row["planned_minutes_total"] = Int64(quest.estimate_minutes) * Int64(quest.sessionTarget)
        row["priority"] = quest.priority
        row["difficulty"] = quest.difficulty
        row["deadline"] = quest.deadline ?? ""
        row["bonus_milli"] = quest.bonus_milli
      }
      let detailed = !compactUntouched || visibleQuestIDs.contains(quest.id) || requiredScope?.updateIDs?.contains(quest.id) == true || referencedQuests.contains(quest.id) ||
        (economical ? detailedSkills.contains(quest.skill_id) || directQuestMatches.contains(quest.id) : detailHints.contains(quest.id))
      if !bulk && detailed {
        row["skill_id"] = quest.skill_id
        row["outcome"] = complete ? quest.outcome : aiBoundedText(quest.outcome, bytes: 400)
        if !complete && quest.outcome.utf8.count > 400 { row["outcome_shortened"] = true }
        row["minutes_per_session"] = quest.estimate_minutes
        row["planned_sessions"] = quest.sessionTarget
        row["planned_minutes_total"] = Int64(quest.estimate_minutes) * Int64(quest.sessionTarget)
        row["difficulty"] = quest.difficulty
        row["priority"] = quest.priority
        row["bonus_milli"] = quest.bonus_milli
        row["deadline"] = quest.deadline ?? ""
        row["steps"] = quest.questSteps.prefix(24).map { ["title": complete ? $0.title : aiBoundedText($0.title, bytes: 220), "done": $0.done] }
      } else if compactUntouched { row["details_omitted"] = true }

      return row
    }
    var finalQuestIDs = questIDs
    snapshot["skills"] = skillRows
    if bulk && questIDs.count != candidateQuests.count {
      let columns = ["id", "title", "skill_index", "status", "dependencies", "has_history", "active_session", "required_delete"]
      let skillIndices: [String: Int] = Dictionary(uniqueKeysWithValues: skillRows.enumerated().compactMap { index, row in (row["id"] as? String).map { ($0, index) } })
      // A filtered 499/500 deletion must not repeat all target UUIDs twice.
      if requiredScope?.deleteIDs != nil {
        snapshot.removeValue(forKey: "required_delete_ids")
        snapshot["required_delete_scope_in_rows"] = true
      }
      var budget = (complete ? 60_000 : 66_000) - (try JSONSerialization.data(withJSONObject: snapshot).count) - 300
      var rows: [[Any]] = []
      finalQuestIDs = []
      for quest in candidateQuests {
        guard let skillIndex = skillIndices[quest.skill_id] else { continue }
        let row: [Any] = [quest.id, aiBoundedText(quest.title, bytes: 120), skillIndex, quest.status,
                          quest.dependencies, protected.contains(quest.id) ? 1 : 0, state.active?.quest_id == quest.id ? 1 : 0,
                          requiredScope?.deleteIDs?.contains(quest.id) == true ? 1 : 0]
        budget -= try JSONSerialization.data(withJSONObject: row).count + 1
        if budget < 0 { break }
        rows.append(row); finalQuestIDs.insert(quest.id)
      }
      snapshot["quest_columns"] = columns
      snapshot["quest_rows"] = rows
    } else { snapshot["quests"] = questRows }
    snapshot["quest_list_complete"] = finalQuestIDs.count == state.quests.count
    snapshot["skills_list_complete"] = skillIDs.count == state.skills.count
    snapshot["quests_in_snapshot"] = finalQuestIDs.count
    snapshot["skills_in_snapshot"] = skillIDs.count
    let data = try JSONSerialization.data(withJSONObject: ["ascend_app_data": snapshot], options: [.sortedKeys])
    return Self(data: String(decoding: data, as: UTF8.self), skillIDs: skillIDs, questIDs: finalQuestIDs)
  }

  // Use a full snapshot for ordinary dialogue, not a hard-coded 24-quest
  // sample. If a write cannot fit, use a complete exact target subgraph only
  // when the semantic decision resolved all existing-quest targets.
  static func requestSnapshot(state: GameState, summary: Summary?, prompt: String,
                              permissions: AIQuestPermissions?, profile: Bool, focusSkill: String?,
                              referencedQuests: Set<String>, dialogue: [[String: String]],
                              requiredScope: AIResolvedQuestScope?) throws -> Self {
    let bulk = permissions == .delete
    let compactUntouched = permissions != nil &&
      (permissions?.contains(.update) != true || requiredScope?.updateIDs != nil) && !bulk
    let first = try snapshot(state: state, summary: summary, prompt: prompt, bulk: bulk,
      profile: profile, focusSkill: focusSkill, referencedQuests: referencedQuests,
      dialogue: dialogue, complete: true, requiredScope: requiredScope, compactUntouched: compactUntouched)
    guard let permissions else { return first }
    guard first.skillIDs.count == state.skills.count else {
      throw AIProblem("Too many quests for a complete bulk plan. Specify a smaller set.")
    }
    if first.questIDs.count == state.quests.count { return first }
    guard !permissions.contains(.create), let requiredScope,
      !permissions.contains(.update) || requiredScope.updateIDs != nil,
      !permissions.contains(.delete) || requiredScope.deleteIDs != nil else {
      throw AIProblem("Too many quests for a complete bulk plan. Specify a smaller set.")
    }
    let updates = requiredScope.updateIDs ?? []
    let deletes = requiredScope.deleteIDs ?? []
    var required = updates.union(deletes)
    // Any surviving dependent of a deleted quest may need a dependency repair.
    for quest in state.quests where !deletes.isDisjoint(with: quest.dependencies) { required.insert(quest.id) }
    let graph = Dictionary(uniqueKeysWithValues: state.quests.map { ($0.id, $0.dependencies) })
    // Include all nearest surviving predecessors of deleted chains, independent
    // of storage order. Only the exact affected graph is added to the snapshot.
    for id in Array(required) {
      let deps = graph[id] ?? []
      required.formUnion(deps)
      required.formUnion(try aiExpandRemovedPrerequisites(deps, graph: graph, removed: deletes))
    }
    let subset = try snapshot(state: state, summary: summary, prompt: prompt, bulk: bulk,
      profile: false, focusSkill: focusSkill, referencedQuests: referencedQuests,
      dialogue: dialogue, complete: true, requiredScope: requiredScope, questFilter: required, compactUntouched: compactUntouched)
    guard required.isSubset(of: subset.questIDs), subset.skillIDs.count == state.skills.count else {
      throw AIProblem("Too many quests for a complete bulk plan. Specify a smaller set.")
    }
    return subset
  }

  // Large tree planning needs exact IDs, dependencies and scheduling facts,
  // not every old exercise description. Use a columnar representation without
  // repeating JSON keys or long skill IDs. Never pretend a truncated graph is full.
  static func compactTreeSnapshot(state: GameState, summary: Summary?, focusSkill: String?) throws -> Self {
    let skills = state.skills.sorted { $0.id < $1.id }
    let skillIndices = Dictionary(uniqueKeysWithValues: skills.enumerated().map { ($0.element.id, $0.offset) })
    let skillRows: [[String: Any]] = skills.map { skill in
      ["id": skill.id, "title": skill.title, "domain": skill.domain,
       "mastery": skill.mastery, "prerequisites": skill.prerequisites]
    }
    let protected = protectedQuests(state)
    var dependentCounts: [String: Int] = [:]
    for q in state.quests { for dep in Set(q.dependencies) { dependentCounts[dep, default: 0] += 1 } }
    let included = Dictionary(grouping: state.quests, by: \.skill_id)
    let totals: [[String: Any]] = skills.map { skill in
      let total = planTotals(included[skill.id] ?? [])
      return ["skill_id": skill.id, "title": skill.title, "quests_total": total.quests,
              "planned_sessions_total": total.sessions, "planned_minutes_total": total.minutes]
    }
    let total = planTotals(state.quests)
    let columns = ["id", "title", "skill_index", "status", "dependencies", "has_history", "active_session", "dependent_count", "minutes_per_session", "planned_sessions", "priority", "difficulty", "kind", "deadline", "bonus_milli"]
    var snapshot: [String: Any] = ["skills": skillRows, "skills_total": skills.count,
      "skills_in_snapshot": skills.count, "skills_list_complete": true,
      "quest_columns": columns, "quest_details_omitted": true, "quests_total": state.quests.count,
      "daily_minutes": state.settings.daily_minutes, "skill_plan_totals": totals,
      "profile_plan_totals": ["quests_total": total.quests, "planned_sessions_total": total.sessions, "planned_minutes_total": total.minutes] as [String: Any]]
    if let focusSkill { snapshot["suggested_skill_id"] = focusSkill }
    if let summary { snapshot["today"] = summary.today }
    var remaining = 74_000 - (try JSONSerialization.data(withJSONObject: snapshot).count)
    var rows: [[Any]] = []
    var ids = Set<String>()
    for q in state.quests.sorted(by: { $0.id < $1.id }) {
      guard let skillIndex = skillIndices[q.skill_id] else { throw AIProblem("Invalid large-plan outline.") }
      let row: [Any] = [q.id, q.title, skillIndex, q.status, q.dependencies,
                        protected.contains(q.id), state.active?.quest_id == q.id, dependentCounts[q.id, default: 0],
                        q.estimate_minutes, q.sessionTarget, q.priority, q.difficulty, q.kind, q.deadline ?? "", q.bonus_milli]
      remaining -= try JSONSerialization.data(withJSONObject: row).count + 1
      guard remaining >= 0 else { throw AIProblem("Too many quests for a complete bulk plan. Specify a smaller set.") }
      rows.append(row); ids.insert(q.id)
    }
    snapshot["quest_rows"] = rows
    snapshot["quest_list_complete"] = true
    snapshot["quests_in_snapshot"] = ids.count
    let data = try JSONSerialization.data(withJSONObject: ["ascend_app_data": snapshot], options: [.sortedKeys, .withoutEscapingSlashes])
    return Self(data: String(decoding: data, as: UTF8.self), skillIDs: Set(skills.map(\.id)), questIDs: ids)
  }

  // Detailing one existing quest cannot change its graph. Include its immediate
  // neighbours and exact selected quest fields instead of sending the database.
  static func detailSnapshot(state: GameState, summary: Summary?, prompt: String, quest: Quest,
                             dialogue: [[String: String]]) throws -> Self {
    var ids = Set(quest.dependencies + [quest.id])
    ids.formUnion(state.quests.filter { $0.dependencies.contains(quest.id) }.map(\.id))
    let result = try snapshot(state: state, summary: summary, prompt: prompt, bulk: false,
      referencedQuests: [quest.id], dialogue: dialogue, complete: true, questFilter: ids,
      compactUntouched: true, economical: true)
    guard result.questIDs.contains(quest.id), result.skillIDs.contains(quest.skill_id) else {
      throw AIProblem("ASCEND profile data is unavailable. Try again after the profile loads.")
    }
    return result
  }

  // The planner needs the entire graph, even for mixed create/edit/delete
  // requests. Prefer complete records; if details exceed the request budget,
  // retain a compact graph and explicitly mark omitted details in the snapshot.
  static func plannerSnapshot(state: GameState, summary: Summary?, prompt: String,
                              focusSkill: String?, referencedQuests: Set<String>,
                              dialogue: [[String: String]], economical: Bool = false,
                              visibleQuestIDs: Set<String> = []) throws -> Self {
    // Only narrow details when a single skill is known from the user's text
    // or a resolved reference. All existing nodes and edges remain available.
    if economical, focusSkill != nil {
      let scoped = try snapshot(state: state, summary: summary, prompt: prompt, bulk: false,
        focusSkill: focusSkill, referencedQuests: referencedQuests, dialogue: dialogue, complete: true,
        compactUntouched: true, includeProfileStats: true, economical: true, visibleQuestIDs: visibleQuestIDs)
      if scoped.questIDs.count == state.quests.count && scoped.skillIDs.count == state.skills.count { return scoped }
    }
    let full = try snapshot(state: state, summary: summary, prompt: prompt, bulk: false,
      profile: false, focusSkill: focusSkill, referencedQuests: referencedQuests,
      dialogue: dialogue, complete: true, requiredScope: nil, compactUntouched: false, includeProfileStats: true, visibleQuestIDs: visibleQuestIDs)
    if full.questIDs.count == state.quests.count && full.skillIDs.count == state.skills.count { return full }
    let compact = try snapshot(state: state, summary: summary, prompt: prompt, bulk: false,
      profile: false, focusSkill: focusSkill, referencedQuests: referencedQuests,
      dialogue: dialogue, complete: true, requiredScope: nil, compactUntouched: true, includeProfileStats: true, visibleQuestIDs: visibleQuestIDs)
    return compact.questIDs.count >= full.questIDs.count ? compact : full
  }

  // Arithmetic is always based on current persisted fields. In ASCEND
  // estimate_minutes means minutes PER SESSION, not total quest duration.
  struct PlanTotals: Equatable {
    let minutes: Int64
    let sessions: Int64
    let quests: Int
  }
  static func planTotals(_ rows: [Quest]) -> PlanTotals {
    let included = rows.filter { $0.status != "Cancelled" && $0.status != "Missed" }
    return PlanTotals(minutes: included.reduce(Int64(0)) { $0 + Int64($1.sessionTarget) * Int64($1.estimate_minutes) },
      sessions: included.reduce(Int64(0)) { $0 + Int64($1.sessionTarget) }, quests: included.count)
  }
  static func explicitlyNamedSkills(_ prompt: String, state: GameState) -> [Skill] {
    let words = aiWords(prompt)
    return state.skills.filter { skill in
      let title = aiWords(skill.title)
      return !title.isEmpty && words.indices.contains { words[$0...].starts(with: title) }
    }
  }
  static func currentPlanRows(_ state: GameState) -> [Quest] {
    state.quests.filter { $0.status != "Cancelled" && $0.status != "Missed" }
  }
  static func planTotalsText(_ totals: PlanTotals, language: AppLanguage) -> String {
    aiLocalized(language, "Current plan: %lld h %lld min, %lld sessions, %d quests.", totals.minutes / 60, totals.minutes % 60, totals.sessions, totals.quests)
  }
  // Resolve the scope of a total-plan question independently of recent writes.
  // A short follow-up inherits the scope of the last total question, not the
  // most recently edited quest or the skill currently displayed in the UI.
  private enum TotalScope { case profile, skill(String) }
  private static func explicitTotalScope(prompt: String, history: [AIMessage], state: GameState) -> TotalScope? {
    let words = aiWords(prompt), tokens = Set(words)
    guard !aiHistoricalPlanQuestion(prompt),
          !tokens.isDisjoint(with: ["сколько", "how"]),
          !tokens.isDisjoint(with: ["времени", "время", "часов", "часа", "time", "hours"]),
          tokens.isDisjoint(with: ["осталось", "оставшееся", "remaining", "left", "если", "if", "изначально", "раньше", "before", "previously", "per", "каждый", "каждого", "каждой", "сессии", "session", "sessions", "кроме", "except", "только", "only", "первые", "последние", "first", "last", "активные", "active", "завершенные", "completed", "удали", "убери", "создай", "добавь", "измени", "увеличь", "уменьши", "delete", "remove", "create", "add", "change", "set", "update"]),
          !words.contains(where: { ["глав", "chapter", "повторен", "review"].contains(where: $0.hasPrefix) }) else { return nil }
    let skillQuery = words.contains { $0.hasPrefix("навык") || $0.hasPrefix("скил") || ["skill", "skills"].contains($0) }
    let whole = !tokens.isDisjoint(with: ["всего", "весь", "вся", "все", "всех", "total", "entire", "whole", "all"])
    let learning = !tokens.isDisjoint(with: ["обучение", "обучения", "learning", "training", "программу", "программы"])
    let questQuery = words.contains { $0.hasPrefix("квест") || $0.hasPrefix("quest") }
    guard whole || learning || skillQuery else { return nil }
    guard !questQuery || whole else { return nil }
    var candidates = explicitlyNamedSkills(prompt, state: state)
    if candidates.isEmpty && skillQuery {
      if let id = dialogueSkill(state: state, history: history) { candidates = state.skills.filter { $0.id == id } }
      if candidates.isEmpty && state.skills.count == 1 { candidates = state.skills }
    }
    if candidates.count > 1 || (skillQuery && candidates.isEmpty) { return nil }
    if let skill = candidates.first { return .skill(skill.id) }
    return .profile
  }
  static func plannedDurationReply(prompt: String, history: [AIMessage], state: GameState) -> String? {
    var scope = explicitTotalScope(prompt: prompt, history: history, state: state)
    if scope == nil {
      // Strict short continuation only. Never infer a total from an arbitrary
      // duration question or an explicit filtered target.
      let words = Set(aiWords(prompt))
      let followUp: Set<String> = ["теперь", "сейчас", "сколько", "времени", "время", "потребуется", "займет", "будет", "нужно", "now", "how", "much", "time", "will", "it", "take", "then", "need", "is", "the"]
      guard !words.isDisjoint(with: ["теперь", "сейчас", "now", "then"]),
            !words.isDisjoint(with: ["сколько", "how"]), !words.isDisjoint(with: ["времени", "время", "time"]),
            words.isSubset(of: followUp) else { return nil }
      for index in history.indices.reversed() where history[index].role == "user" && history[index].localOnly != true {
        if let prior = explicitTotalScope(prompt: history[index].content, history: Array(history[..<index]), state: state) {
          scope = prior; break
        }
      }
    }
    guard let scope else { return nil }
    let language = aiDialogueLanguage(prompt)
    switch scope {
    case .profile: return planTotalsText(planTotals(state.quests), language: language)
    case .skill(let id):
      guard let skill = state.skills.first(where: { $0.id == id }) else { return nil }
      let totals = planTotals(state.quests.filter { $0.skill_id == id })
      return aiLocalized(language, "Current plan for %@: %lld h %lld min, %lld sessions, %d quests.",
        aiPlainMarkdown(skill.title), totals.minutes / 60, totals.minutes % 60, totals.sessions, totals.quests)
    }
  }

  // Only an explicit information request about the whole current list.
  static func sessionDurationsReply(prompt: String, state: GameState) -> String? {
    let words = aiWords(prompt), tokens = Set(words)
    guard ["какая", "какие", "сколько", "what", "how"].contains(words.first ?? ""),
      words.contains(where: { $0.hasPrefix("длительност") || $0 == "duration" || $0 == "long" }),
      words.contains(where: { $0.hasPrefix("сесси") || $0.hasPrefix("session") }),
      words.contains(where: { $0.hasPrefix("квест") || $0.hasPrefix("quest") }),
      !tokens.isDisjoint(with: ["моих", "всех", "my", "all"]),
      tokens.isDisjoint(with: ["изначально", "раньше", "previously", "originally", "если", "if", "кроме", "except", "only", "только", "удали", "создай", "измени", "увеличь", "delete", "create", "change", "set"]) else { return nil }
    let language = aiDialogueLanguage(prompt)
    let skills = explicitlyNamedSkills(prompt, state: state)
    guard skills.count <= 1 else { return nil }
    let rows = currentPlanRows(state).filter { row in skills.first.map { row.skill_id == $0.id } ?? true }
    var lines = rows.prefix(500).map { q in
      "- " + aiLocalized(language, "%@: %d min per session × %d = %lld min total.", aiPlainMarkdown(q.title), q.estimate_minutes, q.sessionTarget, Int64(q.estimate_minutes) * Int64(q.sessionTarget))
    }
    if rows.count > 500 { lines.append(aiLocalized(language, "Other entries: %d.", rows.count - 500)) }
    lines.append(planTotalsText(planTotals(rows), language: language))
    return lines.joined(separator: "\n")
  }

  // A leaf has no surviving dependents, irrespective of its own prerequisites.
  // Count edges across ALL skills, not merely the displayed skill or snapshot.
  static func leafQuestIDs(_ state: GameState) -> Set<String> {
    let prerequisites = Set(state.quests.flatMap(\.dependencies))
    return Set(state.quests.map(\.id)).subtracting(prerequisites)
  }
  static func leafQuestsReply(prompt: String, state: GameState) -> String? {
    let words = aiWords(prompt), tokens = Set(words)
    let graph = words.contains { $0.hasPrefix("зависим") || $0.hasPrefix("dependenc") }
    let removal = words.contains { ["исключ", "удал", "remov", "delet", "exclud"].contains(where: $0.hasPrefix) }
    let question = !tokens.isDisjoint(with: ["какие", "какой", "which", "what"])
    let safe = !tokens.isDisjoint(with: ["без", "without"]) && words.contains { $0.hasPrefix("наруш") || $0.hasPrefix("break") || $0.hasPrefix("disrupt") }
    let forbidden = ["создай", "добавь", "измени", "увеличь", "уменьши", "create", "add", "change", "update", "set"]
    guard graph, removal, question, safe, tokens.isDisjoint(with: forbidden) else { return nil }
    // A positive deletion imperative is not an informational shortcut.
    for (index, word) in words.enumerated() where ["удали", "удалите", "убери", "delete", "remove"].contains(word) {
      if index == 0 || !["не", "not", "never", "could", "can", "to", "which", "i", "we"].contains(words[index-1]) { return nil }
    }
    let language = aiDialogueLanguage(prompt)
    let skills = explicitlyNamedSkills(prompt, state: state)
    guard skills.count <= 1 else { return nil }
    // A bare "which of those" may refer to a subset in the dialogue. Let the
    // model resolve it with the authoritative dependent_count facts instead.
    let explicitCatalog = !tokens.isDisjoint(with: ["мои", "моих", "все", "всех", "my", "all"]) ||
      (question && words.first.map { ["какие", "какой", "which", "what"].contains($0) } == true &&
       words.contains { $0.hasPrefix("квест") || $0.hasPrefix("quest") } &&
       tokens.isDisjoint(with: ["эти", "них", "тех", "those", "these", "them"]))
    guard explicitCatalog || skills.count == 1 else { return nil }
    let leaf = leafQuestIDs(state)
    let protected = protectedQuests(state)
    let rows = currentPlanRows(state).filter { row in leaf.contains(row.id) && state.active?.quest_id != row.id && (skills.first.map { row.skill_id == $0.id } ?? true) }
    var lines = [aiLocalized(language, "Quests with no dependents (including quests that have prerequisites themselves):")]
    for row in rows.prefix(500) {
      let note = protected.contains(row.id) ? " — " + aiLocalized(language, "retained for history if removed") : ""
      lines.append("- " + aiPlainMarkdown(row.title) + note)
    }
    if rows.isEmpty { lines.append(aiLocalized(language, "None.")) }
    if rows.count > 500 { lines.append(aiLocalized(language, "Other entries: %d.", rows.count - 500)) }
    lines.append(aiLocalized(language, "No changes were applied."))
    return lines.joined(separator: "\n")
  }

  // Historical question: answer only what was explicitly requested in a
  // successfully applied creation. Legacy receipts do not record actual fields.
  static func originalChapterDurationReply(prompt: String, history: [AIMessage], state: GameState) -> String? {
    guard aiHistoricalPlanQuestion(prompt), aiWords(prompt).contains(where: { $0.hasPrefix("глав") || $0.hasPrefix("chapter") }) else { return nil }
    let language = aiDialogueLanguage(prompt)
    let named = explicitlyNamedSkills(prompt, state: state)
    guard named.count <= 1 else { return nil }
    let skillID = named.first?.id ?? dialogueSkill(state: state, history: history) ?? (state.skills.count == 1 ? state.skills.first?.id : nil)
    if state.skills.count > 1 && skillID == nil { return nil }
    var request: String?
    for message in history where message.localOnly != true {
      if message.role == "user" { request = message.content; continue }
      guard message.questEvent == .applied, let request, let receipt = message.questReceipt, receipt.created > 0,
            aiWords(request).contains(where: { $0.hasPrefix("глав") || $0.hasPrefix("chapter") }) else { continue }
      if let records = message.createdSchedules, !records.isEmpty {
        let chapters = records.filter { record in
          let words = aiWords(record.title)
          // Do not confuse a review referencing chapters with a chapter itself.
          return (skillID == nil || record.skillID == skillID) && words.first.map { $0 == "chapter" || $0.hasPrefix("глава") } == true
        }
        if let first = chapters.first, chapters.allSatisfy({ $0.minutesPerSession == first.minutesPerSession && $0.sessions == first.sessions }) {
          return aiLocalized(language, "The original confirmed chapters had %d sessions of %d minutes each.", first.sessions, first.minutesPerSession)
        }
        // Heterogeneous schedules require a historical explanation, not a guess.
        if !chapters.isEmpty { return nil }
        // A receipt for another skill cannot establish this skill's history.
        if skillID != nil { continue }
      }
      if state.skills.count > 1, let skillID, !explicitlyNamedSkills(request, state: state).contains(where: { $0.id == skillID }) { continue }
      if let schedule = aiExplicitSessionSchedule(request) {
        return aiLocalized(language, "In the first confirmed chapter creation request, you specified %d sessions of %d minutes each. The old receipt confirms creation, not the original stored field values.", schedule.sessions, schedule.minutes)
      }
      // Do not describe a later creation as the original one when its initial
      // parameters could not be established.
      return nil
    }
    return nil
  }

  static func dialogueRecapReply(prompt: String, history: [AIMessage], state: GameState) -> String? {
    let words = aiWords(prompt), tokens = Set(words)
    let summary = tokens.contains("итоги") || tokens.contains("summarize") || tokens.contains("recap")
    let conversation = words.contains { $0.hasPrefix("разговор") || $0.hasPrefix("диалог") || $0.hasPrefix("conversation") }
    let outcomes = words.contains { $0.hasPrefix("изменен") || $0.hasPrefix("отклонен") || $0.hasPrefix("changes") || $0.hasPrefix("discarded") }
    let current = words.contains { $0.hasPrefix("текущ") || $0 == "current" }
    guard summary, conversation, outcomes, current, tokens.isDisjoint(with: ["удали", "создай", "измени", "delete", "create", "update", "set"]) else { return nil }
    let language = aiDialogueLanguage(prompt)
    var request: String?, events: [(String, String)] = []
    for message in history where message.localOnly != true {
      if message.role == "user" { request = message.content; continue }
      guard let request else { continue }
      let outcome: String?
      switch message.questEvent {
      case .applied: outcome = message.localizedContent(language: language)
      case .discarded: outcome = aiLocalized(language, "Quest proposal discarded.")
      case .failed: outcome = aiLocalized(language, "The quest operation could not be confirmed.")
      default:
        switch message.requestOutcome {
        case .failed, .cancelled, .interrupted: outcome = aiLocalized(language, "Request not completed; no confirmed changes.")
        default: outcome = nil
        }
      }
      if let outcome { events.append((request, outcome)) }
    }
    var lines = ["**" + aiLocalized(language, "Recorded operation outcomes") + "**"]
    if events.count > 30 { lines.append(aiLocalized(language, "Earlier entries omitted: %d.", events.count - 30)) }
    for event in events.suffix(30) { lines.append("- " + aiPlainMarkdown(aiBoundedText(event.0, bytes: 320)) + " — " + event.1) }
    if events.isEmpty { lines.append(aiLocalized(language, "None.")) }
    lines.append("\n**" + aiLocalized(language, "Current learning structure") + "**")
    let bySkill = Dictionary(grouping: currentPlanRows(state), by: \.skill_id)
    for skill in state.skills.prefix(80) {
      let rows = bySkill[skill.id] ?? []
      lines.append("- " + aiPlainMarkdown(skill.title) + ": " + planTotalsText(planTotals(rows), language: language))
      let groups = Dictionary(grouping: rows, by: { "\($0.estimate_minutes):\($0.sessionTarget)" })
      for key in groups.keys.sorted().prefix(40) {
        guard let group = groups[key], let first = group.first else { continue }
        lines.append("  - " + aiLocalized(language, "%d quests: %d min per session × %d sessions.", group.count, first.estimate_minutes, first.sessionTarget))
      }
      if groups.count > 40 { lines.append(aiLocalized(language, "Other entries: %d.", groups.count - 40)) }
    }
    if state.skills.count > 80 { lines.append(aiLocalized(language, "Other entries: %d.", state.skills.count - 80)) }
    lines.append("\n**" + planTotalsText(planTotals(state.quests), language: language) + "**")
    return lines.joined(separator: "\n")
  }

  static func deterministicReadReply(prompt: String, history: [AIMessage], state: GameState) -> String? {
    dialogueRecapReply(prompt: prompt, history: history, state: state) ??
      originalChapterDurationReply(prompt: prompt, history: history, state: state) ??
      plannedDurationReply(prompt: prompt, history: history, state: state) ??
      sessionDurationsReply(prompt: prompt, state: state) ??
      leafQuestsReply(prompt: prompt, state: state)
  }

  static func namedSkill(_ prompt: String, in state: GameState) -> String? {
    let words = aiWords(prompt).drop(while: { ["для", "к", "навыка", "скилла", "for", "skill"].contains($0) })
    let matches = state.skills.filter { !words.isEmpty && aiWords($0.title).elementsEqual(words) }
    return matches.count == 1 ? matches.first?.id : nil
  }

  static func preferredQuestSkill(state: GameState, focusedSkill: String?, referencedQuests: Set<String>,
                                 previousRequest: String?) -> String? {
    let ids = Set(state.skills.map(\.id))
    if let previousRequest {
      let words = aiWords(previousRequest)
      let mentioned = state.skills.filter { skill in
        let title = aiWords(skill.title)
        return !title.isEmpty && words.indices.contains { words[$0...].starts(with: title) }
      }
      if mentioned.count == 1 { return mentioned.first?.id }
      if mentioned.count > 1 { return nil }
    }
    let referencedSkills = Set(state.quests.filter { referencedQuests.contains($0.id) }.map(\.skill_id))
    if referencedSkills.count == 1, let skill = referencedSkills.first, ids.contains(skill) { return skill }
    if referencedSkills.count > 1 { return nil }
    if let focusedSkill, ids.contains(focusedSkill) { return focusedSkill }
    if let active = state.active, let skill = state.quest(active.quest_id)?.skill_id, ids.contains(skill) { return skill }
    return ids.count == 1 ? ids.first : nil
  }

#if ASCEND_LEGACY_ROUTING_TESTS
  static func routingCatalog(state: GameState, prompt: String, history: [AIMessage]) throws -> String {
    let terms = Set(aiWords(prompt) + history.suffix(4).flatMap { aiWords($0.content) })
    let skills = state.skills.map { ["id": $0.id, "title": aiBoundedText($0.title, bytes: 160)] }
    let skillIDs = Set(state.skills.filter { !terms.isDisjoint(with: aiWords($0.title)) }.map(\.id))
    var ranked: [(index: Int, score: Int, quest: Quest)] = []
    for (index, quest) in state.quests.enumerated() {
      let titleScore = terms.intersection(aiWords(quest.title)).count * 4
      let skillScore = skillIDs.contains(quest.skill_id) ? 2 : 0
      ranked.append((index, titleScore + skillScore, quest))
    }
    ranked.sort { lhs, rhs in lhs.score == rhs.score ? lhs.index < rhs.index : lhs.score > rhs.score }
    let skillIndices: [String: Int] = Dictionary(uniqueKeysWithValues: state.skills.enumerated().map { ($0.element.id, $0.offset) })
    let columns = ["id", "title", "skill_index", "status"]
    var rows: [[Any]] = []
    var remaining = 39_000 - (try JSONSerialization.data(withJSONObject: skills).count)
    for entry in ranked {
      let quest = entry.quest
      guard let skillIndex = skillIndices[quest.skill_id] else { continue }
      let row: [Any] = [quest.id, aiBoundedText(quest.title, bytes: 160), skillIndex, quest.status]
      remaining -= try JSONSerialization.data(withJSONObject: row).count + 1
      if remaining < 0 { break }
      rows.append(row)
    }
    let data = try JSONSerialization.data(withJSONObject: ["skills": skills, "quest_columns": columns, "quest_rows": rows,
      "quests_total": state.quests.count, "quest_list_complete": rows.count == state.quests.count], options: [.sortedKeys])
    guard data.count <= 40_000 else { throw AIProblem("Too many quests for a complete bulk plan. Specify a smaller set.") }
    return String(decoding: data, as: UTF8.self)
  }

#endif
  static func dialogueSkill(state: GameState, history: [AIMessage]) -> String? {
    for turn in history.reversed() where turn.role == "user" && turn.localOnly != true {
      let words = aiWords(turn.content)
      let matching = state.skills.filter { skill in
        let title = aiWords(skill.title)
        return !title.isEmpty && words.indices.contains { words[$0...].starts(with: title) }
      }
      if matching.count == 1 { return matching[0].id }
      if matching.count > 1 { return nil }
    }
    return nil
  }

  static func protectedQuests(_ state: GameState) -> Set<String> {
    Set(state.sessions.map(\.quest_id) + state.plans.flatMap { $0.items.map(\.quest_id) } +
      state.quests.filter { $0.questSteps.contains(where: \.done) }.map(\.id))
  }

  // No model, graph traversal or ordinary 500-operation limit is needed when
  // the user explicitly requests the entire quest collection.
  static func bulkDeletion(state: GameState) throws -> (batch: AIQuestBatch, archives: Set<String>) {
    guard state.active == nil else { throw AIProblem("Stop the active session before changing its quest.") }
    let ids = state.quests.map(\.id)
    let unique = Set(ids)
    guard unique.count == ids.count else { throw AIProblem("Duplicate update or deletion IDs.") }
    return (AIQuestBatch(creates: [], updates: [], deletes: ids), protectedQuests(state).intersection(unique))
  }

  static func validateBulkDeletion(_ batch: AIQuestBatch, state: GameState) throws -> Set<String> {
    let current = try bulkDeletion(state: state)
    guard batch.creates.isEmpty, batch.updates.isEmpty, !batch.deletes.isEmpty,
          batch.deletes.count == current.batch.deletes.count,
          Set(batch.deletes) == Set(current.batch.deletes) else {
      throw AIProblem("Quests changed. Request a new proposal.")
    }
    return current.archives
  }

  // The actual production proposal preparation is portable and unit tested.
  // Returns the complete batch displayed to the user and later committed.
  static func prepareProposal(_ raw: AIQuestBatch, state: GameState, context: AIContext,
                              permissions: AIQuestPermissions, scope: AIResolvedQuestScope?,
                              prompt: String, namedSkill: String? = nil,
                              editReference: AIQuestEditDialogue? = nil) throws -> (batch: AIQuestBatch, archives: Set<String>) {
    let quests = Dictionary(uniqueKeysWithValues: state.quests.map { ($0.id, $0) })
    let graph = quests.mapValues(\.dependencies)
    // Automatic dependency repairs must never masquerade as an explicitly
    // requested edit which the model omitted from a mixed proposal.
    if let explicitUpdates = scope?.updateIDs, permissions.contains(.update),
       !explicitUpdates.isSubset(of: Set(raw.updates.map(\.id))) {
      throw AIProblem("The plan does not cover the requested quest set.")
    }
    if let editReference { try editReference.validateSameField(raw) }
    if let field = AIQuestEditDialogue.namedFieldClarification(prompt),
       AIQuestEditFocus(batch: raw)?.fields != [field] {
      throw AIProblem("The plan must change the specified quest field.")
    }
    let repaired = try raw.repairingDeletedPrerequisites(graph: graph, permissions: permissions, explicitUpdates: scope?.updateIDs)
    let batch = repaired.resolvingEditFields(quests: quests)
    guard permissions.permits(batch, graph: graph) else { throw AIProblem("AI returned an unauthorized quest operation. No changes were made.") }
    try aiValidateExplicitSchedule(batch, prompt: prompt, permissions: permissions)
    if let namedSkill, batch.creates.contains(where: { $0.skill_id != namedSkill }) {
      throw AIProblem("Link the new quest to the suggested skill in the current snapshot.")
    }
    let referenced = batch.creates.flatMap(\.dependencies) + batch.updates.flatMap { $0.dependencies ?? [] }
    let newIDs = Set(batch.creates.map(\.ref))
    guard Set(batch.creates.map(\.skill_id) + batch.updates.compactMap(\.skill_id)).isSubset(of: context.skillIDs),
          Set(batch.updates.map(\.id) + batch.deletes).isSubset(of: context.questIDs),
          Set(referenced).subtracting(newIDs).isSubset(of: context.questIDs) else {
      throw AIProblem("Use only quest and skill IDs in the current snapshot.")
    }
    try scope?.validate(batch, permissions: permissions, graph: graph)
    return (batch, try validate(batch, state: state))
  }

  static func validate(_ batch: AIQuestBatch, state: GameState) throws -> Set<String> {
    let protected = protectedQuests(state)
    let recovery = Set(state.skills.filter { $0.domain == "Recovery" }.map(\.id))
    let ids = try batch.validate(skillIDs: Set(state.skills.map(\.id)),
      graph: Dictionary(uniqueKeysWithValues: state.quests.map { ($0.id, $0.dependencies) }),
      activeID: state.active?.quest_id, protectedIDs: protected,
      habitIDs: Set(state.quests.filter { $0.kind == "Habit" }.map(\.id)), recoverySkills: recovery,
      recoveryQuestIDs: Set(state.quests.filter { recovery.contains($0.skill_id) }.map(\.id)),
      completedSteps: Dictionary(uniqueKeysWithValues: state.quests.map { ($0.id, $0.questSteps.filter(\.done).map(\.title)) }),
      previousSessions: Dictionary(uniqueKeysWithValues: state.quests.map { ($0.id, $0.sessionTarget) }),
      currentSkills: Dictionary(uniqueKeysWithValues: state.quests.map { ($0.id, $0.skill_id) }),
      sessionQuestIDs: Set(state.sessions.map(\.quest_id)),
      currentStatuses: Dictionary(uniqueKeysWithValues: state.quests.map { ($0.id, $0.status) }),
      currentStepCounts: Dictionary(uniqueKeysWithValues: state.quests.map { ($0.id, $0.questSteps.count) }),
      currentKinds: Dictionary(uniqueKeysWithValues: state.quests.map { ($0.id, $0.kind) }),
      currentBonuses: Dictionary(uniqueKeysWithValues: state.quests.map { ($0.id, Int(clamping: $0.bonus_milli)) }))
    return ids
  }
}

func aiBoundedText(_ text: String, bytes: Int) -> String {
  guard text.utf8.count > bytes else { return text }
  let prefix = text.utf8.prefix(bytes)
  let validEnd = text.utf8.dropFirst(bytes).prefix { $0 & 0xC0 == 0x80 }
  if validEnd.isEmpty { return String(decoding: prefix, as: UTF8.self) }
  let tail = prefix.reversed().prefix { $0 & 0xC0 == 0x80 }.count + 1
  return String(decoding: prefix.dropLast(tail), as: UTF8.self)
}

func aiPlainMarkdown(_ value: String) -> String {
  let special = Set("\\`*_{}[]<>()#+-.!|~")
  return value.components(separatedBy: .newlines).joined(separator: " ").reduce(into: "") { text, character in
    if special.contains(character) { text.append("\\") }
    text.append(character)
  }
}

func aiLocalReply(_ intent: AIIntent, sharing: Bool, state: GameState?, summary: Summary?, prompt: String) -> String? {
  let language = aiDialogueLanguage(prompt)
  switch intent {
  case .outOfScope:
    return aiLocalized(language, "ASCEND only assists with tasks inside the app.")
  case .capabilities(let capability):
    return aiLocalized(language, capability.message)
  case .write where !sharing:
    return aiLocalized(language, "Enable context in the AI chat options to propose quest changes.")
  case .read(let action?) where action != .deletion && !sharing:
    return aiLocalized(language, "ASCEND context sharing is off. Enable it in Settings to use your current profile data.")
  case .read(let action?) where action != .deletion && state == nil:
    return aiLocalized(language, "ASCEND profile data is unavailable. Try again after the profile loads.")
  case .read(let action?):
    return aiLocalAnswer(action, state: sharing ? state : nil, summary: sharing ? summary : nil, prompt: prompt)
  default:
    return nil
  }
}

func aiLocalAnswer(_ read: AILocalRead, state: GameState?, summary: Summary?, prompt: String) -> String? {
  let language = aiDialogueLanguage(prompt)
  if read == .deletion {
    return aiLocalized(language, "Quests without history can be deleted. Quests with sessions, plans or completed steps are retained as closed records. Update the dependencies of any quests that refer to a removed quest.")
  }
  guard let state else { return nil }
  func list(_ titles: [String]) -> String {
    let shown = titles.prefix(500).map { "- " + aiPlainMarkdown(aiBoundedText($0, bytes: 180)) }
    let other = titles.count - shown.count
    return shown.joined(separator: "\n") + (other > 0 ? "\n\n" + aiLocalized(language, "Other entries: %d.", other) : "")
  }
  switch read {
  case .questCount: return aiLocalized(language, "Quests: %d.", state.quests.count)
  case .quests: return state.quests.isEmpty ? aiLocalized(language, "No quests.") : list(state.quests.map(\.title))
  case .skills: return state.skills.isEmpty ? aiLocalized(language, "No skills.") : list(state.skills.map(\.title))
  case .progress:
    let complete = state.fulfilledQuestIDs.count
    let level = summary.map { aiLocalized(language, "Level %d.", $0.level) + " " } ?? ""
    return level + aiLocalized(language, "Completed quests: %d of %d. Sessions: %d.", complete, state.quests.count, state.sessions.count)
  case .deletion, .profile: return nil
  }
}
