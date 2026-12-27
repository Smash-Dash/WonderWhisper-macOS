import Foundation
import Testing
@testable import WonderWhisper

/// Transcribing while recording: what each piece holds, their order, and every doubt that sends
/// the dictation back to the whole file. A scripted engine stands in for the model.
struct DictationSegmentSessionTests {
  actor Engine: DictationSegmentTranscribing {
    private(set) var heard: [[Float]] = []
    private(set) var mostAtOnce = 0
    private var running = 0
    private let reply: @Sendable (Int) throws -> DictationSegmentText

    init(_ reply: @escaping @Sendable (Int) throws -> DictationSegmentText = { .init(text: "part \($0)") }) {
      self.reply = reply
    }

    nonisolated func transcribesSegments(settings: TranscriptionSettings) -> Bool { true }
    func transcribe(fileURL: URL, settings: TranscriptionSettings) async throws -> String { "" }

    func transcribeSegment(
      _ samples: [Float], settings: TranscriptionSettings
    ) async throws -> DictationSegmentText {
      let index = heard.count
      heard.append(samples)
      running += 1
      mostAtOnce = max(mostAtOnce, running)
      // The first one is the slowest, so a wrong order would show.
      try await Task.sleep(nanoseconds: index == 0 ? 60_000_000 : 5_000_000)
      running -= 1
      return try reply(index)
    }
  }

  private static let settings = TranscriptionSettings(
    endpoint: URL(fileURLWithPath: "/"), model: "test", language: "en"
  )

  private func session(_ engine: Engine) -> DictationSegmentSession {
    DictationSegmentSession(engine: engine, settings: Self.settings)
  }

  /// Speech stands in as a loud tone and a room as noise near -62 dBFS.
  static func audio(_ parts: [(speech: Bool, seconds: Double)], seed: UInt64 = 7) -> [Float] {
    var noise = SeededNoise(seed: seed)
    return parts.flatMap { part -> [Float] in
      let count = Int(part.seconds * 16_000)
      return (0..<count).map { index in
        let room = noise.next() * 0.0014
        return part.speech ? room + 0.1 * Float(sin(Double(index) * 0.17)) : room
      }
    }
  }

  private func feed(_ samples: [Float], to session: DictationSegmentSession) {
    DictationReplayHarness.Recorder.feed(samples, to: session)
  }

  private func asRecorded(_ samples: [Float]) -> [Float] {
    samples.map { max(-32_768, min(32_767, ($0 * 32_768).rounded())) / 32_768 }
  }

  @Test func everySampleIsInExactlyOneSegmentAndTheTextsKeepTheirOrder() async {
    let engine = Engine()
    let session = session(engine)
    let audio = Self.audio([
      (false, 0.3), (true, 9), (false, 0.8), (true, 12), (false, 0.7), (true, 40), (false, 0.2), (true, 3.33)
    ])
    feed(audio, to: session)
    session.finish(fileSamples: audio.count)
    let text = await session.finalText()

    let heard = await engine.heard
    #expect(session.failure == nil)
    #expect(session.cutCount >= 3)
    #expect(heard.count == session.cutCount + 1)
    #expect(heard.flatMap { $0 } == asRecorded(audio), "nothing missing, nothing twice")
    #expect(heard.allSatisfy { $0.count <= 28 * 16_000 })
    #expect(text == (0..<heard.count).map { "part \($0)" }.joined(separator: " "))
    #expect(await engine.mostAtOnce == 1)
  }

  @Test func roomNoiseAloneIsNotDecoded() async {
    let engine = Engine()
    let session = session(engine)
    let quietRoom = Self.audio([(true, 9), (false, 0.8)]) + Self.audio([(false, 2)]).map { $0 * 0.5 }
    feed(quietRoom, to: session)
    session.finish(fileSamples: quietRoom.count)
    #expect(await session.finalText() == "part 0")
    #expect(await engine.heard.count == 1)
    #expect(session.failure == nil)
  }

  // MARK: - Every doubt ends in the whole file

  struct Boom: Error {}

  @Test func aFailedSegmentIsNotUsed() async {
    let engine = Engine { index in
      if index == 0 { throw Boom() }
      return .init(text: "fine")
    }
    #expect(await failure(engine) == .engineError)
  }

  @Test func aCappedSegmentIsNotUsed() async {
    #expect(await failure(Engine { .init(text: "words", isCapped: $0 == 0) }) == .capped)
  }

  @Test(arguments: ["", "  \n", "..."])
  func anEmptySegmentThatHeldSpeechIsNotUsed(_ empty: String) async {
    #expect(await failure(Engine { .init(text: $0 == 0 ? empty : "words") }) == .emptySpeech)
  }

  @Test func aFailureInTheOpenSegmentCountsToo() async {
    #expect(await failure(Engine { .init(text: $0 == 1 ? "" : "words") }) == .emptySpeech)
  }

  private func failure(_ engine: Engine) async -> DictationSegmentSession.Failure? {
    let session = session(engine)
    let audio = Self.audio([(true, 9), (false, 0.8), (true, 2)])
    feed(audio, to: session)
    session.finish(fileSamples: audio.count)
    #expect(await session.finalText() == nil)
    return session.failure
  }

  @Test func aFileWithOtherSamplesIsNotTrusted() async {
    let session = session(Engine())
    let audio = Self.audio([(true, 2)])
    feed(audio, to: session)
    session.finish(fileSamples: audio.count + 1)
    #expect(session.failure == .sampleMismatch)
    #expect(await session.finalText() == nil)
  }

  @Test func skippedOrRepeatedAudioIsNotTrusted() async {
    for shift in [0.02, -0.02] {
      let session = session(Engine())
      session.bufferWillArrive(capturedAt: 10, seconds: 0.1)
      session.bufferWillArrive(capturedAt: 10.1, seconds: 0.1)
      #expect(session.failure == nil)
      session.bufferWillArrive(capturedAt: 10.2 + shift, seconds: 0.1)
      #expect(session.failure == .gap)
      #expect(await session.finalText() == nil)
    }
  }

  @Test func clockJitterIsNotAGap() {
    let session = session(Engine())
    for index in 0..<50 {
      session.bufferWillArrive(
        capturedAt: 10 + Double(index) * 0.1 + (index.isMultiple(of: 2) ? 0.002 : 0), seconds: 0.1
      )
    }
    #expect(session.failure == nil)
  }

  @Test func aChangedMicrophoneIsNotTrusted() async {
    let engine = Engine()
    let session = session(engine)
    feed(Self.audio([(true, 2)]), to: session)
    session.captureInterrupted()
    feed(Self.audio([(true, 2)]), to: session)
    session.finish(fileSamples: 64_000)
    #expect(session.failure == .routeChange, "the first reason is the one reported")
    #expect(await session.finalText() == nil)
    #expect(await engine.heard.isEmpty)
  }

  @Test func aCancelledSessionDecodesNothingMore() async {
    let engine = Engine()
    let session = session(engine)
    feed(Self.audio([(true, 2)]), to: session)
    session.cancel()
    #expect(await session.finalText() == nil)
    #expect(await engine.heard.isEmpty)
  }

  @Test func aCancelledDecodeGivesNoTextInsteadOfPartOfIt() async {
    let engine = Engine()
    let session = session(engine)
    // The first segment is still being decoded when the last one is cancelled.
    feed(Self.audio([(true, 9), (false, 0.8), (true, 2)]), to: session)
    let ending = Task { await session.finalText() }
    ending.cancel()
    #expect(await ending.value == nil)
  }

  // MARK: - The snapshot taken during the release tail

  private func snapshot(after audio: [Float], _ session: DictationSegmentSession) async throws
    -> DictationSegmentSession.Snapshot {
    feed(audio, to: session)
    return try #require(await session.snapshotOnceQuiet())
  }

  @Test func quietAfterTheSnapshotIsProven() async throws {
    let session = session(Engine())
    let taken = try await snapshot(after: Self.audio([(true, 2), (false, 0.3)]), session)
    #expect(session.verdict(after: taken) == .quiet, "nothing came after it at all")
    feed(Self.audio([(false, 0.313)], seed: 9), to: session)
    #expect(session.verdict(after: taken) == .quiet)
    #expect(await session.text(upTo: taken) == "part 0")
  }

  @Test func aWordAfterTheSnapshotIsSound() async throws {
    let session = session(Engine())
    let taken = try await snapshot(after: Self.audio([(true, 2), (false, 0.3)]), session)
    feed(Self.audio([(false, 0.1), (true, 0.05), (false, 0.1)]), to: session)
    #expect(session.verdict(after: taken) == .sound)
  }

  /// Between the quiet line (floor + 6 dB) and the speech line (floor + 10 dB) a frame is neither.
  @Test func aLevelBetweenQuietAndSpeechIsNotQuiet() async throws {
    let session = session(Engine())
    let room = Self.audio([(false, 0.3)])
    let taken = try await snapshot(after: Self.audio([(true, 2)]) + room, session)
    feed(room.map { $0 * 2.5 }, to: session)  // +8 dB
    #expect(session.verdict(after: taken) == .sound)
  }

  /// The very last samples do not fill a frame; they are looked at all the same.
  @Test func soundInTheLastPartOfAFrameIsSound() async throws {
    let session = session(Engine())
    let taken = try await snapshot(after: Self.audio([(true, 2), (false, 0.3)]), session)
    feed(Self.audio([(false, 0.2)]) + Self.audio([(true, 0.004)]), to: session)
    #expect(session.verdict(after: taken) == .sound)
  }

  @Test func audioWithoutATimeIsUnproven() async throws {
    let session = session(Engine())
    session.bufferWillArrive(capturedAt: 1, seconds: 2.3)
    let taken = try await snapshot(after: Self.audio([(true, 2), (false, 0.3)]), session)
    session.bufferWillArrive(capturedAt: nil, seconds: 0.1)
    feed(Self.audio([(false, 0.1)]), to: session)
    #expect(session.verdict(after: taken) == .unproven)
    #expect(session.failure == nil, "the recording itself is still whole")
  }

  @Test func theSnapshotWaitsForTheEndOfTheWord() async throws {
    let session = session(Engine())
    feed(Self.audio([(false, 0.3), (true, 2)]), to: session)
    let waiting = Task { await session.snapshotOnceQuiet() }
    try await Task.sleep(nanoseconds: 30_000_000)
    let ending = Self.audio([(false, 0.1)])
    feed(ending, to: session)
    let taken = try #require(await waiting.value)
    #expect(taken.end == 36_800 + ending.count)
  }

  @Test func nothingIsCutAfterTheSnapshot() async throws {
    let session = session(Engine())
    let taken = try await snapshot(after: Self.audio([(true, 7), (false, 0.3)]), session)
    feed(Self.audio([(true, 4), (false, 1)]), to: session)
    #expect(session.cutCount == 0)
    #expect(session.verdict(after: taken) == .sound)
  }

  // MARK: - Which recordings are cut at all

  @Test func onlyAKnownLanguageWrittenWithSpacesIsCut() {
    let provider = CohereNanoTranscriptionProvider(keepResidentSeconds: { nil })
    func cuts(_ language: String?) -> Bool {
      provider.transcribesSegments(settings: TranscriptionSettings(
        endpoint: URL(fileURLWithPath: "/"), model: "cohere-nano-local", language: language
      ))
    }
    #expect(cuts("en") && cuts("de"))
    #expect(!cuts("ja") && !cuts("zh") && !cuts("auto") && !cuts(nil) && !cuts("ms"))
  }
}
