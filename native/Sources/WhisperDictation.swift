import Foundation
import CryptoKit

// A pinned multilingual model; only the weights are downloaded on the user's consent.
enum WhisperModel {
  static let name = "ggml-large-v3-turbo-q5_0.bin"
  static let digest = "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
  static let remote = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/fb5ed9369c26eaf08392504d8446da431e0fffb9/" + name)!
  static var directory: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("ASCEND/Models", isDirectory: true)
  }
  static var file: URL { directory.appendingPathComponent(name) }
  static var executable: URL? {
    guard let url = Bundle.main.url(forAuxiliaryExecutable: "whisper-cli"),
          FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
    return url
  }
  static let size: Int64 = 574_041_195
  static var installed: Bool { FileManager.default.fileExists(atPath: file.path) }

  static func verify(_ url: URL = file, expectedSize: Int64 = size, expectedDigest: String = digest) async throws -> Bool {
    let check = Task.detached(priority: .utility) {
      let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
      guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
            attributes.fileSize.map(Int64.init) == expectedSize else { return false }
      let handle = try FileHandle(forReadingFrom: url)
      defer { try? handle.close() }
      var hash = SHA256()
      var read: Int64 = 0
      while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
        try Task.checkCancellation()
        read += Int64(chunk.count)
        guard read <= expectedSize else { return false }
        hash.update(data: chunk)
      }
      return read == expectedSize && hash.finalize().map { String(format: "%02x", $0) }.joined() == expectedDigest
    }
    return try await withTaskCancellationHandler(operation: { try await check.value }, onCancel: { check.cancel() })
  }

  static func download(progress: @escaping @Sendable (Double) -> Void) async throws {
    let manager = FileManager.default
    try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let volumeKeys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey]
    for location in [directory, manager.temporaryDirectory] {
      guard let available = try location.resourceValues(forKeys: volumeKeys).volumeAvailableCapacityForImportantUsage,
            available >= size + 96_000_000 else { throw AIProblem("Not enough disk space for Whisper.") }
    }
    let staging = directory.appendingPathComponent(UUID().uuidString + ".download")
    defer { try? manager.removeItem(at: staging) }
    let delegate = WhisperDownloadProgress(progress: progress)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 40
    configuration.timeoutIntervalForResource = 1800
    configuration.httpShouldSetCookies = false
    configuration.urlCredentialStorage = nil
    let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (temporary, response) = try await session.download(from: remote)
    defer { try? manager.removeItem(at: temporary) }
    guard (response as? HTTPURLResponse)?.statusCode == 200,
          response.expectedContentLength < 0 || response.expectedContentLength == size else { throw URLError(.badServerResponse) }
    try manager.moveItem(at: temporary, to: staging)
    guard try await verify(staging) else { throw AIProblem("Whisper model verification failed.") }
    try Task.checkCancellation()
    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
    if installed { _ = try manager.replaceItemAt(file, withItemAt: staging) }
    else { try manager.moveItem(at: staging, to: file) }
  }
}

private final class WhisperDownloadProgress: NSObject, URLSessionDownloadDelegate, Sendable {
  let progress: @Sendable (Double) -> Void
  init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
    let url = request.url
    let host = url?.host ?? ""
    let trusted = host == "huggingface.co" || host == "cas-bridge.xethub.hf.co" || host.hasSuffix(".huggingface.co")
    completionHandler(url?.scheme == "https" && trusted ? request : nil)
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                  totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
    guard totalBytesWritten <= WhisperModel.size,
          totalBytesExpectedToWrite < 0 || totalBytesExpectedToWrite == WhisperModel.size else {
      downloadTask.cancel()
      return
    }
    progress(Double(totalBytesWritten) / Double(WhisperModel.size))
  }
}
