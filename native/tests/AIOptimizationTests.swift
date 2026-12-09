import Foundation

@main @MainActor struct AIOptimizationTests {
  static var checks = 0
  static func check(_ value: @autoclosure () -> Bool, _ message: String) {
    precondition(value(), message); checks += 1
  }
  static func rejects(_ message: String, _ body: () throws -> Void) {
    do { try body(); preconditionFailure(message) } catch { checks += 1 }
  }
  static func object(_ data: Data) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: data) as! [String: Any]
  }
  static func main() throws {
    let model = AIModel(id: "gpt-6-luna", name: "Luna", reasoningLevels: ["none", "low", "medium", "high"])
    let input = [["role":"user", "content":"Context"], ["role":"user", "content":"Create 60 quests"]]
    let instructions = "Stable developer prompt"
    for (sharing, sameField, expected) in [(false, false, nil), (true, false, AIQuestPermissions.all), (true, true, AIQuestPermissions.update)] {
      let permission = AIRequestPolicy.permissions(sharing: sharing, sameField: sameField)
      check(permission == expected, "actual service request policy")
      let wire = try object(AIRequestWire.body(model: model, oauth: false, instructions: instructions,
        input: [["role":"user", "content":"Explain my plan"]], reasoning: "low", tool: permission, outputLimit: 1000))
      check((wire["tools"] != nil) == sharing, "actual planner wire tools follow context opt-in")
    }
    let first = try AIRequestWire.body(model: model, oauth: false, instructions: instructions, input: input + [["role":"developer", "content":AIFastTreePlan.outlineInstruction]], reasoning: "medium", tool: .all, outputLimit: 32000, explicitCache: true, sharedPrefixAt: 1)
    let second = try AIRequestWire.body(model: model, oauth: false, instructions: instructions, input: input + [["role":"developer", "content":"Fill only missing quest details"]], reasoning: "low", tool: .all, outputLimit: 12000, explicitCache: true, sharedPrefixAt: 1)
    let a = try object(first), b = try object(second)
    let aInput = a["input"] as! [[String:Any]], bInput = b["input"] as! [[String:Any]]
    let encodedPrefixA = try JSONSerialization.data(withJSONObject: Array(aInput.prefix(3)), options: .sortedKeys)
    let encodedPrefixB = try JSONSerialization.data(withJSONObject: Array(bInput.prefix(3)), options: .sortedKeys)
    check(encodedPrefixA == encodedPrefixB, "different requests share byte-identical input prefix")
    let aTools = try JSONSerialization.data(withJSONObject: a["tools"]!, options: .sortedKeys)
    let bTools = try JSONSerialization.data(withJSONObject: b["tools"]!, options: .sortedKeys)
    check(aTools == bTools, "tool definition is stable")
    check((a["prompt_cache_options"] as? [String:String]) == ["mode":"explicit","ttl":"30m"], "explicit economical cache retention")
    check(a["instructions"] == nil, "substantive API prompt belongs in developer input")
    check((aInput[0]["content"] as? [[String:Any]])?.first?["prompt_cache_breakpoint"] != nil, "stable system prompt is cacheable")
    check((aInput[2]["content"] as? [[String:Any]])?.first?["prompt_cache_breakpoint"] != nil, "common worker input is cacheable")
    let normal = try object(AIRequestWire.body(model: model, oauth: false, instructions: instructions, input: input, reasoning: "medium", tool: .all, outputLimit: 32000, explicitCache: true))
    check(((normal["input"] as? [[String:Any]])?[2]["content"] as? String) == input[1]["content"], "ordinary varying prompt is not explicitly cached")
    let oauth = try object(AIRequestWire.body(model: model, oauth: true, instructions: instructions, input: input, reasoning: "medium", tool: .all, outputLimit: 32000, explicitCache: true))
    check(oauth["prompt_cache_options"] == nil && oauth["max_output_tokens"] == nil, "OAuth does not receive unverified API-specific fields")
    let fallback = try object(AIRequestWire.body(model: model, oauth: false, instructions: instructions, input: input, reasoning: "medium", tool: .all, outputLimit: 32000))
    check(fallback["prompt_cache_options"] == nil && ((fallback["input"] as? [[String:Any]])?.first?["content"] as? String) == instructions, "implicit cache fallback keeps stable prompt")
    check(aiPreferredReasoning(model.reasoningLevels, saved: nil) == "default", "automatic effort default")
    check(aiRequestReasoning(saved: "default", available: model.reasoningLevels, simpleRead: true) == "low", "low effort for reads")
    check(aiRequestReasoning(saved: "default", available: model.reasoningLevels, simpleRead: false) == "medium", "medium effort for plans")
    check(aiRequestReasoning(saved: "high", available: model.reasoningLevels, simpleRead: true) == "high", "explicit effort honored")
    check(AIFastTreePlan.requested("Создай полноценное дерево квестов для English A1 → A2 → B1 → B2"), "English roadmap detected")
    check(AIFastTreePlan.requested("Создай 60 квестов для SQL"), "large explicit count detected")
    check(AIFastTreePlan.requested("Создай 15 квестов для SQL"), "medium-sized curriculum uses compact retrieval")
    check(!AIFastTreePlan.requested("Создай 5 квестов для SQL"), "small request remains single call")
    check(!AIFastTreePlan.requested("Создай квест для 5000 слов"), "unrelated count does not trigger parallel requests")
    check(AIFastTreePlan.requested("Создай 60 квестов для SQL без параллельной генерации"), "fast mode does not require parallel calls")
    check(!AIFastTreePlan.requested("Удали квесты и создай 60 квестов"), "mixed mutation not automatically split")
    let compact = #"{"create_defaults":{"skill_id":"s","minutes":45,"planned_sessions":2,"priority":1,"difficulty":1,"kind":"Project","bonus_milli":1000},"creates":[{"ref":"new:a","title":"A","outcome":"Learn A","steps":["Read"],"dependencies":[],"completed_step_indices":[0]},{"ref":"new:b","title":"B","outcome":"Learn B","steps":["Practice"],"dependencies":["new:a"],"minutes":60}],"updates":[{"id":"q","skill_id":"s","status":"Paused","bonus_milli":0,"completed_step_indices":[]}],"deletes":[]}"#
    let batch = AIStreamParser.decodePlan(compact)!
    check(batch.creates[0].minutes == 45 && batch.creates[1].minutes == 60, "shared defaults and overrides")
    check(batch.creates[0].skill_id == "s" && batch.creates[0].bonus_milli == 1000 && batch.creates[0].completed_step_indices == [0], "extended create fields parse")
    check(batch.updates[0].skill_id == "s" && batch.updates[0].status == "Paused" && batch.updates[0].completed_step_indices == [], "extended sparse edit fields parse")
    check(batch.updates[0].minutes == nil, "creation defaults never apply to updates")
    check(AIStreamParser.decodePlan(compact.replacingOccurrences(of: "\"priority\":1", with: "\"extra\":1")) == nil, "unknown defaults rejected")
    check(AIStreamParser.decodePlan(#"{"creates":[],"updates":[{"id":"q","bad":1}],"deletes":[]}"#) == nil, "unknown edit fields rejected")
    check(AIStreamParser.decodePlan(#"{"creates":[],"updates":[],"deletes":["q"],"skills":[]}"#) == nil, "unknown root fields rejected")
    let legacy = String(decoding: try JSONEncoder().encode(batch), as: UTF8.self)
    check(AIStreamParser.decodePlan(legacy) == batch, "legacy expanded plan roundtrips")
    check(compact.utf8.count < legacy.utf8.count, "compact wire representation is smaller")
    // Actual fast-path output: 100 quests, no text expansion or follow-up workers.
    let nodes: [[String: Any]] = (0..<100).map { i in
      ["ref": "new:\(i)", "title": "Quest \(i)", "dependencies": i < 2 ? [] : ["new:\(i-2)"] as [String]]
    }
    let outlineObject: [String: Any] = ["outline_only": true, "create_defaults": ["skill_id": "s", "minutes": 45], "creates": nodes, "updates": [], "deletes": []]
    let outlineData = try JSONSerialization.data(withJSONObject: outlineObject, options: [.sortedKeys])
    let outlineJSON = String(decoding: outlineData, as: UTF8.self)
    var marker = false
    guard let outline = AIStreamParser.decodePlan(outlineJSON, outlineOnly: &marker) else { preconditionFailure("compact outline parse") }
    check(marker && outline.creates.count == 100, "outline parses without per-quest descriptions or metadata")
    check(outline.creates.allSatisfy { $0.outcome.isEmpty && $0.steps.isEmpty && $0.skill_id == "s" && $0.minutes == 45 && $0.planned_sessions == 1 && $0.priority == 2 && $0.difficulty == 1 && $0.kind == "Project" }, "local defaults are deterministic and respect shared values")
    check(outline.creates[0].dependencies.isEmpty && outline.creates[1].dependencies.isEmpty && outline.creates[99].dependencies == ["new:97"], "branching dependencies preserved")
    _ = try outline.validate(skillIDs: ["s"], graph: [:], activeID: nil, protectedIDs: [])
    check(AIStreamParser.decodePlan(outlineJSON.replacingOccurrences(of: "\"outline_only\":true", with: "\"outline_only\":false")) == nil, "missing required metadata is rejected outside fast mode")
    check(AIStreamParser.decodePlan(outlineJSON.replacingOccurrences(of: ",\"skill_id\":\"s\"", with: "")) == nil, "outline must name a real destination skill")
    let override = #"{"outline_only":true,"create_defaults":{"skill_id":"s","minutes":45},"creates":[{"ref":"new:a","title":"A","dependencies":[],"minutes":60,"planned_sessions":3}],"updates":[],"deletes":[]}"#
    check(AIStreamParser.decodePlan(override)?.creates.first?.minutes == 60 && AIStreamParser.decodePlan(override)?.creates.first?.planned_sessions == 3, "per-node overrides preserved")
    let cycle = #"{"outline_only":true,"create_defaults":{"skill_id":"s"},"creates":[{"ref":"new:a","title":"A","dependencies":["new:b"]},{"ref":"new:b","title":"B","dependencies":["new:a"]}],"updates":[],"deletes":[]}"#
    rejects("cycle rejected") { _ = try AIStreamParser.decodePlan(cycle)!.validate(skillIDs: ["s"], graph: [:], activeID: nil, protectedIDs: []) }
    var detailedObject = outlineObject
    detailedObject.removeValue(forKey: "outline_only")
    detailedObject["create_defaults"] = ["skill_id":"s", "minutes":45, "planned_sessions":1, "priority":2, "difficulty":1, "kind":"Project"] as [String:Any]
    detailedObject["creates"] = nodes.enumerated().map { index, node in
      node.merging(["outcome": "Explain Quest \(index) and demonstrate mastery through independent practice.",
        "steps": ["Read the reference material", "Complete five practical exercises", "Check answers and summarize errors"]] as [String:Any]) { _, new in new }
    }
    let detailedData = try JSONSerialization.data(withJSONObject: detailedObject, options: [.sortedKeys])
    check(AIStreamParser.decodePlan(String(decoding: detailedData, as: UTF8.self))?.creates.count == 100, "normal detailed plan remains compatible")
    check(outlineData.count < detailedData.count / 3, "100-node outline is substantially smaller than detailed plan with shared defaults")
    print("100-node synthetic output: \(detailedData.count) -> \(outlineData.count) bytes")
    let packedNodes: [[Any]] = (0..<100).map { i in
      i < 2 ? ["Quest \(i)"] : ["Quest \(i)", [i - 1]]
    }
    let packedObject: [String: Any] = ["create_defaults": ["skill_id": "s", "minutes": 45], "tree": packedNodes]
    let packedData = try JSONSerialization.data(withJSONObject: packedObject, options: [.sortedKeys])
    let packedJSON = String(decoding: packedData, as: UTF8.self)
    var packedMarker = false
    guard let packed = AIStreamParser.decodePlan(packedJSON, outlineOnly: &packedMarker) else { preconditionFailure("numeric tree parse") }
    check(packedMarker && packed.creates.count == 100, "numeric outline is recognized")
    check(packed.creates[0].ref == "new:1" && packed.creates[99].dependencies == ["new:98"], "implicit indices preserve graph")
    check(packed.creates.map(\.title) == outline.creates.map(\.title), "all titles preserved")
    _ = try packed.validate(skillIDs: ["s"], graph: [:], activeID: nil, protectedIDs: [])
    check(packedData.count < outlineData.count / 2, "numeric tree cuts wire bytes by over half")
    print("100-node numeric tree: \(outlineData.count) -> \(packedData.count) bytes")
    let numeric = #"{"create_defaults":{"skill_id":"s"},"existing":["old"],"tree":[["A",[-1]],["B",[1],{"minutes":60,"planned_sessions":3}],["C",[1,2]]] }"#
    let numericPlan = AIStreamParser.decodePlan(numeric)!
    check(numericPlan.creates[0].dependencies == ["old"] && numericPlan.creates[1].minutes == 60 && numericPlan.creates[1].planned_sessions == 3, "existing negative ID and metadata override")
    _ = try numericPlan.validate(skillIDs: ["s"], graph: ["old": []], activeID: nil, protectedIDs: [])
    let sparse = try object(JSONEncoder().encode(AIEngineOutlineCreate(numericPlan.creates[0])))
    check(Set(sparse.keys) == ["ref", "title", "skill_id", "dependencies"], "default metadata omitted on Rust wire")
    let sparseOverride = try object(JSONEncoder().encode(AIEngineOutlineCreate(numericPlan.creates[1])))
    check(sparseOverride["minutes"] as? Int == 60 && sparseOverride["planned_sessions"] as? Int == 3, "Rust wire retains overrides")
    let badRows = [#"["A",[0]]"#, #"["A",[true]]"#, #"["A",[2]]"#, #"["A",[-1]]"#, #"["A",[1.5]]"#, #"["A",["new:1"]]"#, #"["A",[],{"outcome":"bad"}]"#, #"["A",[],{},7]"#]
    for row in badRows {
      check(AIStreamParser.decodePlan("{\"create_defaults\":{\"skill_id\":\"s\"},\"tree\":[" + row + "]}") == nil, "malformed positional row rejected: " + row)
    }
    check(AIStreamParser.decodePlan(#"{"create_defaults":{"skill_id":"s"},"tree":[["A"]],"creates":[]}"#)?.creates.count == 1, "empty creation placeholder accepted")
    check(AIStreamParser.decodePlan(#"{"create_defaults":{"skill_id":"s"},"tree":[["A"]],"creates":[{}]}"#) == nil, "mixed nonempty formats rejected")
    let rename = AIStreamParser.decodePlan(#"{"updates":[{"id":"q","title":"Linux"}]}"#)!
    check(rename.creates.isEmpty && rename.deletes.isEmpty && rename.updates.count == 1 && rename.updates[0].title == "Linux", "sparse update without empty arrays")
    check(rename.updates[0].dependencies == nil && rename.updates[0].steps == nil && rename.updates[0].minutes == nil, "rename preserves metadata")
    check(AIStreamParser.decodePlan(#"{"renames":[["q","Linux"]]}"#) == rename, "compact rename expands to sparse update")
    check(AIStreamParser.decodePlan(#"{"tree":[],"renames":[["q","Linux"]]}"#) == rename, "empty tree does not activate creation mode")
    check(AIStreamParser.decodePlan(#"{"renames":[["q"]]}"#) == nil, "malformed rename rejected")
    check(AIStreamParser.decodePlan(#"{"renames":[["q","Linux", "extra"]]}"#) == nil, "extra rename fields rejected")
    check(AIStreamParser.decodePlan(#"{"renames":[["q",5]]}"#) == nil, "non-string title rejected")
    check(AIStreamParser.decodePlan(#"{"updates":null}"#) == nil, "null operation array rejected")
    check(AIStreamParser.decodePlan(#"{"tree":[],"renames":[]}"#) == nil, "empty plan rejected")
    let duplicateRename = AIStreamParser.decodePlan(#"{"renames":[["q","Linux"]],"updates":[{"id":"q","minutes":60}]}"#)!
    rejects("duplicate rename/edit rejected") { _ = try duplicateRename.validate(skillIDs: ["s"], graph: ["q": []], activeID: nil, protectedIDs: []) }
    let renameSchema = AIRequestWire.batchTool(.all)["parameters"] as! [String: Any]
    check((renameSchema["properties"] as? [String: Any])?["renames"] != nil && (renameSchema["required"] as? [String]) == [], "wire schema advertises compact renames and optional arrays")
    let packedCycle = AIStreamParser.decodePlan(#"{"create_defaults":{"skill_id":"s"},"tree":[["A",[2]],["B",[1]]]}"#)!
    rejects("numeric cycle rejected") { _ = try packedCycle.validate(skillIDs: ["s"], graph: [:], activeID: nil, protectedIDs: []) }
    let packedDuplicate = AIStreamParser.decodePlan(#"{"create_defaults":{"skill_id":"s"},"tree":[["A"],["B",[1,1]]]}"#)!
    rejects("numeric duplicate dependency rejected") { _ = try packedDuplicate.validate(skillIDs: ["s"], graph: [:], activeID: nil, protectedIDs: []) }
    let packed500 = try JSONSerialization.data(withJSONObject: ["create_defaults": ["skill_id":"s"], "tree": (0..<500).map { ["Quest \($0)"] }] as [String: Any])
    check(AIStreamParser.decodePlan(String(decoding: packed500, as: UTF8.self))?.creates.count == 500, "500-row upper bound")
    var stream = AIStreamParser()
    func feed(_ text: String, to parser: inout AIStreamParser) throws {
      let event = try JSONSerialization.data(withJSONObject: ["type":"response.function_call_arguments.delta", "delta":text])
      try parser.consume("data: " + String(decoding: event, as: UTF8.self)); try parser.consume("")
    }
    let escapedTitle = #"{"create_defaults":{"skill_id":"s"},"tree":[["Квест [\"A\"]"],["B",[1],{"minutes":60}],["Unfinished"#
    for ch in escapedTitle { try feed(String(ch), to: &stream) }
    check(stream.progress.questCount == 2 && stream.progress.recentQuestTitles == [#"Квест ["A"]"#, "B"] && !stream.hasQuestOperation, "fragmented unicode, escaped quotes and brackets parsed without exposing incomplete rows")
    try feed("\"]]}", to: &stream)
    check(stream.progress.questCount == 3 && stream.progress.recentQuestTitles.last == "Unfinished", "completed row becomes visible")
    var renameStream = AIStreamParser()
    for ch in #"{"renames":[["q","Linux"],["r","SQL"],["s","Incomplete"# { try feed(String(ch), to: &renameStream) }
    check(renameStream.progress.questCount == 2 && renameStream.progress.recentQuestTitles == ["Linux", "SQL"], "streamed renames show completed titles only")
    var legacyStream = AIStreamParser()
    for ch in outlineJSON { try feed(String(ch), to: &legacyStream) }
    check(legacyStream.progress.questCount == 100 && legacyStream.progress.recentQuestTitles == Array(outline.creates.suffix(6).map(\.title)), "legacy row stream and bounded latest titles")
    let q = Quest(id: "q", title: "Present Simple", outcome: "", skill_id: "s", kind: "Project", priority: 2, estimate_minutes: 30, planned_sessions: 1, difficulty: 1, bonus_milli: 0, deadline: nil, dependencies: [], status: "Planned")
    let edit = AIQuestBatchEdit(id: "q", title: nil, outcome: "Use Present Simple", minutes: nil, planned_sessions: nil, priority: nil, difficulty: nil, steps: ["Practice"], dependencies: nil)
    let detail = AIQuestBatch(creates: [], updates: [edit], deletes: [])
    try aiValidateDetailPlan(detail, quest: q)
    checks += 1
    rejects("detail cannot change graph") { try aiValidateDetailPlan(AIQuestBatch(creates: [], updates: [edit.withDependencies(["other"])], deletes: []), quest: q) }
    rejects("detail cannot add quests") { try aiValidateDetailPlan(AIQuestBatch(creates: outline.creates, updates: [edit], deletes: []), quest: q) }
    var existing = q; existing.outcome = "Keep this"
    rejects("detail cannot overwrite existing outcome") { try aiValidateDetailPlan(detail, quest: existing) }
    let fillSteps = AIQuestBatchEdit(id: "q", title: nil, outcome: nil, minutes: nil, planned_sessions: nil, priority: nil, difficulty: nil, steps: ["Practice"], dependencies: nil)
    try aiValidateDetailPlan(AIQuestBatch(creates: [], updates: [fillSteps], deletes: []), quest: existing)
    checks += 1
    let receipt = AIPlanResult(created: 1, updated: 0, deleted: 0, retained: 0, quest_ids: [.init(ref: "new:a", id: "q")])
    let original = AIMessage(role: "user", content: "Build a grammar curriculum from A1")
    let applied = AIMessage(role: "assistant", content: "Done", questEvent: .applied, questDetails: String(decoding: try JSONEncoder().encode(receipt), as: UTF8.self))
    check(aiOriginalQuestRequest("q", messages: [original, applied, AIMessage(role: "user", content: "Unrelated")]) == original.content, "detail retrieves original confirmed curriculum prompt")
    check(aiOriginalQuestRequest("other", messages: [original, applied]) == nil, "no invented creation history")
    check((a["reasoning"] as? [String:String])?["summary"] == "auto", "request the public reasoning summary")
    let noSummary = try object(AIRequestWire.body(model: model, oauth: false, instructions: instructions, input: input, reasoning: "medium", tool: .all, outputLimit: 32000, reasoningSummary: false))
    check((noSummary["reasoning"] as? [String:String]) == ["effort":"medium"], "summary compatibility fallback preserves reasoning effort")
    let usage = AIResponseUsage.decode(["input_tokens":2000,"output_tokens":100,"input_tokens_details":["cached_tokens":1200]])!
    check(usage.cachedReported && usage.cached == 1200 && usage.input == 2000, "actual cache hits parsed")
    let unknown = AIResponseUsage.decode(["input_tokens":50,"output_tokens":10])!
    check(!unknown.cachedReported && !usage.adding(unknown).cachedReported, "missing provider cache metric is not a cache miss")
    var parser = AIStreamParser()
    try parser.consume(#"data: {"type":"response.reasoning_summary_text.delta","delta":"Inspect prerequisites"}"#); try parser.consume("")
    check(parser.progress.reasoningSummary == "Inspect prerequisites" && parser.progress.reasoningStarted && !parser.hasQuestOperation, "official summary streamed without authorizing mutations")
    try parser.consume(#"data: {"type":"response.reasoning_text.delta","delta":"hidden"}"#); try parser.consume("")
    check(parser.progress.reasoningSummary == "Inspect prerequisites", "raw reasoning is not displayed")
    try parser.consume(#"data: {"type":"response.output_text.delta","delta":"Hello"}"#); try parser.consume("")
    check(parser.progress.preview == "Hello" && !parser.completed && !parser.hasQuestOperation, "streaming preview never authorizes changes")
    try parser.consume(#"data: {"type":"response.function_call_arguments.delta","delta":"abc"}"#); try parser.consume("")
    check(parser.progress.argumentBytes == 3 && parser.progress.preview.isEmpty, "tool stream shows progress without raw mutation JSON")
    var long = [AIMessage(role: "user", content: "Keep original 45-minute sessions"), AIMessage(role: "assistant", content: "OK")]
    for i in 0..<90 {
      long.append(AIMessage(role: "user", content: "Q \(i)"))
      long.append(AIMessage(role: "assistant", content: String(repeating: "answer ", count: 300)))
    }
    let history = aiModelHistory(long, sharing: true, excluding: "create more", economical: true)
    check(history.reduce(0) { $0 + ($1["content"]?.utf8.count ?? 0) } <= 20_000, "economical history bounded")
    check(history.contains { $0["content"]?.contains("45-minute sessions") == true } && history.contains { $0["content"] == "Q 89" }, "old constraint and latest turn preserved")
    print("AI optimization: \(checks)/\(checks) passed; compact sample \(compact.utf8.count) vs \(legacy.utf8.count) bytes")
    // Optional real-database benchmark: reconstructed read-only state JSON, never packaged.
    if CommandLine.arguments.count > 1 {
      let state = try JSONDecoder().decode(GameState.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
      let prompt = "Создай полноценное дерево квестов для навыка English A1 A2 B1 B2"
      let focus = AIContext.explicitlyNamedSkills(prompt, state: state).first?.id
      precondition(focus != nil, "English skill resolved from actual user prompt")
      let full = try AIContext.plannerSnapshot(state: state, summary: nil, prompt: prompt, focusSkill: focus, referencedQuests: [], dialogue: [])
      let scoped = try AIContext.plannerSnapshot(state: state, summary: nil, prompt: prompt, focusSkill: focus, referencedQuests: [], dialogue: [], economical: true)
      precondition(scoped.questIDs == Set(state.quests.map(\.id)))
      precondition(scoped.skillIDs == Set(state.skills.map(\.id)))
      print("Real DB: \(state.skills.count) skills, \(state.quests.count) quests; snapshot \(full.data.utf8.count) -> \(scoped.data.utf8.count) bytes; IDs and graph retained")
      let fullRows = try object(Data(full.data.utf8))["ascend_app_data"] as! [String:Any]
      let scopedRows = try object(Data(scoped.data.utf8))["ascend_app_data"] as! [String:Any]
      func graph(_ snapshot: [String:Any]) -> [String:[String]] {
        Dictionary(uniqueKeysWithValues: (snapshot["quests"] as! [[String:Any]]).map { ($0["id"] as! String, $0["dependencies"] as! [String]) })
      }
      precondition(graph(fullRows) == graph(scopedRows), "all actual dependency edges retained")
      precondition(scoped.data.utf8.count < full.data.utf8.count, "focused snapshot actually shrinks the supplied database")
      let tree = try AIContext.compactTreeSnapshot(state: state, summary: nil, focusSkill: focus)
      let packed = try object(Data(tree.data.utf8))["ascend_app_data"] as! [String:Any]
      let rows = packed["quest_rows"] as! [[Any]]
      let columns = packed["quest_columns"] as! [String]
      let idIndex = columns.firstIndex(of: "id")!, depIndex = columns.firstIndex(of: "dependencies")!
      let packedGraph = Dictionary(uniqueKeysWithValues: rows.map { ($0[idIndex] as! String, $0[depIndex] as! [String]) })
      precondition(tree.questIDs == scoped.questIDs && packedGraph == graph(scopedRows), "compact fast graph retains all edges")
      precondition(tree.data.utf8.count < scoped.data.utf8.count, "columnar graph actually reduces input size")
      let selectedQuest = state.quests.first!
      let detail = try AIContext.detailSnapshot(state: state, summary: nil, prompt: selectedQuest.title, quest: selectedQuest, dialogue: [])
      precondition(detail.questIDs.contains(selectedQuest.id) && detail.questIDs.count < state.quests.count)
      print("Fast tree: \(tree.data.utf8.count) bytes (all \(rows.count) quests); single detail: \(detail.data.utf8.count) bytes (\(detail.questIDs.count) quests)")
    }
  }
}
