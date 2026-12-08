import AVFoundation
import Foundation

// Language detection runs per phrase while the CLI keeps one loaded model for all files.
enum WhisperAudio {
  static let sampleRate = 16_000

  static func phrases(_ samples: UnsafeBufferPointer<Int16>) -> [Range<Int>] {
    let frame = sampleRate / 50
    let minimumPhrase = sampleRate * 6 / 5
    let minimumPause = sampleRate * 18 / 100
    var segments: [Range<Int>] = []
    var start = 0
    var silence: Int?
    for index in stride(from: 0, to: samples.count, by: frame) {
      let end = min(index + frame, samples.count)
      let energy = samples[index..<end].reduce(0.0) { total, sample in total + Double(sample) * Double(sample) }
      let quiet = energy <= Double(end - index) * 430 * 430
      if quiet {
        if silence == nil { silence = index }
        continue
      }
      if let pause = silence, index - pause >= minimumPause {
        let middle = pause + (index - pause) / 2
        if middle - start >= minimumPhrase, samples.count - middle >= minimumPhrase {
          segments.append(start..<middle)
          start = middle
          if segments.count == 7 { break }
        }
      }
      silence = nil
    }
    if start < samples.count { segments.append(start..<samples.count) }
    return segments
  }

  static func prepare(_ audio: URL, directory: URL) throws -> [URL] {
    try Task.checkCancellation()
    let file = try AVAudioFile(forReading: audio, commonFormat: .pcmFormatInt16, interleaved: true)
    let format = file.processingFormat
    guard format.sampleRate == Double(sampleRate), format.channelCount == 1,
          file.length > 0, file.length <= Int64(sampleRate * 125),
          let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
      throw AIProblem("Whisper transcription failed.")
    }
    try file.read(into: input)
    guard let source = input.int16ChannelData?[0] else { throw AIProblem("Whisper transcription failed.") }
    let ranges = phrases(UnsafeBufferPointer(start: source, count: Int(input.frameLength)))
    guard ranges.count > 1 else { return [audio] }

    return try ranges.enumerated().map { index, range in
      try Task.checkCancellation()
      let length = AVAudioFrameCount(range.count)
      guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: length),
            let destination = buffer.int16ChannelData?[0] else { throw AIProblem("Whisper transcription failed.") }
      destination.update(from: source.advanced(by: range.lowerBound), count: range.count)
      buffer.frameLength = length
      let output = directory.appendingPathComponent("phrase-\(index).wav")
      let wav = try AVAudioFile(forWriting: output, settings: file.fileFormat.settings, commonFormat: .pcmFormatInt16, interleaved: true)
      try wav.write(from: buffer)
      return output
    }
  }
}
