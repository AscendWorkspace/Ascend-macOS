import AppKit
import CryptoKit
import Foundation
import Network
import Security

private let aiResource = "https://api.openai.com/v1"
private let aiIssuer = "https://auth.openai.com"

struct ChatGPTCredentials: Codable, Sendable {
  var clientID: String
  var subject: String
  var email: String
  var accessToken: String
  var refreshToken: String
  var idToken: String
  var expires: Date
  var scope: String
  var authorized: Bool { !accessToken.isEmpty && scope.split(separator: " ").contains("chatgpt.tokens.use.direct") }
}

struct ChatGPTOAuthError: LocalizedError {
  let status: Int
  let code: String?
  var terminal: Bool { [400, 401, 403].contains(status) && ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused", "invalid_token"].contains(code ?? "") }
  var errorDescription: String? { L(terminal ? "Reconnect ChatGPT in Settings. Your local conversation is preserved." : "ChatGPT authorization failed.") }
}

struct AIKeychain {
  private static func query(_ name: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "ASCEND.AI",
     kSecAttrAccount as String: name]
  }
  static func read(_ name: String) throws -> Data? {
    var q = query(name)
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = item as? Data else { throw AIProblem("Cannot access Keychain.") }
    return data
  }
  static func save(_ name: String, data: Data) throws {
    let q = query(name)
    let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if status == errSecItemNotFound {
      var item = q
      item[kSecValueData as String] = data
      guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw AIProblem("Cannot save to Keychain.") }
    } else if status != errSecSuccess { throw AIProblem("Cannot save to Keychain.") }
  }
  static func remove(_ name: String) throws {
    let status = SecItemDelete(query(name) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw AIProblem("Cannot access Keychain.") }
  }
}

// A fresh loopback-only listener per attempt. Invalid requests cannot consume the callback.
// Mutable listener state is accessed only on queue, including stream setup and teardown.
private final class OAuthLoopback: @unchecked Sendable {
  enum Event: Sendable { case ready(UInt16), callback([String: String]) }
  private let listener: NWListener
  private let queue = DispatchQueue(label: "ascend.ai.oauth")
  private let state: String
  private var connections: [NWConnection] = []
  private var continuation: AsyncThrowingStream<Event, Error>.Continuation?
  init(state: String) throws {
    self.state = state
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
  }
  func events() -> AsyncThrowingStream<Event, Error> {
    AsyncThrowingStream { continuation in
      continuation.onTermination = { [weak self] _ in self?.stop() }
      queue.async { [self] in
        self.continuation = continuation
        self.listener.stateUpdateHandler = { [weak self] status in
          guard let self else { return }
          switch status {
          case .ready:
            if let port = self.listener.port { continuation.yield(.ready(port.rawValue)) }
            else { continuation.finish(throwing: AIProblem("Cannot start sign-in listener.")) }
          case .failed: continuation.finish(throwing: AIProblem("Cannot start sign-in listener."))
          default: break
          }
        }
        self.listener.newConnectionHandler = { [weak self] connection in
          guard let self, self.connections.count < 16 else { connection.cancel(); return }
          self.connections.append(connection)
          connection.start(queue: self.queue)
          self.read(connection, buffer: Data())
          self.queue.asyncAfter(deadline: .now() + 10) { [weak self, weak connection] in
            if let connection { self?.close(connection) }
          }
        }
        self.listener.start(queue: self.queue)
        self.queue.asyncAfter(deadline: .now() + 180) { [weak self] in
          self?.continuation?.finish(throwing: AIProblem("ChatGPT sign-in timed out."))
        }
      }
    }
  }
  private func close(_ connection: NWConnection) {
    connection.cancel()
    connections.removeAll { $0 === connection }
  }
  private func read(_ connection: NWConnection, buffer: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
      guard let self else { connection.cancel(); return }
      var received = buffer
      if let data { received.append(data) }
      guard received.count <= 16_384, error == nil else { self.close(connection); return }
      if let end = received.range(of: Data("\r\n\r\n".utf8)) {
        let header = String(data: received[..<end.lowerBound], encoding: .utf8) ?? ""
        let lines = header.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        let host = hosts.first.map { $0.dropFirst(5).trimmingCharacters(in: .whitespaces) }
        let port = self.listener.port?.rawValue ?? 0
        let validRequest = parts.count == 3 && parts[0] == "GET" && parts[2] == "HTTP/1.1"
          && hosts.count == 1 && host == "127.0.0.1:\(port)"
        let values = validRequest ? aiCallback(String(parts[1]), state: self.state) : nil
        let body = values == nil ? "Invalid callback." : "Authorization received. Return to ASCEND."
        let response = "HTTP/1.1 \(values == nil ? "400 Bad Request" : "200 OK")\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
          self?.close(connection)
          if let values { self?.continuation?.yield(.callback(values)); self?.continuation?.finish() }
        })
      } else if done { self.close(connection) }
      else { self.read(connection, buffer: received) }
    }
  }
  func stop() {
    queue.async { [self] in
      listener.cancel()
      connections.forEach { $0.cancel() }
      connections.removeAll()
      continuation?.finish()
      continuation = nil
    }
  }
}

private struct OIDCTokens: Decodable {
  let access_token: String
  let refresh_token: String?
  let id_token: String?
  let expires_in: Double
  let scope: String?
  let token_type: String
}

@MainActor final class ChatGPTAuth {
  private let session: URLSession
  init(session: URLSession) {
    // OAuth responses are small, finite resources. They must not inherit the
    // streaming transport's twenty-minute resource timeout when quit drains a
    // token rotation. Copying preserves injected URLProtocol test fixtures.
    let configuration = session.configuration
    configuration.timeoutIntervalForRequest = min(configuration.timeoutIntervalForRequest, 30)
    configuration.timeoutIntervalForResource = min(configuration.timeoutIntervalForResource, 30)
    self.session = URLSession(configuration: configuration, delegate: AINoRedirect(), delegateQueue: nil)
  }
  isolated deinit { session.invalidateAndCancel() }
  private func random() throws -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
      throw AIProblem("Cannot generate sign-in credentials.")
    }
    return aiBase64URL(Data(bytes))
  }
  private func hostID() -> String {
    if let id = UserDefaults.standard.string(forKey: "ai.hostID") { return id }
    let id = "urn:uuid:" + UUID().uuidString.lowercased()
    UserDefaults.standard.set(id, forKey: "ai.hostID")
    return id
  }
  private func checkedData(_ request: URLRequest) async throws -> Data {
    var request = request
    request.timeoutInterval = min(request.timeoutInterval, session.configuration.timeoutIntervalForRequest)
    let (bytes, response) = try await session.bytes(for: request)
    defer { bytes.task.cancel() }
    guard let http = response as? HTTPURLResponse else { throw AIProblem("Invalid authorization response.") }
    var data = Data()
    for try await byte in bytes {
      guard data.count < 262_144 else { throw AIProblem("Invalid authorization response.") }
      data.append(byte)
    }
    guard (200..<300).contains(http.statusCode) else {
      let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      let code = object?["error"] as? String
      throw ChatGPTOAuthError(status: http.statusCode, code: code.flatMap { $0.count <= 100 ? $0 : nil })
    }
    return data
  }
  private func json(_ url: URL) async throws -> [String: Any] {
    let data = try await checkedData(URLRequest(url: url))
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw AIProblem("Invalid authorization response.")
    }
    return object
  }
  private func discovery() async throws -> [String: Any] {
    let value = try await json(URL(string: aiIssuer + "/.well-known/openid-configuration")!)
    guard value["issuer"] as? String == aiIssuer else { throw AIProblem("Invalid authorization issuer.") }
    return value
  }
  private func issuerURL(_ value: Any?) throws -> URL {
    guard let string = value as? String, let url = URL(string: string), url.scheme == "https",
          url.host == "auth.openai.com", url.user == nil, url.password == nil, url.port == nil else {
      throw AIProblem("Invalid authorization endpoint.")
    }
    return url
  }
  private func tokens(_ fields: [String: String]) async throws -> OIDCTokens {
    var request = URLRequest(url: URL(string: aiIssuer + "/api/accounts/oauth/token")!)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.httpBody = aiForm(fields)
    let result = try JSONDecoder().decode(OIDCTokens.self, from: await checkedData(request))
    guard result.token_type.lowercased() == "bearer", !result.access_token.isEmpty,
          result.access_token.utf8.count <= 32_768,
          result.expires_in.isFinite, (1...31_536_000).contains(result.expires_in) else { throw AIProblem("Invalid authorization response.") }
    return result
  }
  func signIn(previous: ChatGPTCredentials?) async throws -> ChatGPTCredentials {
    let state = try random(), nonce = try random(), verifier = try random()
    let listener = try OAuthLoopback(state: state)
    defer { listener.stop() }
    var redirect: String?
    for try await event in listener.events() {
      try Task.checkCancellation()
      switch event {
      case .ready(let port):
        let callback = "http://127.0.0.1:\(port)/auth/callback"
        redirect = callback
        var fields = ["client_id": previous?.clientID ?? "dynamic_agent_client", "ext_agent_host_id": hostID(),
          "response_type": "code", "redirect_uri": callback,
          "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
          "resource": aiResource, "state": state, "nonce": nonce, "code_challenge_method": "S256",
          "code_challenge": aiBase64URL(Data(SHA256.hash(data: Data(verifier.utf8))))]
        if previous?.authorized == false { fields["prompt"] = "consent" }
        if let previous {
          if !previous.idToken.isEmpty { fields["id_token_hint"] = previous.idToken }
          if !previous.email.isEmpty { fields["login_hint"] = previous.email }
        } else { fields["agent_name_hint"] = "ASCEND" }
        var url = URLComponents(string: aiIssuer + "/api/accounts/authorize")!
        url.percentEncodedQuery = String(data: aiForm(fields), encoding: .utf8)
        guard let address = url.url, NSWorkspace.shared.open(address) else { throw AIProblem("Cannot open browser.") }
      case .callback(let values):
        guard values["error"] == nil, let code = values["code"], !code.isEmpty, let redirect else {
          throw AIProblem("ChatGPT sign-in was declined.")
        }
        guard let client = previous?.clientID ?? values["client_id"], client.hasPrefix("oaiapp_"),
              client.utf8.count <= 120, client.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45 }),
              values["client_id"] == nil || values["client_id"] == client else { throw AIProblem("Invalid client registration.") }
        let result = try await tokens(["grant_type": "authorization_code", "client_id": client, "code": code,
          "code_verifier": verifier, "redirect_uri": redirect, "resource": aiResource])
        guard let id = result.id_token else {
          throw AIProblem("ChatGPT plan permission was not granted.")
        }
        let identity = try await validate(id, client: client, nonce: nonce)
        guard previous == nil || previous?.subject == identity.subject else { throw AIProblem("ChatGPT account does not match.") }
        return ChatGPTCredentials(clientID: client, subject: identity.subject, email: identity.email,
          accessToken: result.access_token, refreshToken: result.refresh_token ?? "", idToken: id,
          expires: Date().addingTimeInterval(result.expires_in), scope: result.scope ?? "")
      }
    }
    throw AIProblem("ChatGPT sign-in was cancelled.")
  }
  func refresh(_ old: ChatGPTCredentials) async throws -> ChatGPTCredentials {
    let result = try await tokens(["grant_type": "refresh_token", "client_id": old.clientID,
      "refresh_token": old.refreshToken, "resource": aiResource])
    var next = old
    next.accessToken = result.access_token
    next.refreshToken = result.refresh_token ?? old.refreshToken
    next.expires = Date().addingTimeInterval(result.expires_in)
    next.scope = result.scope ?? old.scope
    if let id = result.id_token {
      let identity = try await validate(id, client: old.clientID, nonce: nil)
      guard identity.subject == old.subject else { throw AIProblem("ChatGPT account does not match.") }
      next.idToken = id
      next.email = identity.email
    }
    guard next.authorized, !next.refreshToken.isEmpty else { throw ChatGPTOAuthError(status: 403, code: "invalid_grant") }
    return next
  }
  func revoke(_ credentials: ChatGPTCredentials) async throws {
    let endpoint = try issuerURL(try await discovery()["revocation_endpoint"])
    var request = URLRequest(url: endpoint)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.httpBody = aiForm(["token": credentials.refreshToken, "token_type_hint": "refresh_token", "client_id": credentials.clientID])
    _ = try await checkedData(request)
  }
  // RFC 7517 RSA modulus/exponent -> DER RSAPublicKey for Security.framework.
  private func der(_ tag: UInt8, _ body: Data) -> Data {
    var data = Data([tag])
    if body.count < 128 { data.append(UInt8(body.count)) }
    else {
      var length = body.count, bytes: [UInt8] = []
      while length > 0 { bytes.insert(UInt8(length & 255), at: 0); length >>= 8 }
      data.append(0x80 | UInt8(bytes.count)); data.append(contentsOf: bytes)
    }
    data.append(body)
    return data
  }
  private func integer(_ data: Data) -> Data {
    var unsigned = Data(data.drop(while: { $0 == 0 }))
    if unsigned.isEmpty || unsigned.first! & 0x80 != 0 { unsigned.insert(0, at: 0) }
    return der(0x02, unsigned)
  }
  private func validate(_ token: String, client: String, nonce: String?) async throws -> (subject: String, email: String) {
    guard token.utf8.count <= 32_768 else { throw AIProblem("Invalid ChatGPT identity token.") }
    let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    guard parts.count == 3, let headerData = aiDecodeBase64URL(parts[0]), let payloadData = aiDecodeBase64URL(parts[1]),
          let signature = aiDecodeBase64URL(parts[2]),
          let header = try JSONSerialization.jsonObject(with: headerData) as? [String: Any],
          let claims = try JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
          header["alg"] as? String == "RS256", let kid = header["kid"] as? String else {
      throw AIProblem("Invalid ChatGPT identity token.")
    }
    let jwksURL = try issuerURL(try await discovery()["jwks_uri"])
    let keys = try await json(jwksURL)["keys"] as? [[String: Any]] ?? []
    guard let jwk = keys.first(where: { $0["kid"] as? String == kid && $0["kty"] as? String == "RSA"
            && ($0["alg"] == nil || $0["alg"] as? String == "RS256")
            && ($0["use"] == nil || $0["use"] as? String == "sig") }),
          let n = (jwk["n"] as? String).flatMap(aiDecodeBase64URL),
          let e = (jwk["e"] as? String).flatMap(aiDecodeBase64URL), (256...512).contains(n.count), (1...8).contains(e.count),
          let key = SecKeyCreateWithData(der(0x30, integer(n) + integer(e)) as CFData,
            [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil),
          SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256,
            Data((parts[0] + "." + parts[1]).utf8) as CFData, signature as CFData, nil) else {
      throw AIProblem("Invalid ChatGPT identity signature.")
    }
    let audiences = (claims["aud"] as? [String]) ?? (claims["aud"] as? String).map { [$0] } ?? []
    let now = Date().timeIntervalSince1970
    guard claims["iss"] as? String == aiIssuer, audiences.contains(client),
          (audiences.count == 1 && claims["azp"] == nil) || claims["azp"] as? String == client,
          let exp = claims["exp"] as? Double, exp.isFinite, exp > now,
          let issued = claims["iat"] as? Double, issued.isFinite, issued <= now + 60,
          claims["nbf"] == nil || (claims["nbf"] as? Double).map({ $0.isFinite && $0 <= now + 60 }) == true,
          nonce == nil || claims["nonce"] as? String == nonce,
          let sub = claims["sub"] as? String, !sub.isEmpty else { throw AIProblem("Invalid ChatGPT identity token.") }
    return (sub, claims["email"] as? String ?? "")
  }
}
