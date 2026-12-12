import AppKit
import Darwin
import Foundation

/// A nested command value encoded on the IPC queue.
struct EngineJSONValue: Sendable {
  let value: any Encodable & Sendable

  func jsonObject() throws -> Any {
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
  }
}

/// A single ordered IPC channel. Pipe waits are bounded and cancellable, including writes.
final class EngineProcess: @unchecked Sendable {
  private let queue = DispatchQueue(label: "dev.ascend.engine", autoreleaseFrequency: .workItem)
  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private let lock = NSLock()
  private var stopped = false
  private var closed = false
  private var buffer = Data()
  private var chunk = [UInt8](repeating: 0, count: 64 * 1024)
  private let decoder = JSONDecoder()
  private let retainedBufferLimit = 1024 * 1024
  private let timeout: TimeInterval
  private let maxResponseBytes: Int

  init(
    executableURL: URL? = nil, arguments: [String]? = nil,
    timeout: TimeInterval = 30, maxResponseBytes: Int = 128 * 1024 * 1024
  ) throws {
    self.timeout = timeout
    self.maxResponseBytes = maxResponseBytes
    process.executableURL =
      executableURL
      ?? Bundle.main.executableURL?.deletingLastPathComponent()
      .appendingPathComponent("ascend-engine")
    if let arguments {
      process.arguments = arguments
    } else {
      let args = CommandLine.arguments
      if let i = args.firstIndex(of: "--data-dir"), args.indices.contains(i + 1) {
        process.arguments = ["--data-dir", args[i + 1]]
      } else if args.contains("--demo") {
        process.arguments = ["--data-dir", NSTemporaryDirectory() + "ASCEND-demo"]
      } else {
        let support = try FileManager.default.url(
          for: .applicationSupportDirectory, in: .userDomainMask,
          appropriateFor: nil, create: true)
        process.arguments = ["--data-dir", support.appendingPathComponent("ASCEND", isDirectory: true).path]
      }
    }
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.standardError
    try process.run()
    for fd in [
      input.fileHandleForWriting.fileDescriptor, output.fileHandleForReading.fileDescriptor,
    ] {
      let flags = fcntl(fd, F_GETFL)
      guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
        shutdown()
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
      }
    }
    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
  }
  private var isStopped: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stopped
  }
  private func unavailable() -> NSError {
    NSError(
      domain: "ASCEND", code: 1,
      userInfo: [NSLocalizedDescriptionKey: "Движок недоступен. Перезапустите ASCEND."])
  }
  private func wait(_ fd: Int32, for events: Int16, until deadline: TimeInterval) throws {
    while true {
      guard !isStopped else { throw unavailable() }
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard remaining > 0 else {
        throw NSError(
          domain: "ASCEND", code: 3,
          userInfo: [NSLocalizedDescriptionKey: "Движок не ответил вовремя. Перезапустите ASCEND."])
      }
      var descriptor = pollfd(fd: fd, events: events, revents: 0)
      let result = poll(&descriptor, 1, Int32(min(100, max(1, remaining * 1000))))
      if result > 0 { return }  // read/write reports EOF, EPIPE, and invalid descriptors below.
      if result < 0 && errno != EINTR {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
      }
    }
  }
  private func exchange<Value: Decodable>(_ frame: Data, decoding: Value.Type) throws -> Value {
    guard process.isRunning, !isStopped else { throw unavailable() }
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    var data = frame
    data.append(10)
    let writeFD = input.fileHandleForWriting.fileDescriptor
    try data.withUnsafeBytes { bytes in
      var offset = 0
      while offset < bytes.count {
        try wait(writeFD, for: Int16(POLLOUT), until: deadline)
        let count = Darwin.write(
          writeFD, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
        if count > 0 {
          offset += count
        } else if count < 0 && (errno == EAGAIN || errno == EINTR) {
          continue
        } else {
          throw unavailable()
        }
      }
    }
    let readFD = output.fileHandleForReading.fileDescriptor
    var searchStart = buffer.startIndex
    while true {
      if let end = buffer[searchStart...].firstIndex(of: 10) {
        guard end - buffer.startIndex <= maxResponseBytes else { throw oversized() }
        let next = buffer.index(after: end)
        let value = try decoder.decode(decoding, from: buffer[..<end])
        if next == buffer.endIndex {
          // Reuse ordinary responses, but release exceptionally large profile buffers.
          buffer.removeAll(keepingCapacity: buffer.count <= retainedBufferLimit)
        } else {
          // Preserve any following frame without retaining a huge preceding response.
          let offset = next - buffer.startIndex
          buffer = buffer.withUnsafeBytes { bytes in
            Data(bytes: bytes.baseAddress!.advanced(by: offset), count: bytes.count - offset)
          }
        }
        return value
      }
      guard buffer.count <= maxResponseBytes else { throw oversized() }
      searchStart = buffer.endIndex
      try wait(readFD, for: Int16(POLLIN), until: deadline)
      let count = chunk.withUnsafeMutableBytes { bytes in
        Darwin.read(readFD, bytes.baseAddress!, bytes.count)
      }
      if count > 0 {
        chunk.withUnsafeBufferPointer { bytes in
          buffer.append(bytes.baseAddress!, count: count)
        }
      } else if count < 0 && (errno == EAGAIN || errno == EINTR) {
        continue
      } else {
        throw unavailable()
      }
    }
  }
  private func oversized() -> NSError {
    NSError(
      domain: "ASCEND", code: 4,
      userInfo: [NSLocalizedDescriptionKey: "Ответ движка слишком большой. Перезапустите ASCEND."])
  }
  func send(_ command: [String: any Sendable], completion: @escaping @MainActor @Sendable (Result<Response, Error>) -> Void) {
    send(command, decoding: Response.self, completion: completion)
  }
  func send<Value: Decodable & Sendable>(
    _ command: [String: any Sendable], decoding _: Value.Type, completion: @escaping @MainActor @Sendable (Result<Value, Error>) -> Void
  ) {
    send(encodedBy: {
      let payload = try command.mapValues { value -> Any in
        if let nested = value as? EngineJSONValue { return try nested.jsonObject() }
        return value
      }
      guard JSONSerialization.isValidJSONObject(payload) else {
        throw NSError(
          domain: "ASCEND", code: 5,
          userInfo: [NSLocalizedDescriptionKey: "Проверьте значения формы"])
      }
      return try JSONSerialization.data(withJSONObject: payload)
    }, decoding: Value.self, completion: completion)
  }

  func send<Value: Decodable & Sendable>(
    encodedBy encode: @escaping @Sendable () throws -> Data, decoding _: Value.Type,
    completion: @escaping @MainActor @Sendable (Result<Value, Error>) -> Void
  ) {
    queue.async { [self] in
      let frame: Data
      do { frame = try encode() }
      catch {
        DispatchQueue.main.async { completion(.failure(error)) }
        return
      }
      // Do not drain an autorelease pool around the returned value. On the CI
      // runner that freed decoder temporaries still referenced by the result
      // and the process died with SIGTRAP.
      let result = Result { try exchange(frame, decoding: Value.self) }
      if case .failure = result { shutdown() }
      DispatchQueue.main.async { completion(result) }
    }
  }
  /// A transport failure may follow a committed write. Wait for the old writer
  /// to exit before opening the same profile. The Store only reloads its state.
  func reopenAfterExit(_ completion: @escaping @MainActor @Sendable (Result<EngineProcess, Error>) -> Void) {
    queue.async { [self] in
      let result = Result {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
          Thread.sleep(forTimeInterval: 0.02)
        }
        guard !process.isRunning else { throw unavailable() }
        return try EngineProcess(executableURL: process.executableURL, arguments: process.arguments,
                                 timeout: timeout, maxResponseBytes: maxResponseBytes)
      }
      DispatchQueue.main.async { completion(result) }
    }
  }
  var transportClosed: Bool { isStopped }

  func shutdown() {
    lock.lock()
    let first = !stopped
    stopped = true
    lock.unlock()
    guard first else { return }
    // Never close an FD underneath poll/read/write: finish the current exchange first.
    queue.async { [self] in self.closeResources() }
  }
  private func closeResources() {
    lock.lock()
    let shouldClose = !closed
    closed = true
    lock.unlock()
    guard shouldClose else { return }
    buffer.removeAll()
    try? input.fileHandleForWriting.close()
    try? output.fileHandleForReading.close()
    let child = process
    DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
      if child.isRunning { child.terminate() }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
      if child.isRunning { _ = Darwin.kill(child.processIdentifier, SIGKILL) }
    }
  }
  deinit {
    lock.lock()
    stopped = true
    let shouldClose = !closed
    closed = true
    lock.unlock()
    guard shouldClose else { return }
    try? input.fileHandleForWriting.close()
    try? output.fileHandleForReading.close()
    if process.isRunning { process.terminate() }
  }
}
