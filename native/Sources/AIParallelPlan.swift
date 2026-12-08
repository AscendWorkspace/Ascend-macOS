import Foundation

// Compact one-call tree planning. Missing study details are generated on demand.
enum AIFastTreePlan {

  static func requested(_ prompt: String) -> Bool {
    let words = aiWords(prompt)
    let head = words.drop(while: { ["пожалуйста", "please"].contains($0) }).first
    guard let head, ["создай", "создайте", "добавь", "добавьте", "построй", "постройте", "составь", "составьте", "create", "add", "build", "generate", "design"].contains(head),
          words.contains(where: { $0.hasPrefix("квест") || $0.hasPrefix("quest") }),
          !words.contains(where: { ["удали", "удалите", "delete", "remove", "замени", "replace"].contains($0) }) else { return false }
    let normalized = prompt.lowercased()
    let levels: Set<String> = ["a1", "a2", "b1", "b2", "c1", "c2"]
    let roadmap = words.contains { $0.hasPrefix("дерев") || $0.hasPrefix("roadmap") || $0 == "tree" || $0.hasPrefix("программ") }
    if roadmap && (levels.intersection(words).count >= 3 || words.contains(where: { ["полноценное", "полное", "подробное", "full", "complete", "comprehensive"].contains($0) })) { return true }
    // Explicit count near the quest noun, not an unrelated number of words/minutes.
    return normalized.range(of: #"\b(?:1[2-9]|[2-9][0-9]|[1-4][0-9]{2}|500)\s+(?:квест\p{L}*|quests?)\b"#, options: .regularExpression) != nil
  }

  static let outlineInstruction = """
    Only when ASCEND fast tree mode is enabled, for a broad curriculum or roughly 12+ new quests use ONE propose_quest_plan with the compact tree format: {"create_defaults":{"skill_id":"EXACT_SKILL_ID"},"tree":[["First topic"],["Second topic",[1]],["Parallel topic",[1]],["Final topic",[2,3]]]}. Row position is the implicit numeric ID (1-based). Omit empty prerequisites (root row [title]); use [title,[IDs],{metadata overrides}] only when needed. For prerequisites outside the new tree, put each exact existing quest ID once in the optional existing array; refer to it by negative 1-based index (-1, -2). No ref keys, new: strings, empty creates/updates/deletes, outline_only flag, or per-row default metadata. If existing quests need updates or deletes include the normal sparse updates/deletes arrays; update dependencies can reference new nodes as "new:1", etc. Use create_defaults once for shared metadata and target skill; defaults are 30 minutes per session, 1 session, priority 2, difficulty 1, Project. Preserve requested overrides, deadlines and dependencies; do not artificially chain branches or truncate topics. Omit outcome and steps for later on-demand detail generation. Only if the user explicitly requires ALL details immediately, use the normal detailed creates/updates/deletes format instead. Do not use tree or outline_only when fast mode is disabled. For small plans and questions use normal mode. All edits to existing quests must be explicit. Never duplicate the plan in prose. No database changes occur without confirmation.
    """

}
