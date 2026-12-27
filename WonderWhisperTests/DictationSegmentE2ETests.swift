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
    let files = try Self.files(in: folder)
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

      let listener = Listener(provider)
      let session = DictationSegmentSession(engine: listener, settings: settings)
      Self.feed(samples[..<released], to: session)
      // What was cut while speaking is decoded by the time the key is released.
      await session.settle()
      let stopped = DictationClock.now()
      Self.place(released, before: stopped, in: session)
      session.keyReleased(at: stopped)
      let early = Task { () -> (DictationSegmentSession.Snapshot, Task<String?, Never>)? in
        guard case .quiet(let snapshot) = await session.snapshotOnceQuiet() else { return nil }
        return (snapshot, Task { await session.text(upTo: snapshot) })
      }
      for start in stride(from: released, to: samples.count, by: 320) {
        let due = stopped + Double(start + 320 - released) / 16_000
        try await DictationReleaseTail.strictSleep(nanoseconds: UInt64(max(0, due - DictationClock.now()) * 1e9))
        Self.feed(samples[start..<(start + 320)], to: session, at: due - 0.02)
      }
      session.finish(fileSamples: samples.count)
      var segmented: String?
      var use = "none"
      if let (snapshot, text) = await early.value {
        use = session.verdict(after: snapshot).rawValue
        if use == "quiet" { segmented = await text.value } else { text.cancel() }
      }
      if segmented == nil { segmented = await session.finalText() }
      let row: [String: Any] = [
        "clip": file.deletingPathExtension().lastPathComponent,
        "seconds": Double(samples.count) / 16_000, "cuts": session.cutCount,
        "failure": session.failure?.rawValue ?? "", "early": use,
        // Stop to transcript: the tail and the whole file, against what this session took.
        "wholeMs": Int(wholeSeconds * 1_000) + 200, "openMs": Int((DictationClock.now() - stopped) * 1_000),
        "whole": whole, "segmented": segmented ?? "", "pieces": await listener.pieces
      ]
      let line = try JSONSerialization.data(withJSONObject: row, options: .sortedKeys)
      lines.append(String(decoding: line, as: UTF8.self))
      // Written as it goes, so a long run can be read before it ends.
      try (lines.joined(separator: "\n") + "\n").write(toFile: Self.output, atomically: true, encoding: .utf8)
    }
    #expect(!lines.isEmpty)
  }

  /// Stop to transcript and stop to cleanup request through the real controller, with and
  /// without segments, the tail arriving in real time. `WW_OVERLAP_OUT` turns it on.
  @Test(.enabled(if: model != nil && clips != nil && environment["WW_OVERLAP_OUT"] != nil))
  func stopToCleanupSent() async throws {
    let folder = URL(fileURLWithPath: try #require(Self.clips))
    let output = try #require(Self.environment["WW_OVERLAP_OUT"])
    let provider = CohereNanoTranscriptionProvider(
      directory: URL(fileURLWithPath: try #require(Self.model)), keepResidentSeconds: { nil }
    )
    let files = try Self.files(in: folder)
    let warmUp = TranscriptionSettings(
      endpoint: folder, model: CohereNanoTranscriptionProvider.transcriptionModel, language: "en"
    )
    if let first = files.first { _ = try await provider.transcribe(fileURL: first, settings: warmUp) }
    var lines: [String] = []
    for file in files {
      let all = try #require(AVAudioFile(forReading: file).int16Samples())
      for ending in Ending.allCases {
        let (samples, released) = Self.recording(all, ending: ending)
        for path in ["before", "after"] {
          let engine: any TranscriptionProvider = path == "after" ? provider : WholeFileOnly(engine: provider)
          var row = try await Self.dictate(samples, released: released, engine: engine)
          row["clip"] = file.deletingPathExtension().lastPathComponent
          row["ending"] = ending.rawValue
          row["path"] = path
          let line = try JSONSerialization.data(withJSONObject: row, options: .sortedKeys)
          lines.append(String(decoding: line, as: UTF8.self))
          try (lines.joined(separator: "\n") + "\n").write(toFile: output, atomically: true, encoding: .utf8)
        }
      }
    }
    #expect(!lines.isEmpty)
  }

  /// What the microphone hears around the release of the key.
  private enum Ending: String, CaseIterable {
    /// The room, right after the last word.
    case wordEnd
    /// The last 300 ms of the last word.
    case midWord
    /// The room for 180 ms, then one more word: an early transcript is started and thrown away.
    case lateWord
    /// The room, a little louder from 140 ms on: the tail ends as it would without that, and the
    /// early transcript is thrown away only then. The dearest miss there is.
    case lateSound
  }

  /// `all` ends in 400 ms of room. The samples for `ending`, and how many of them come before
  /// the release.
  private static func recording(_ all: [Int16], ending: Ending) -> ([Int16], Int) {
    let released = all.count - 6_400
    let spoken = Array(all[..<released])
    let room = Array(all[released...])
    switch ending {
    case .wordEnd: return (all, released)
    case .midWord: return (all, released - 4_800)
    case .lateWord:
      let word = loudest(4_800, in: spoken)
      return (spoken + Array(room.prefix(2_880)) + word + room, released)
    case .lateSound:
      let louder = room.prefix(1_280).map { Int16(max(-32_768, min(32_767, Double($0) * 1.7))) }  // +4.6 dB
      return (spoken + Array(room.prefix(2_240)) + louder + room, released)
    }
  }

  private static func loudest(_ count: Int, in samples: [Int16]) -> [Int16] {
    var best = (start: 0, power: -1.0)
    for start in stride(from: 0, through: samples.count - count, by: 320) {
      var power = 0.0
      for sample in samples[start..<(start + count)] { power += Double(sample) * Double(sample) }
      if power > best.power { best = (start, power) }
    }
    return Array(samples[best.start..<(best.start + count)])
  }

  private static func dictate(
    _ samples: [Int16], released: Int, engine: any TranscriptionProvider
  ) async throws -> [String: Any] {
    let recorder = LiveRecorder(samples: samples, released: released)
    let chat = DictationReplayHarness.ChatEndpoint(answer: "Cleaned.", status: 200, pace: .real, delay: 0)
    let reports = DictationReplayHarness.Reports()
    let inserter = DictationReplayHarness.Inserter(pace: .real, delay: 0, method: .axMenu)
    defer { DictationReplayHarness.ChatStubProtocol.remove(chat) }
    let client = OpenRouterHTTPClient(
      apiKeyProvider: { DictationReplayHarness.apiKey },
      session: DictationReplayHarness.ChatStubProtocol.session(for: chat)
    )
    let controller = DictationController(
      recorder: recorder, transcriber: engine,
      transcriberSettings: TranscriptionSettings(
        endpoint: chat.url, model: CohereNanoTranscriptionProvider.transcriptionModel, language: "en"
      ),
      llm: OpenRouterLLMProvider(client: client, routingPrefProvider: { "auto" }),
      llmSettings: LLMSettings(endpoint: chat.url, model: "replay/cleanup-model", systemPrompt: "Clean."),
      inserter: inserter
    )
    await controller.updateLLMEnabled(true)
    await controller.updateScreenContextEnabled(false)
    await controller.updateClipboardContextEnabled(false)
    await controller.updateSelectedTextEnabled(false)
    await controller.updateActiveTextFieldEnabled(false)
    await controller.setOnStageTimings { reports.add($0) }
    await controller.toggle(userPrompt: "")
    // What was cut while speaking is decoded by the time the key is released.
    await recorder.segments?.settle()
    let stopped = recorder.release()
    await controller.finish(
      userPrompt: "", trigger: DictationTriggerTimes(keyEvent: stopped, callback: stopped)
    )
    defer { recorder.removeFile() }
    let timings = try #require(reports.stageTimings.last)
    let transcript = [
      DictationStageTimings.span(timings.keyUp, timings.stopEntered), timings.releaseTail,
      timings.captureStop, timings.audioPrep, timings.asr
    ].reduce(0) { $0 + ($1 ?? 0) }
    let usedEarly = timings.overlap.llm == .used
    let sent = try #require(usedEarly ? chat.requestTimes.first : chat.requestTimes.last)
    return [
      "seconds": Double(released) / 16_000, "transcriptMs": Int(transcript * 1_000),
      "sentMs": Int((sent - stopped) * 1_000), "tailMs": Int((timings.releaseTail ?? 0) * 1_000),
      "pasteMs": Int(((timings.pasteIssued ?? stopped) - stopped) * 1_000),
      "tailEnd": timings.tailEnding?.reason.rawValue ?? "-",
      "text": timings.overlap.text?.rawValue ?? "-", "llm": timings.overlap.llm?.rawValue ?? "-",
      "reason": timings.overlap.reason?.rawValue ?? "-", "requests": chat.requestTimes.count,
      "fallback": timings.overlap.segmentFallback?.rawValue ?? "-",
      "prompt": chat.userMessages.last?.last ?? "", "pasted": inserter.inserted.count
    ]
  }

  private static func files(in folder: URL) throws -> [URL] {
    let match = environment["WW_SEGMENT_MATCH"] ?? ""
    return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "wav" && (match.isEmpty || $0.lastPathComponent.contains(match)) }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  /// The engine as it was: whole files only.
  private struct WholeFileOnly: TranscriptionProvider {
    let engine: CohereNanoTranscriptionProvider
    func transcribe(fileURL: URL, settings: TranscriptionSettings) async throws -> String {
      try await engine.transcribe(fileURL: fileURL, settings: settings)
    }
  }

  /// Keeps the text of every segment, so a changed word can be placed at a seam or not.
  private actor Listener: DictationSegmentTranscribing {
    private(set) var pieces: [String] = []
    private let engine: CohereNanoTranscriptionProvider
    init(_ engine: CohereNanoTranscriptionProvider) { self.engine = engine }

    nonisolated func transcribesSegments(settings: TranscriptionSettings) -> Bool { true }
    func transcribe(fileURL: URL, settings: TranscriptionSettings) async throws -> String {
      try await engine.transcribe(fileURL: fileURL, settings: settings)
    }
    func transcribeSegment(
      _ samples: [Float], settings: TranscriptionSettings
    ) async throws -> DictationSegmentText {
      let result = try await engine.transcribeSegment(samples, settings: settings)
      pieces.append(result.text)
      return result
    }
  }

  /// A microphone with a script: everything up to the release at once, the rest in 20 ms
  /// buffers as time passes, with the frame levels the release tail listens to.
  private final class LiveRecorder: DictationAudioCapturing, @unchecked Sendable {
    var captureProfile: AudioRecorder.CaptureProfile = .standard16k
    let releaseTailFrames: DictationReleaseTailFrames? = DictationReleaseTailFrames()
    private(set) var segments: DictationSegmentSession?
    private let samples: [Int16]
    private let released: Int
    private let url = DictationAudioFixtures.temporaryURL()
    private let queue = DispatchQueue(label: "ww-live-recorder")
    private var fed = 0
    private var stopped = false

    init(samples: [Int16], released: Int) {
      // The room goes on for as long as the tail may last.
      let room = samples.suffix(6_000)
      self.samples = samples + room + room + room
      self.released = released
    }

    func startRecording() throws -> URL { url }
    func startRecording(segments: DictationSegmentSession?) throws -> URL {
      self.segments = segments
      DictationSegmentE2ETests.feed(samples[..<released], to: segments)
      fed = released
      return url
    }

    /// The key is released now; the audio before it gets its place in time.
    func release() -> TimeInterval {
      let now = DictationClock.now()
      let count = min(1_400, released / 320)
      for index in stride(from: count, to: 0, by: -1) {
        let start = released - index * 320
        appendFrame(samples[start..<(start + 320)], at: now - Double(index) * 0.02)
      }
      DictationSegmentE2ETests.place(released, before: now, in: segments)
      Task.detached { [self] in
        for index in 1...((samples.count - released) / 320) {
          let due = now + Double(index) * 0.02
          let wait = max(0, due - DictationClock.now())
          try await DictationReleaseTail.strictSleep(nanoseconds: UInt64(wait * 1e9))
          let goesOn = queue.sync { () -> Bool in
            guard !stopped else { return false }
            let buffer = samples[fed..<(fed + 320)]
            appendFrame(buffer, at: due - 0.02)
            DictationSegmentE2ETests.feed(buffer, to: segments, at: due - 0.02)
            fed += 320
            return true
          }
          guard goesOn else { return }
        }
      }
      return now
    }

    private func appendFrame(_ buffer: ArraySlice<Int16>, at start: TimeInterval) {
      let power = buffer.reduce(Float(0)) { $0 + pow(Float($1) / 32_768, 2) } / Float(buffer.count)
      releaseTailFrames?.append(.init(start: start, levelDBFS: power > 0 ? 10 * log10(power) : -160))
    }

    func stopRecording() -> URL? { url }
    func stopRecordingAndWaitForFinish() async -> DictationCaptureStop {
      let heard = queue.sync { () -> ArraySlice<Int16> in
        stopped = true
        return samples[..<fed]
      }
      _ = try? DictationAudioFixtures.writeWAV(heard.map { Float($0) / 32_768 }, to: url)
      return DictationCaptureStop(url: url, finishedSuccessfully: true)
    }

    func startStreamingPCM16(onFrame: @escaping (Data) -> Void) throws {}
    func stopStreamingPCM16() {}
    func removeFile() { try? FileManager.default.removeItem(at: url) }
  }

  /// Says when the `count` samples fed so far were captured: up to `time`.
  fileprivate static func place(
    _ count: Int, before time: TimeInterval, in session: DictationSegmentSession?
  ) {
    let seconds = Double(count) / 16_000
    session?.bufferWillArrive(capturedAt: time - seconds, seconds: seconds)
  }

  fileprivate static func feed(
    _ samples: ArraySlice<Int16>, to session: DictationSegmentSession?, at time: TimeInterval? = nil
  ) {
    if let time {
      session?.bufferWillArrive(capturedAt: time, seconds: Double(samples.count) / 16_000)
    }
    samples.withUnsafeBufferPointer { all in
      for start in stride(from: 0, to: all.count, by: 320) {
        session?.append(UnsafeBufferPointer(rebasing: all[start..<min(all.count, start + 320)]))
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
