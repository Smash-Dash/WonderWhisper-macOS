import AVFoundation
import Foundation
import Testing
@testable import WonderWhisper

/// Opt-in check of transcribing while speaking with the real Cohere Nano model: each clip's
/// segmented text against its whole-file text, and the time from the stop to the transcript.
///
/// `Scripts/make_dictation_clips.py /tmp/ww-clips`, then run with
/// `TEST_RUNNER_WW_NANO_DIR=<folder with the compiled model> TEST_RUNNER_WW_SEGMENT_CLIPS=/tmp/ww-clips`
/// `-only-testing:WonderWhisperTests/DictationSegmentE2ETests`. One JSON line per clip goes to
/// `WW_SEGMENT_OUT` (default `/tmp/ww-segments.jsonl`).
@Suite(.serialized)
struct DictationSegmentE2ETests {
  private static let environment = ProcessInfo.processInfo.environment
  private static let model = environment["WW_NANO_DIR"]
  private static let clips = environment["WW_SEGMENT_CLIPS"]
  private static let output = environment["WW_SEGMENT_OUT"] ?? "/tmp/ww-segments.jsonl"

  @Test(.enabled(if: model != nil && clips != nil))
  func segmentsAgainstTheWholeFile() async throws {
    let folder = URL(fileURLWithPath: try #require(Self.clips))
    let provider = CohereNanoTranscriptionProvider(
      directory: URL(fileURLWithPath: try #require(Self.model)), keepResidentSeconds: { nil }
    )
    let settings = TranscriptionSettings(
      endpoint: folder, model: CohereNanoTranscriptionProvider.transcriptionModel, language: "en"
    )
    let match = Self.environment["WW_SEGMENT_MATCH"] ?? ""
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "wav" && (match.isEmpty || $0.lastPathComponent.contains(match)) }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
    var lines: [String] = []
    if let first = files.first { _ = try await provider.transcribe(fileURL: first, settings: settings) }

    let trimmed = DictationAudioFixtures.temporaryURL()
    defer { try? FileManager.default.removeItem(at: trimmed) }

    for file in files {
      let all = try #require(AVAudioFile(forReading: file).int16Samples())
      // The clips end in 400 ms of room: the key is released as the last word ends, and the
      // recording goes on for the standard 200 ms.
      let released = all.count - 6_400
      let samples = Array(all[..<(released + 3_200)])
      try? FileManager.default.removeItem(at: trimmed)
      try DictationAudioFixtures.writeWAV(samples.map { Float($0) / 32_768 }, to: trimmed)
      let begun = DictationClock.now()
      let whole = try await provider.transcribe(fileURL: trimmed, settings: settings)
      let wholeSeconds = DictationClock.now() - begun

      let session = DictationSegmentSession(engine: provider, settings: settings)
      Self.feed(samples[..<released], to: session)
      // What was cut while speaking is decoded by the time the key is released.
      await session.settle()
      let stopped = DictationClock.now()
      let early = Task { () -> (DictationSegmentSession.Snapshot, Task<String?, Never>)? in
        guard let snapshot = await session.snapshotOnceQuiet() else { return nil }
        return (snapshot, Task { await session.text(upTo: snapshot) })
      }
      for start in stride(from: released, to: samples.count, by: 320) {
        let due = stopped + Double(start + 320 - released) / 16_000
        try await DictationReleaseTail.strictSleep(nanoseconds: UInt64(max(0, due - DictationClock.now()) * 1e9))
        Self.feed(samples[start..<(start + 320)], to: session)
      }
      session.finish(fileSamples: samples.count)
      early.cancel()
      var segmented: String?
      var use = "none"
      if let (snapshot, text) = await early.value {
        use = session.verdict(after: snapshot).rawValue
        if use == "quiet" { segmented = await text.value }
      }
      if segmented == nil { segmented = await session.finalText() }
      let row: [String: Any] = [
        "clip": file.deletingPathExtension().lastPathComponent,
        "seconds": Double(samples.count) / 16_000, "cuts": session.cutCount,
        "failure": session.failure?.rawValue ?? "", "early": use,
        // Stop to transcript: the tail and the whole file, against what this session took.
        "wholeMs": Int(wholeSeconds * 1_000) + 200, "openMs": Int((DictationClock.now() - stopped) * 1_000),
        "whole": whole, "segmented": segmented ?? ""
      ]
      let line = try JSONSerialization.data(withJSONObject: row, options: .sortedKeys)
      lines.append(String(decoding: line, as: UTF8.self))
      // Written as it goes, so a long run can be read before it ends.
      try (lines.joined(separator: "\n") + "\n").write(toFile: Self.output, atomically: true, encoding: .utf8)
    }
    #expect(!lines.isEmpty)
  }

  private static func feed(_ samples: ArraySlice<Int16>, to session: DictationSegmentSession) {
    samples.withUnsafeBufferPointer { all in
      for start in stride(from: 0, to: all.count, by: 320) {
        session.append(UnsafeBufferPointer(rebasing: all[start..<min(all.count, start + 320)]))
      }
    }
  }
}

extension AVAudioFile {
  /// Every sample of a 16-bit mono file.
  func int16Samples() -> [Int16]? {
    let floats = Mono16kAudioFileReader.samples(from: self)
    return floats?.map { Int16(max(-32_768, min(32_767, ($0 * 32_768).rounded()))) }
  }
}
