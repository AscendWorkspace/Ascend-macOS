import AVFoundation
import Darwin
import Speech
import SwiftUI

// Microphone audio is only captured after an explicit user action.
@MainActor final class AIVoiceInput: ObservableObject {
  @Published private(set) var active = false
  @Published private(set) var error: String?
  @Published private(set) var systemDictationSuggested = false
  @Published private(set) var downloading = false
  @Published private(set) var downloadProgress = 0.0
  @Published private(set) var transcribing = false
  @Published private(set) var installationComplete = false
  @Published var offerWhisper = false
  @Published var offerAppleCloud = false
  @Published private(set) var checkingWhisper = false
  private var pendingAppleCloud: (() -> Void)?
  private var installTask: Task<Void, Never>?
  private var recordingTimer: Task<Void, Never>?
  private var recorder: AVAudioRecorder?
  private var whisperProcess: Process?
  private var recordingDirectory: URL?
  private var transcriptionCallback: ((String) -> Void)?
  private var engine: AVAudioEngine?
  private var recognizer: SFSpeechRecognizer?
  private var recognition: SFSpeechRecognitionTask?
  private var audioRequest: SFSpeechAudioBufferRecognitionRequest?
  private var generation = UUID()
  private var tapInstalled = false

  private static let preferenceKey = "ai.dictationEngine.v1"
  @Published private(set) var selectedEngine = UserDefaults.standard.string(forKey: "ai.dictationEngine.v1")

  func selectEngine(_ engine: String) {
    guard !busy, engine == "whisper" || engine == "apple" else { return }
    selectedEngine = engine
    UserDefaults.standard.set(engine, forKey: Self.preferenceKey)
    clearError()
  }

  var busy: Bool { active || downloading || transcribing || checkingWhisper || offerWhisper || offerAppleCloud }

  func begin(onText: @escaping (String) -> Void) {
    guard !busy else { return }
    clearError(); installationComplete = false
    transcriptionCallback = onText
    switch UserDefaults.standard.string(forKey: Self.preferenceKey) {
    case "apple": startApple(onText: onText)
    case "whisper": startWhisperOrInstall(onText: onText)
    default: offerWhisper = true
    }
  }

  func chooseWhisper(_ useWhisper: Bool) {
    offerWhisper = false
    guard let callback = transcriptionCallback else { return }
    selectedEngine = useWhisper ? "whisper" : "apple"
    UserDefaults.standard.set(selectedEngine, forKey: Self.preferenceKey)
    if useWhisper { startWhisperOrInstall(onText: callback) }
    else { startApple(onText: callback) }
  }

  func useApple() {
    stop()
    selectedEngine = "apple"
    UserDefaults.standard.set("apple", forKey: Self.preferenceKey)
    clearError()
  }

  func resetPreference() {
    stop()
    selectedEngine = nil
    UserDefaults.standard.removeObject(forKey: Self.preferenceKey)
    clearError()
  }

  private func startWhisperOrInstall(onText: @escaping (String) -> Void, reinstall: Bool = false) {
    guard WhisperModel.executable != nil else {
      fail("Whisper engine is missing. Rebuild ASCEND or use Apple dictation."); return
    }
    if WhisperModel.installed && !reinstall {
      let id = UUID(); generation = id
      checkingWhisper = true
      installTask = Task { [weak self] in
        let valid = (try? await WhisperModel.verify()) == true
        guard let self, self.generation == id, !Task.isCancelled else { return }
        self.checkingWhisper = false; self.installTask = nil
        if valid { self.startWhisper(onText: onText) }
        else { self.startWhisperOrInstall(onText: onText, reinstall: true) }
      }
      return
    }
    let id = UUID(); generation = id
    downloading = true; downloadProgress = 0
    installTask = Task { [weak self] in
      do {
        try await WhisperModel.download { [weak self] fraction in
          Task { @MainActor in
            guard let self, self.generation == id, self.downloading else { return }
            self.downloadProgress = max(self.downloadProgress, fraction)
          }
        }
        guard let self, self.generation == id else { return }
        self.downloading = false; self.installTask = nil
        // Do not turn on the microphone unexpectedly after a long download.
        self.installationComplete = true
        self.transcriptionCallback = nil
      } catch {
        guard let self, self.generation == id else { return }
        self.downloading = false; self.installTask = nil
        self.error = L("Whisper installation failed.") + " " + error.localizedDescription
      }
    }
  }

  private func startWhisper(onText: @escaping (String) -> Void) {
    let id = UUID(); generation = id; active = true
    transcriptionCallback = onText
    Task { [weak self] in
      let permission = await AVCaptureDevice.requestAccess(for: .audio)
      guard let self, self.generation == id else { return }
      guard permission else { self.fail("Microphone permission is required."); return }
      do {
        let folder = try makeRecordingDirectory()
        self.recordingDirectory = folder
        let recorder = try AVAudioRecorder(url: folder.appendingPathComponent("input.wav"), settings: [
          AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
          AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ])
        self.recorder = recorder
        guard recorder.prepareToRecord(), recorder.record() else { self.fail("Microphone is unavailable."); return }
        self.recordingTimer = Task { [weak self] in
          try? await Task.sleep(nanoseconds: 120_000_000_000)
          guard !Task.isCancelled, let self, self.generation == id else { return }
          self.finish()
        }
      } catch { self.fail("Microphone is unavailable.") }
    }
  }

  private func makeRecordingDirectory() throws -> URL {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("ASCEND-voice", isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey]
    for entry in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))) ?? [] {
      guard UUID(uuidString: entry.lastPathComponent) != nil, let info = try? entry.resourceValues(forKeys: keys),
            info.isDirectory == true, info.isSymbolicLink != true,
            let modified = info.contentModificationDate, Date().timeIntervalSince(modified) > 86400 else { continue }
      try? manager.removeItem(at: entry)
    }
    let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return folder
  }

  func finish() {
    guard active else { return }
    if let request = audioRequest {
      recordingTimer?.cancel()
      engine?.stop()
      if tapInstalled { engine?.inputNode.removeTap(onBus: 0); tapInstalled = false }
      request.endAudio()
      active = false; transcribing = true
      let id = generation
      recordingTimer = Task { [weak self] in
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        guard !Task.isCancelled, let self, self.generation == id else { return }
        self.stop()
      }
      return
    }
    guard let recorder, let folder = recordingDirectory, let executable = WhisperModel.executable else {
      stop(); return
    }
    let duration = recorder.currentTime
    recorder.stop(); self.recorder = nil; recordingTimer?.cancel(); recordingTimer = nil
    active = false
    guard duration >= 0.25 else { stop(); return }
    transcribing = true
    let id = generation
    let audio = folder.appendingPathComponent("input.wav")
    let preparation = Task.detached(priority: .userInitiated) { try WhisperAudio.prepare(audio, directory: folder) }
    installTask = Task { [weak self] in
      do {
        let inputs = try await withTaskCancellationHandler(operation: { try await preparation.value }, onCancel: { preparation.cancel() })
        guard let self, self.generation == id, !Task.isCancelled else { return }
        self.installTask = nil
        self.launchWhisper(executable: executable, inputs: inputs, folder: folder, id: id)
      } catch {
        if let self, self.generation == id { self.fail("Whisper transcription failed.") }
      }
    }
  }

  private func launchWhisper(executable: URL, inputs: [URL], folder: URL, id: UUID) {
    let outputs = inputs.indices.map { folder.appendingPathComponent("result-\($0)") }
    let process = Process()
    process.executableURL = executable
    process.arguments = ["-m", WhisperModel.file.path, "-l", "auto", "-otxt", "-nt"]
      + zip(inputs, outputs).flatMap { ["-f", $0.0.path, "-of", $0.1.path] }
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.terminationHandler = { [weak self] finished in
      let status = finished.terminationStatus
      Task { @MainActor in
        defer { try? FileManager.default.removeItem(at: folder) }
        guard let self, self.generation == id else { return }
        self.recordingTimer?.cancel(); self.recordingTimer = nil
        self.whisperProcess = nil; self.recordingDirectory = nil; self.transcribing = false
        let texts = outputs.compactMap { try? String(contentsOf: $0.appendingPathExtension("txt"), encoding: .utf8) }
        if status == 0, texts.count == outputs.count {
          let text = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
          if !text.isEmpty { self.transcriptionCallback?(text) }
        } else { self.error = L("Whisper transcription failed.") }
        self.transcriptionCallback = nil
      }
    }
    do {
      try process.run()
      whisperProcess = process
      recordingTimer = Task { [weak self] in
        try? await Task.sleep(nanoseconds: 90_000_000_000)
        guard !Task.isCancelled, let self, self.generation == id else { return }
        self.fail("Whisper transcription timed out.")
      }
    }
    catch { self.fail("Whisper transcription failed.") }
  }

  private func startApple(onText: @escaping (String) -> Void) {
    let locale = AppLanguage.current.locale
    guard !active else { return }
    let id = UUID(); generation = id
    active = true; clearError()
    Task { [weak self] in
      let permission = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
        SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
      }
      guard let self, self.generation == id else { return }
      guard permission == .authorized else { self.fail("Speech recognition permission is required.", suggestSystem: true); return }
      let microphone = await AVCaptureDevice.requestAccess(for: .audio)
      guard self.generation == id else { return }
      guard microphone else { self.fail("Microphone permission is required."); return }
      // Apple Speech needs a locale. Prefer the app language, then macOS languages.
      let preferred = [locale] + Locale.preferredLanguages.map { Locale(identifier: $0) }
      let supported = SFSpeechRecognizer.supportedLocales()
      var used = Set<String>()
      let candidates = preferred.flatMap { wanted -> [Locale] in
        supported.filter { $0.language.languageCode == wanted.language.languageCode }.sorted {
          if $0 == wanted { return $1 != wanted }
          if $1 == wanted { return false }
          return $0.identifier < $1.identifier
        }
      }.filter { used.insert($0.identifier).inserted }
        .compactMap { wanted -> SFSpeechRecognizer? in
          guard let recognizer = SFSpeechRecognizer(locale: wanted),
                recognizer.locale.language.languageCode == wanted.language.languageCode else { return nil }
          return recognizer
        }
      guard !candidates.isEmpty else {
        self.fail("Speech recognition does not support this language on this Mac.", suggestSystem: true); return
      }
      // Availability may briefly be false when the speech service starts.
      var available = candidates.first(where: { $0.isAvailable })
      for _ in 0..<8 where available == nil {
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard self.generation == id else { return }
        available = candidates.first(where: { $0.isAvailable })
      }
      guard let recognizer = available else {
        self.fail("Speech recognition is temporarily unavailable for this language.", suggestSystem: true); return
      }
      if recognizer.supportsOnDeviceRecognition {
        self.recordApple(recognizer, onText: onText, id: id)
      } else {
        self.pendingAppleCloud = { [weak self] in self?.recordApple(recognizer, onText: onText, id: id) }
        self.offerAppleCloud = true
      }
    }
  }

  func chooseAppleCloud(_ allow: Bool) {
    let action = pendingAppleCloud
    pendingAppleCloud = nil; offerAppleCloud = false
    if allow { action?() } else { stop() }
  }

  private func recordApple(_ recognizer: SFSpeechRecognizer, onText: @escaping (String) -> Void, id: UUID) {
    guard generation == id else { return }
    let engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else { self.fail("Microphone is unavailable."); return }
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
    self.engine = engine; self.audioRequest = request; self.recognizer = recognizer
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
    self.tapInstalled = true
    self.recognition = recognizer.recognitionTask(with: request) { [weak self] result, failure in
      let text = result?.bestTranscription.formattedString
      let final = result?.isFinal == true
      let message = failure?.localizedDescription
      Task { @MainActor in
        guard let self, self.generation == id else { return }
        if let text { onText(text) }
        if final { self.stop() }
        else if let message { self.error = message; self.systemDictationSuggested = true; self.stop() }
      }
    }
    do { engine.prepare(); try engine.start() }
    catch { self.fail("Microphone is unavailable.") }
    recordingTimer = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 60_000_000_000)
      guard !Task.isCancelled, let self, self.generation == id else { return }
      self.finish()
    }
  }
  func clearError() { error = nil; systemDictationSuggested = false }
  private func fail(_ message: String, suggestSystem: Bool = false) {
    error = L(message); systemDictationSuggested = suggestSystem; stop()
  }
  func stop() {
    generation = UUID()
    installationComplete = false
    installTask?.cancel(); installTask = nil; downloading = false; checkingWhisper = false
    recordingTimer?.cancel(); recordingTimer = nil
    recorder?.stop(); recorder = nil
    if let process = whisperProcess, process.isRunning {
      process.terminate()
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      }
    }
    else if let folder = recordingDirectory { try? FileManager.default.removeItem(at: folder) }
    whisperProcess = nil; recordingDirectory = nil; transcribing = false
    transcriptionCallback = nil; offerWhisper = false; offerAppleCloud = false; pendingAppleCloud = nil
    engine?.stop()
    if tapInstalled { engine?.inputNode.removeTap(onBus: 0); tapInstalled = false }
    audioRequest?.endAudio()
    recognition?.cancel()
    recognition = nil; recognizer = nil; audioRequest = nil; engine = nil; active = false
  }
}
