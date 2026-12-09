import Foundation

final class AINoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

struct AIHTTPFailure: LocalizedError {
  let status: Int
  let code: String?
  let parameter: String?
  var summaryRejected: Bool { [400, 422].contains(status) && parameter?.hasPrefix("reasoning.summary") == true }
  var reasonRejected: Bool { status == 400 && parameter?.hasPrefix("reasoning") == true }
  var cacheOptionsRejected: Bool { [400, 422].contains(status) && (parameter?.contains("prompt_cache") == true || code?.contains("prompt_cache") == true || (code == "unsupported_parameter" && parameter?.hasPrefix("input") == true)) }
  var routingSchemaRejected: Bool { [400, 422].contains(status) && (parameter?.hasPrefix("text") == true || code == "unsupported_response_format") }
  var modelUnavailable: Bool { status == 404 || ["model_not_found", "unsupported_model", "model_not_available"].contains(code ?? "") }
  var errorDescription: String? {
    if modelUnavailable { return L("The selected AI model is unavailable.") }
    if reasonRejected { return L("The AI model rejected the reasoning level.") }
    switch status {
    case 401: return L("Reconnect ChatGPT in Settings. Your local conversation is preserved.")
    case 403: return L("AI access denied. Check account permissions and availability.")
    case 429: return L("AI usage limit reached. Try again later.")
    case 500...599: return L("AI provider is temporarily unavailable.")
    default: return L("AI request failed.") + " (HTTP \(status))"
    }
  }
}

struct AITransport: Sendable {
  let session: URLSession

  init(session override: URLSession? = nil, routing: Bool = false) {
    if let override { session = override; return }
    let configuration = URLSessionConfiguration.ephemeral
    // Reuse a single native URLSession for model calls and connections.
    configuration.timeoutIntervalForRequest = routing ? 30 : 300
    configuration.timeoutIntervalForResource = routing ? 60 : 1200
    configuration.httpShouldSetCookies = false
    configuration.urlCache = nil
    configuration.urlCredentialStorage = nil
    session = URLSession(configuration: configuration, delegate: AINoRedirect(), delegateQueue: nil)
  }

  private func request(_ path: String, token: String) -> URLRequest {
    var request = URLRequest(url: URL(string: "https://api.openai.com/v1/" + path)!)
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    return request
  }

  func models(token: String, oauth: Bool) async throws -> [AIModel] {
    let (bytes, response) = try await session.bytes(for: request("models", token: token))
    defer { bytes.task.cancel() }
    let http = try await Self.check(response, bytes: bytes)
    guard http.mimeType == "application/json" else { throw AIProblem("Invalid AI response.") }
    var data = Data()
    for try await byte in bytes {
      guard data.count < 4_000_000 else { throw AIProblem("AI response is too long.") }
      data.append(byte)
    }
    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let rows = object[oauth ? "models" : "data"] as? [[String: Any]] else { throw AIProblem("Invalid AI response.") }
    var seen = Set<String>()
    return rows.compactMap { row in
      guard !oauth || row["visibility"] as? String == "list",
            let id = row[oauth ? "slug" : "id"] as? String, seen.insert(id).inserted else { return nil }
      let advertised = (row["supported_reasoning_levels"] as? [[String: Any]])?.compactMap { $0["effort"] as? String }
        ?? row["supported_reasoning_levels"] as? [String]
      let model = AIModel(id: id, name: row["display_name"] as? String ?? id,
                          reasoningLevels: aiReasoningLevels(model: id, advertised: advertised))
      return aiModelFamily(model) == nil ? nil : model
    }
  }

  func responseRequest(token: String, model: AIModel, oauth: Bool, instructions: String, input: [[String: String]],
                reasoning: String, tool: AIQuestPermissions?, outputLimit: Int, routingSchema: Bool = false,
                explicitCache: Bool = false, sharedPrefixAt: Int? = nil, reasoningSummary: Bool = true) throws -> URLRequest {
    // Recheck the family at the network boundary, including classification and retry.
    guard aiModelFamily(model) != nil else { throw AIProblem("No Luna or Terra models are available.") }
    var request = request("responses", token: token)
    request.timeoutInterval = session.configuration.timeoutIntervalForRequest
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    request.httpBody = try AIRequestWire.body(model: model, oauth: oauth, instructions: instructions,
      input: input, reasoning: reasoning, tool: tool, outputLimit: outputLimit,
      routingSchema: routingSchema, explicitCache: explicitCache, sharedPrefixAt: sharedPrefixAt, reasoningSummary: reasoningSummary)
    return request
  }

  func response(token: String, model: AIModel, oauth: Bool, instructions: String, input: [[String: String]],
                reasoning: String, tool: AIQuestPermissions?, outputLimit: Int, routingSchema: Bool = false,
                explicitCache: Bool = false, sharedPrefixAt: Int? = nil, reasoningSummary: Bool = true, onProgress: (@Sendable (AIStreamProgress) async -> Void)? = nil) async throws -> AIStreamParser {
    let request = try responseRequest(token: token, model: model, oauth: oauth, instructions: instructions,
      input: input, reasoning: reasoning, tool: tool, outputLimit: outputLimit, routingSchema: routingSchema, explicitCache: explicitCache, sharedPrefixAt: sharedPrefixAt, reasoningSummary: reasoningSummary)
    let (bytes, response) = try await session.bytes(for: request)
    defer { bytes.task.cancel() }
    let http = try await Self.check(response, bytes: bytes)
    var decoder = try AIResponseBodyDecoder(mimeType: http.mimeType, status: http.statusCode, oauth: oauth)
    var received = 0
    var reported = 0
    var nextReport = Date.distantPast
    for try await byte in bytes {
      received += 1
      if received & 4095 == 0 { try Task.checkCancellation() }
      try decoder.consume(byte)
      if decoder.completed { break }
      // SSE events finish on newline; no UI invalidation per network byte.
      if (byte == 10 || byte == 13), let onProgress,
         decoder.progress.revision != reported, Date() >= nextReport {
        let progress = decoder.progress
        reported = progress.revision
        nextReport = Date().addingTimeInterval(0.15)
        await onProgress(progress)
      }
    }
    try Task.checkCancellation()
    let result = try decoder.finish()
    if let onProgress { await onProgress(result.progress) }
    return result
  }

  private static func check(_ response: URLResponse, bytes: URLSession.AsyncBytes) async throws -> HTTPURLResponse {
    guard let http = response as? HTTPURLResponse else { throw AIProblem("Invalid AI response.") }
    guard !(200..<300).contains(http.statusCode) else { return http }
    var data = Data()
    for try await byte in bytes {
      data.append(byte)
      if data.count >= 32_768 { break }
    }
    let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    let detail = root?["error"] as? [String: Any]
    throw AIHTTPFailure(status: http.statusCode, code: detail?["code"] as? String, parameter: detail?["param"] as? String)
  }

}
