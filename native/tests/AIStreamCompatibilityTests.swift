import Foundation

// Portable regression tests for the terminal metadata-only format used by ChatGPT.
@main struct AIStreamCompatibilityTests {
  static func event(_ type: String, _ fields: [String: Any] = [:]) -> [String: Any] {
    fields.merging(["type": type]) { _, type in type }
  }
  static func parse(_ events: [[String: Any]], oauth: Bool, newline: String = "\n") throws -> AIStreamParser {
    var decoder = AILineDecoder()
    var parser = AIStreamParser(oauthCompatibility: oauth)
    for event in events {
      let json = String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)
      let wire = "event: " + (event["type"] as! String) + newline + "data: " + json + newline + newline
      for byte in wire.utf8 {
        if let line = try decoder.consume(byte) { try parser.consume(line) }
      }
    }
    _ = try parser.finish()
    return parser
  }
  static func reject(_ events: [[String: Any]], oauth: Bool = true) throws {
    do { _ = try parse(events, oauth: oauth); preconditionFailure("Accepted invalid stream") }
    catch is AIProblem {}
  }
  static func main() throws {
    precondition(AIActivityPhase.reasoning.title(language: .english) == "Thinking…")
    precondition(AIActivityPhase.composingPlan.title(language: .russian) == "Подготовка плана квестов…")
    precondition(AIActivityPhase.stopped.title(language: .english) == "Request stopped")
    let created = event("response.created", ["response": ["id": "resp_test"]])
    let done = event("response.completed", ["response": ["id": "resp_test"]])
    let message: [String: Any] = ["id": "msg_1", "type": "message", "role": "assistant", "content": [["type": "output_text", "text": "Квесты SQL"]]]
    let item = event("response.output_item.done", ["item": message])
    let added = event("response.output_item.added", ["item": ["id": "msg_1", "type": "message"]])
    let delta = event("response.output_text.delta", ["delta": "Квесты SQL"])
    let reasoning = event("response.output_item.done", ["item": ["id": "rs_1", "type": "reasoning", "summary": []]])
    for newline in ["\n", "\r\n", "\r"] {
      for output: Any in [NSNull(), []] {
        let terminal = event("response.completed", ["response": ["id": "resp_test", "status": "completed", "output": output]])
        let result = try parse([created, reasoning, added, delta, item, terminal], oauth: true, newline: newline)
        precondition(result.text == "Квесты SQL" && !result.hasQuestOperation)
      }
      let result = try parse([created, item, done], oauth: true, newline: newline)
      precondition(result.text == "Квесты SQL")
    }
    let strictMessage = message.merging(["status": "completed"]) { _, status in status }
    let strictDone = event("response.completed", ["response": ["id": "resp_test", "status": "completed", "output": [strictMessage]]])
    for mime in [nil, "text/plain", "application/octet-stream", "application/json"] as [String?] {
      let full = String(decoding: try JSONSerialization.data(withJSONObject: strictDone), as: UTF8.self)
      var decoder = try AIResponseBodyDecoder(mimeType: mime, status: 200, oauth: false)
      for byte in ("data: " + full + "\n\n").utf8 { try decoder.consume(byte) }
      let parsed = try decoder.finish()
      precondition(parsed.text == "Квесты SQL")
      var partial = try AIResponseBodyDecoder(mimeType: mime, status: 200, oauth: false)
      for byte in ("data: " + full).utf8 { try partial.consume(byte) }
      do { _ = try partial.finish(); preconditionFailure("Accepted unfinished fallback frame") } catch is AIProblem {}
    }
    let standard = try parse([created, strictDone], oauth: false)
    precondition(standard.text == "Квесты SQL")
    let noDuplicate = try parse([created, item, strictDone], oauth: true)
    precondition(noDuplicate.text == "Квесты SQL")
    let args = #"{"creates":[],"updates":[],"deletes":["quest1"]}"#
    let call: [String: Any] = ["type": "function_call", "name": "propose_quest_plan", "namespace": "ascend", "call_id": "call_1", "arguments": args]
    let callDone = event("response.output_item.done", ["item": call, "output_index": 0])
    let plan = try parse([created, callDone, done], oauth: true)
    precondition(plan.batch?.deletes == ["quest1"] && plan.hasQuestOperation)
    let call2 = call.merging(["call_id": "call_2"]) { _, id in id }
    let multiple = try parse([created, callDone, event("response.output_item.done", ["item": call2, "output_index": 1]), done], oauth: true)
    precondition(multiple.planError != nil && multiple.batch == nil)
    try reject([created, item, done], oauth: false)
    try reject([created, item]) // No terminal event.
    try reject([created, delta, done]) // Deltas alone never authorize a result.
    try reject([created, added, done]) // Unfinished item.
    try reject([created, item, item, done])
    try reject([created, item, event("response.completed")])
    try reject([created, item, event("response.completed", ["response": ["id": "other"]])])
    try reject([created, item, event("response.completed", ["response": ["id": "resp_test", "status": "incomplete"]])])
    try reject([created, item, event("response.completed", ["response": ["id": "resp_test", "output": "invalid"]])])
    let unknown = call.merging(["name": "delete_skill"]) { _, name in name }
    try reject([created, event("response.output_item.done", ["item": unknown]), done])
    try reject([created, item, event("response.failed", ["response": ["id": "resp_test"]])])
    print("AI stream compatibility tests passed (OAuth metadata completion, full API output, plans, UTF-8, invalid streams)")
  }
}
