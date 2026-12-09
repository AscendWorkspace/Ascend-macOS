import Foundation

// Pure request construction: identical schema and developer prefix on every
// normal request. Tests can inspect the exact bytes without a provider token.
enum AIRequestWire {
  static func body(model: AIModel, oauth: Bool, instructions: String, input: [[String: String]],
                   reasoning: String, tool: AIQuestPermissions?, outputLimit: Int,
                   routingSchema: Bool = false, explicitCache: Bool = false, sharedPrefixAt: Int? = nil, reasoningSummary: Bool = true) throws -> Data {
    guard aiModelFamily(model) != nil else { throw AIProblem("No Luna or Terra models are available.") }
    var developer: [String: Any] = ["role": "developer", "content": instructions]
    if explicitCache && !oauth {
      developer["content"] = [["type": "input_text", "text": instructions,
                                 "prompt_cache_breakpoint": ["mode": "explicit"]]]
    }
    var messages = [developer] + input.map { $0 as [String: Any] }
    // Optional additional cache boundary for a known reusable prefix.
    // The production fast path caches only the stable developer message.
    if explicitCache && !oauth, let index = sharedPrefixAt, input.indices.contains(index),
       input[index]["role"] == "user", let text = input[index]["content"] {
      messages[index + 1]["content"] = [["type": "input_text", "text": text,
                                           "prompt_cache_breakpoint": ["mode": "explicit"]]]
    }
    var body: [String: Any] = ["model": model.id, "input": messages, "store": false, "stream": true]
    // OAuth compatibility: keep a constant, non-empty top-level instruction;
    // the reusable substantive prompt lives at the beginning of input.
    if oauth { body["instructions"] = "Follow the ASCEND developer message in input." }
    else {
      body["max_output_tokens"] = outputLimit
      if explicitCache { body["prompt_cache_options"] = ["mode": "explicit", "ttl": "30m"] }
    }
    #if ASCEND_LEGACY_ROUTING_TESTS
    if routingSchema && !oauth && tool == nil { body["text"] = ["format": aiRoutingResponseFormat()] }
    #endif
    var reasoningConfig: [String: String] = [:]
    if model.reasoningLevels.contains(reasoning) { reasoningConfig["effort"] = reasoning }
    if reasoningSummary && !model.reasoningLevels.isEmpty && reasoning != "none" { reasoningConfig["summary"] = "auto" }
    if !reasoningConfig.isEmpty { body["reasoning"] = reasoningConfig }
    if let tool {
      let function = batchTool(tool)
      body["tools"] = oauth
        ? [["type": "namespace", "name": "ascend", "description": "ASCEND quest plans", "tools": [function]] as [String: Any]]
        : [function]
      body["parallel_tool_calls"] = false
    }
    let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
    guard data.count <= 120_000 else { throw AIProblem("AI request is too long.") }
    return data
  }

  static func batchTool(_ permission: AIQuestPermissions) -> [String: Any] {
    let strings: [String: Any] = ["type": "array", "items": ["type": "string"]]
    let kinds = QuestRepeatMode.allCases.map(\.rawValue)
    let repeatDescription = "How it repeats: Daily = Until it's done (Пока не закончено), Project = One step (Один шаг), Habit = Every day (Каждый день). This field is independent of the title, steps, time per session, and planned sessions."
    let creation: [String: Any] = ["ref": ["type": "string", "description": "Unique temporary ID starting with new:"],
      "title": ["type": "string"], "outcome": ["type": "string"], "skill_id": ["type": "string"],
      "minutes": ["type": "integer", "description": "Minutes per single session (Time per session), never total quest minutes"], "planned_sessions": ["type": "integer", "description": "Planned sessions, or Days to establish for Habit"],
      "priority": ["type": "integer"], "difficulty": ["type": "number"],
      "steps": strings, "dependencies": strings, "kind": ["type": "string", "enum": kinds, "description": repeatDescription],
      "deadline": ["type": ["string", "null"], "description": "YYYY-MM-DD or null"],
      "bonus_milli": ["type": ["integer", "null"], "description": "Project bonus in thousandths of XP, 0 to 40000; null defaults to zero"],
      "completed_step_indices": ["type": ["array", "null"], "items": ["type": "integer"], "description": "Zero-based completed step indices; null defaults to none"]]
    let update: [String: Any] = ["id": ["type": "string"], "title": ["type": ["string", "null"]], "outcome": ["type": ["string", "null"]],
      "minutes": ["type": ["integer", "null"], "description": "Minutes per single session (Time per session), null keeps current value"],
      "planned_sessions": ["type": ["integer", "null"], "description": "Planned sessions, or Days to establish for Habit (7–365); null keeps current value"],
      "priority": ["type": ["integer", "null"], "description": "Low = 1, Normal = 2, High = 3"],
      "difficulty": ["type": ["number", "null"], "description": "Easy = 0.5, Standard = 1, Hard = 1.5, Demanding = 2"],
      "steps": ["type": ["array", "null"], "items": ["type": "string"], "description": "Final ordered checklist. Empty removes all steps; null keeps it"],
      "dependencies": ["type": ["array", "null"], "items": ["type": "string"], "description": "Depends on: final list of prerequisite quest IDs; empty clears them"],
      "kind": ["type": ["string", "null"], "enum": kinds.map { $0 as Any } + [NSNull()], "description": repeatDescription],
      "deadline": ["type": ["string", "null"], "description": "Due date (YYYY-MM-DD), empty to clear, or null to leave unchanged"],
      "skill_id": ["type": ["string", "null"], "description": "Destination skill ID or null to keep"],
      "bonus_milli": ["type": ["integer", "null"], "description": "Project bonus in thousandths of XP or null to keep"],
      "status": ["type": ["string", "null"], "enum": ["Planned", "Paused", "Cancelled", "Missed", NSNull()] as [Any]],
      "completed_step_indices": ["type": ["array", "null"], "items": ["type": "integer"], "description": "Exact zero-based completed indices of the final step list; null preserves existing completion"]]
    func object(_ properties: [String: Any], required: [String]) -> [String: Any] {
      ["type": "object", "properties": properties, "required": required.sorted(), "additionalProperties": false]
    }
    let empty: [String: Any] = ["type": "array", "items": ["type": "string"], "maxItems": 0]
    var properties: [String: Any] = [
      "creates": permission.contains(.create) ? ["type": "array", "items": object(creation, required: ["ref", "title", "dependencies"])] : empty,
      "updates": permission.contains(.update) || permission.contains(.delete) ? ["type": "array", "items": object(update, required: ["id"])] : empty,
      "deletes": permission.contains(.delete) ? strings : empty
    ]
    if permission.contains(.update) {
      properties["renames"] = ["type": "array", "maxItems": 500,
        "description": "Title-only changes: rows [exact existing quest ID, new title]. Omit these IDs from updates. All other fields stay unchanged.",
        "items": ["type": "array", "minItems": 2, "maxItems": 2, "items": ["type": "string"]]]
    }
    if permission.contains(.create) {
      let shared = Set(["skill_id", "minutes", "planned_sessions", "priority", "difficulty", "kind", "bonus_milli"])
      properties["create_defaults"] = object(creation.filter { shared.contains($0.key) }, required: [])
      let overrideFields = shared.union(["deadline"])
      properties["tree"] = ["type": "array", "minItems": 1, "maxItems": 500,
        "description": "Fast outline only. Rows [title], [title,[numeric prerequisite IDs]], or [title,[IDs],{metadata overrides}]. New IDs are implicit 1-based row positions. Negative IDs index existing (1-based). Never combine tree with creates or outline_only.",
        "items": ["type": "array", "minItems": 1, "maxItems": 3, "items": ["anyOf": [
          ["type": "string"], ["type": "array", "items": ["type": "integer"]],
          object(creation.filter { overrideFields.contains($0.key) }, required: [])
        ]]]]
      properties["existing"] = ["type": "array", "items": ["type": "string"], "maxItems": 500,
        "description": "Optional exact existing quest IDs in numeric order for negative tree prerequisite IDs (-1 is first). Omit when unused."]
      properties["outline_only"] = ["type": "boolean", "description": "True for a compact tree with deferred study details; omit outcome and steps for new quests. Otherwise supply both fields."]
    }
    return ["type": "function", "name": "propose_quest_plan", "description": "Propose one quest-only transaction for user confirmation.",
            "strict": false, "parameters": object(properties, required: [])]
  }
}

// Shipped policy: opt-in context exposes the quest planner plus preview/confirmation.
// Retrieval classifications are hints, not a read-only or exact-target security promise.
enum AIRequestPolicy {
  static func permissions(sharing: Bool, sameField: Bool) -> AIQuestPermissions? {
    sharing ? (sameField ? .update : .all) : nil
  }
}
