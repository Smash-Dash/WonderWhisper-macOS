import Foundation
import os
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
      // Gives up its turn, the first one longest, so a wrong order would show.
      for _ in 0..<(index == 0 ? 200 : 20) { await Task.yield() }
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

  /// Exactly ±`amplitude` of 32,768, so every window has the same known level.
  static func square(_ amplitude: Int, _ seconds: Double) -> [Float] {
    (0..<Int((seconds * 16_000).rounded())).map {
      Float($0.isMultiple(of: 2) ? amplitude : -amplitude) / 32_768
    }
  }

  /// The same at a level in dBFS.
  private static func sound(_ levelDBFS: Double, _ seconds: Double) -> [Float] {
    square(Int((pow(10, levelDBFS / 20) * 32_768).rounded()), seconds)
  }

  /// A recording for tests that care about when its audio was captured.
  private struct Recording {
    let session: DictationSegmentSession
    let tape: DictationReplayHarness.Tape

    init(_ engine: any DictationSegmentTranscribing) {
      session = DictationSegmentSession(engine: engine, settings: DictationSegmentSessionTests.settings)
      tape = DictationReplayHarness.Tape(session)
    }

    /// The key is released now, after `spoken`; `after` is what the microphone hears next.
    func release(after spoken: [Float], then after: [Float]) async -> DictationSegmentSession.Release {
      tape.play(spoken)
      session.keyReleased(at: tape.time)
      tape.play(after)
      return await session.snapshotOnceQuiet()
    }

    func snapshot(after spoken: [Float]) async throws -> DictationSegmentSession.Snapshot {
      let room = DictationSegmentSessionTests.audio([(false, 0.06)], seed: 3)
      guard case .quiet(let taken) = await release(after: spoken, then: room) else {
        throw Boom()
      }
      return taken
    }
  }

  private func feed(_ samples: [Float], to session: DictationSegmentSession) {
    DictationReplayHarness.Tape(session).play(samples)
  }

  private func asRecorded(_ samples: [Float]) -> [Float] {
    samples.map { max(-32_768, min(32_767, ($0 * 32_768).rounded())) / 32_768 }
  }

  @Test func everySampleIsInExactlyOneSegmentAndTheTextsKeepTheirOrder() async {
    let engine = Engine()
    let session = session(engine)
    let audio = Self.audio([
      (false, 0.3), (true, 9), (false, 0.8), (true, 8.5), (false, 0.7), (true, 30), (false, 0.2), (true, 3.33)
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
    let quietRoom = Self.audio([(true, 9), (false, 2.8)])
    feed(quietRoom, to: session)
    session.finish(fileSamples: quietRoom.count)
    #expect(await session.finalText() == "part 0")
    #expect(await engine.heard.count == 1)
    #expect(session.failure == nil)
  }

  /// The room gets 6 dB quieter in the middle of a piece: the louder half is not proven quiet, so
  /// the whole file decides.
  @Test func aRoomThatChangesInAPieceIsNotSkipped() async {
    let session = session(Engine())
    let audio = Self.audio([(true, 9), (false, 0.8)]) + Self.audio([(false, 2)]).map { $0 * 0.5 }
    feed(audio, to: session)
    session.finish(fileSamples: audio.count)
    #expect(await session.finalText() == nil)
    #expect(session.failure == .notDecoded)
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
    let ending = Task {
      while !Task.isCancelled { await Task.yield() }
      return await session.finalText()
    }
    ending.cancel()
    #expect(await ending.value == nil)
    #expect(session.failure == nil, "nobody wanted it: no fault of the engine")
  }

  @Test func aFileThatCannotBeWrittenIsNotTrusted() async {
    let session = session(Engine())
    feed(Self.audio([(true, 2)]), to: session)
    session.fileFailed()
    #expect(session.failure == .sampleMismatch)
    #expect(await session.finalText() == nil)
  }

  // MARK: - A segment that is not decoded

  /// Nothing decoded is not the same as nothing said: the whole file has to tell.
  @Test func aRecordingThatWasNeverDecodedHasNoText() async {
    let engine = Engine()
    let session = session(engine)
    let room = Self.audio([(false, 2)])
    feed(room, to: session)
    session.finish(fileSamples: room.count)
    #expect(await session.finalText() == nil)
    #expect(session.failure == .notDecoded)
    #expect(await engine.heard.isEmpty)
  }

  /// A click in a segment of room noise: it could be a word too short to count as speech.
  @Test func aSilentSegmentWithASoundInItIsNotSkipped() async {
    let engine = Engine()
    let session = session(engine)
    let audio = Self.audio([(true, 9), (false, 0.8)]) + Self.sound(-51, 0.02) + Self.audio([(false, 1)])
    feed(audio, to: session)
    session.finish(fileSamples: audio.count)
    #expect(await session.finalText() == nil)
    #expect(session.failure == .notDecoded)
  }

  /// A word near -52 dBFS after a cut: too soft for speech and for the gate over its own piece.
  /// The text of the first piece must not hide that it was never decoded.
  @Test func aSoftWordInALaterPieceIsNotSkipped() async {
    let engine = Engine()
    let recording = Recording(engine)
    let audio = Self.square(3_277, 9) + Self.square(33, 0.5) + Self.square(82, 0.3) + Self.square(33, 0.2)
    recording.tape.play(audio, buffer: 320)
    #expect(recording.session.cutCount == 1)
    recording.session.finish(fileSamples: audio.count)
    #expect(await recording.session.finalText() == nil)
    #expect(recording.session.failure == .notDecoded)
    #expect(await engine.heard.count == 1)
  }

  /// 2 s near -55 dBFS, then a much quieter room. Alone the start does not pass the silence gate;
  /// the finished recording does. An empty text for it would have pasted nothing.
  @Test func aStartTheGateWouldRejectIsStillDecoded() async {
    let recording = Recording(Engine())
    let start = Self.square(58, 2) + Self.square(3, 0.06)
    let whole = start + Self.square(3, 0.2)
    #expect(DictationSilenceGate.analyze(samples: start, sampleRate: 16_000).isSilent)
    #expect(!DictationSilenceGate.analyze(samples: whole, sampleRate: 16_000).isSilent)
    guard case .noRoom = await recording.release(after: start, then: Self.square(3, 0.2)) else {
      Issue.record("its room is not proven, so nothing may be taken early")
      return
    }
    recording.session.finish(fileSamples: whole.count)
    #expect(await recording.session.finalText() == "part 0")
  }

  // MARK: - The snapshot taken during the release tail

  @Test func quietAfterTheSnapshotIsProven() async throws {
    let recording = Recording(Engine())
    let taken = try await recording.snapshot(after: Self.audio([(true, 2), (false, 0.3)]))
    #expect(recording.session.verdict(after: taken) == .quiet, "nothing came after it at all")
    recording.tape.play(Self.audio([(false, 0.313)], seed: 9))
    #expect(recording.session.verdict(after: taken) == .quiet)
    #expect(await recording.session.text(upTo: taken) == "part 0")
  }

  @Test func aWordAfterTheSnapshotIsSound() async throws {
    let recording = Recording(Engine())
    let taken = try await recording.snapshot(after: Self.audio([(true, 2), (false, 0.3)]))
    recording.tape.play(Self.audio([(false, 0.1), (true, 0.05), (false, 0.1)]))
    #expect(recording.session.verdict(after: taken) == .sound)
  }

  /// Quiet enough to end the release tail (floor + 6 dB), and still not taken for the room.
  @Test func aLevelJustAboveTheRoomIsNotQuiet() async throws {
    let recording = Recording(Engine())
    let room = Self.audio([(false, 0.3)])
    let taken = try await recording.snapshot(after: Self.audio([(true, 2)]) + room)
    recording.tape.play(room.map { $0 * 1.6 })  // +4 dB
    #expect(recording.session.verdict(after: taken) == .sound)
  }

  /// The very last samples do not fill a frame; they are looked at all the same.
  @Test func soundInTheLastPartOfAFrameIsSound() async throws {
    let recording = Recording(Engine())
    let taken = try await recording.snapshot(after: Self.audio([(true, 2), (false, 0.3)]))
    recording.tape.play(Self.audio([(false, 0.2)]) + Self.audio([(true, 0.004)]))
    #expect(recording.session.verdict(after: taken) == .sound)
  }

  @Test func audioWithoutATimeIsUnproven() async throws {
    let recording = Recording(Engine())
    let taken = try await recording.snapshot(after: Self.audio([(true, 2), (false, 0.3)]))
    recording.session.bufferWillArrive(capturedAt: nil, seconds: 0.1)
    #expect(recording.session.verdict(after: taken) == .unproven)
    #expect(recording.session.failure == nil, "the recording itself is still whole")
  }

  /// The pause of before the release is no proof that the user has finished: 60 ms captured
  /// after it is.
  @Test func quietBeforeTheReleaseDoesNotCount() async throws {
    let recording = Recording(Engine())
    let spoken = Self.audio([(true, 2), (false, 0.3)])
    recording.tape.play(spoken)
    recording.session.keyReleased(at: recording.tape.time)
    recording.tape.play(Self.audio([(false, 0.04)]))
    #expect(recording.session.releaseSoFar() == nil, "40 ms cannot tell")
    recording.tape.play(Self.audio([(false, 0.02)]))
    guard case .quiet(let taken) = try #require(recording.session.releaseSoFar()) else {
      Issue.record("60 ms can")
      return
    }
    #expect(taken.end == spoken.count + 960)
  }

  /// 40 ms of quiet, a loud buffer that does not say when it was captured, and 20 ms of quiet
  /// are not 60 ms of it. The samples still count for the transcript.
  @Test func anUntimedBufferIsNotSkippedOver() async {
    let recording = Recording(Engine())
    let before = Self.square(33, 0.3) + Self.square(3_277, 2)
    recording.tape.play(before, buffer: 320)
    recording.session.keyReleased(at: recording.tape.time)
    recording.tape.play(Self.square(33, 0.04), buffer: 320)
    recording.tape.play(Self.square(3_277, 0.02), buffer: 320, isTimed: false)
    recording.tape.play(Self.square(33, 0.1), buffer: 320)
    guard case .sound = recording.session.releaseSoFar() else {
      Issue.record("taken for one stretch of quiet")
      return
    }
    recording.session.finish(fileSamples: before.count + 2_560)
    #expect(await recording.session.finalText() == "part 0")
  }

  /// A decode that starts later could not end sooner than today's by enough to be worth it.
  @Test func quietThatComesTooLateStartsNothing() async throws {
    for (sound, isTaken) in [(0.02, true), (0.06, true), (0.08, false), (0.3, false)] {
      let release = await Recording(Engine()).release(
        after: Self.audio([(false, 0.3), (true, 2)]),
        then: Self.audio([(true, sound), (false, 0.3)])
      )
      switch release {
      case .quiet: #expect(isTaken, "after \(sound) s")
      case .sound: #expect(!isTaken, "after \(sound) s")
      case .noRoom, .stopped: Issue.record("the room is proven")
      }
    }
  }

  @Test func aCancelledSessionStopsWaitingForQuiet() async {
    let recording = Recording(Engine())
    recording.tape.play(Self.audio([(true, 2), (false, 0.3)]))
    recording.session.keyReleased(at: recording.tape.time)
    let waiting = Task { await recording.session.snapshotOnceQuiet() }
    recording.session.cancel()
    guard case .stopped = await waiting.value else {
      Issue.record("nothing more can come")
      return
    }
  }

  @Test func nothingIsCutAfterTheSnapshot() async throws {
    let recording = Recording(Engine())
    let taken = try await recording.snapshot(after: Self.audio([(true, 7), (false, 0.3)]))
    recording.tape.play(Self.audio([(true, 4), (false, 1)]))
    #expect(recording.session.cutCount == 0)
    #expect(recording.session.verdict(after: taken) == .sound)
  }

  /// The buffer that completes a pause cuts 9 s off, and the snapshot is taken before that buffer
  /// has been dealt with: the 9 s are part of its text all the same.
  @Test func aCutAtTheMomentOfTheSnapshotIsInItsText() async throws {
    let engine = Engine()
    let recording = Recording(engine)
    let session = recording.session
    let text = OSAllocatedUnfairLock<String?>(initialState: nil)
    session.onCut = {
      let done = DispatchSemaphore(value: 0)
      Task.detached {
        if case .quiet(let taken) = await session.snapshotOnceQuiet() {
          let early = await session.text(upTo: taken)
          text.withLock { $0 = early }
        }
        done.signal()
      }
      done.wait()
    }
    let audio = Self.audio([(true, 9), (false, 0.7)])
    let released = Int(9.3 * 16_000)
    // The audio queue is a thread of its own, so it may be held up.
    await withCheckedContinuation { (end: CheckedContinuation<Void, Never>) in
      Thread.detachNewThread {
        recording.tape.play(Array(audio[..<released]))
        session.keyReleased(at: recording.tape.time)
        recording.tape.play(Array(audio[released...]))
        end.resume()
      }
    }
    #expect(session.cutCount == 1)
    #expect(text.withLock { $0 } == "part 0")
  }

  // MARK: - What is not the room

  /// The quietest 200 ms can be the voice itself. Then nothing after the release is quiet.
  @Test func aFloorThatIsNotProvenStartsNothing() async {
    let cases: [(spoken: [Float], why: Comment)] = [
      // The room is at -65 dBFS and never heard: the key goes down with the first word.
      (Self.sound(-25, 1.4) + Self.sound(-44, 0.1), "a 100 ms dip"),
      (Self.sound(-25, 1.4) + Self.sound(-52, 0.12), "a deeper dip"),
      (Self.sound(-20, 2) + Self.sound(-80, 0.06), "60 ms of pause"),
      (Self.sound(-70, 0.06) + Self.sound(-30, 2), "60 ms of room and a voice without a break"),
      (Self.sound(-20, 1) + Self.sound(-43, 0.4), "a held soft sound"),
      (Self.sound(-70, 0.06) + Self.sound(-20, 1) + Self.sound(-52, 0.4), "a quieter room is known"),
      (Self.sound(-60, 2), "nobody has spoken")
    ]
    for one in cases {
      let recording = Recording(Engine())
      let release = await recording.release(after: one.spoken, then: Self.sound(-52, 0.2))
      guard case .noRoom = release else {
        Issue.record(one.why)
        continue
      }
    }
  }

  /// A soft "s" of -45 dBFS in a room of -50, which the release tail takes for quiet.
  @Test func aSoftConsonantInANoisyRoomIsNotQuiet() async {
    let room = Self.sound(-50, 0.4)
    let frame = DictationReleaseTail.Frame(start: 0, levelDBFS: -45)
    let levels = DictationRoomLevel(
      (0..<20).map { .init(start: Double($0) * 0.02, levelDBFS: -50) }
        + (20..<60).map { .init(start: Double($0) * 0.02, levelDBFS: -20) }
    )
    #expect(DictationReleaseTail.Classifier(levels)?.isQuiet(frame) == true)

    let during = Recording(Engine())
    let first = await during.release(
      after: room + Self.sound(-20, 2), then: Self.sound(-45, 0.16) + room
    )
    guard case .sound = first else {
      Issue.record("taken for the room")
      return
    }
    let later = Recording(Engine())
    guard case .quiet(let taken) = await later.release(
      after: room + Self.sound(-20, 2) + room, then: Self.sound(-50, 0.06)
    ) else {
      Issue.record("the room is quiet")
      return
    }
    later.tape.play(Self.sound(-45, 0.06) + Self.sound(-50, 0.08))
    #expect(later.session.verdict(after: taken) == .sound)
  }

  /// One louder frame in the only 200 ms of room lifts it by 3 dB. An "s" 5 dB above the room is
  /// still no part of it.
  @Test func oneLouderFrameInTheRoomDoesNotHideASoftConsonant() async {
    let recording = Recording(Engine())
    let room = Self.square(104, 0.1) + Self.square(146, 0.02) + Self.square(104, 0.08)
    recording.tape.play(room + Self.square(3_277, 2), buffer: 320)
    recording.session.keyReleased(at: recording.tape.time)
    recording.tape.play(Self.square(104, 0.06), buffer: 320)
    guard case .quiet(let taken) = recording.session.releaseSoFar() else {
      Issue.record("the room is quiet")
      return
    }
    recording.tape.play(Self.square(184, 0.1) + Self.square(104, 0.04), buffer: 320)
    #expect(recording.session.verdict(after: taken) == .sound)
  }

  /// Quiet by the floor known at the snapshot, and not by the lower one the end has shown.
  @Test func theEndIsJudgedByTheLowestFloor() async {
    let recording = Recording(Engine())
    recording.tape.play(Self.square(104, 0.2) + Self.square(3_277, 2), buffer: 320)
    recording.session.keyReleased(at: recording.tape.time)
    recording.tape.play(Self.square(104, 0.06), buffer: 320)
    guard case .quiet(let taken) = recording.session.releaseSoFar() else {
      Issue.record("the room is quiet")
      return
    }
    recording.tape.play(Self.square(140, 0.02), buffer: 320)
    #expect(recording.session.verdict(after: taken) == .quiet)
    recording.tape.play(Self.square(74, 0.04), buffer: 320)
    #expect(recording.session.verdict(after: taken) == .sound)
  }

  /// The room was taken for 14 dB louder than it turns out to be, so what was quiet may not be.
  @Test func aRoomThatTurnsOutQuieterProvesNothing() async throws {
    let recording = Recording(Engine())
    guard case .quiet(let taken) = await recording.release(
      after: Self.sound(-20, 2) + Self.sound(-52, 0.3), then: Self.sound(-52, 0.1)
    ) else {
      Issue.record("nothing says otherwise yet")
      return
    }
    #expect(recording.session.verdict(after: taken) == .quiet)
    recording.tape.play(Self.sound(-66, 0.06))
    #expect(recording.session.verdict(after: taken) == .sound)
  }

  // MARK: - What a miss costs

  /// An engine that stays in its first decode until told to go on, or until it is cancelled.
  private final class HeldEngine: DictationSegmentTranscribing, @unchecked Sendable {
    let begun = DictationReplayHarness.Counter()
    let ended = DictationReplayHarness.Counter()
    let gate = DictationReplayHarness.Gate()
    private let stopsWhenCancelled: Bool

    init(stopsWhenCancelled: Bool) { self.stopsWhenCancelled = stopsWhenCancelled }

    func transcribesSegments(settings: TranscriptionSettings) -> Bool { true }
    func transcribe(fileURL: URL, settings: TranscriptionSettings) async throws -> String { "" }
    func transcribeSegment(
      _ samples: [Float], settings: TranscriptionSettings
    ) async throws -> DictationSegmentText {
      let index = begun.count
      begun.add()
      defer { ended.add() }
      if index == 0 {
        if stopsWhenCancelled {
          await DictationReplayHarness.untilCancelled()
          throw CancellationError()
        }
        await gate.wait()
      }
      return .init(text: "part \(index)")
    }
  }

  /// The early decode is stopped by the first sound after it, not only at the end of the tail,
  /// and that is no failure: the recording can still be transcribed from its parts.
  @Test func aSoundStopsTheEarlyDecodeAtOnce() async throws {
    let engine = HeldEngine(stopsWhenCancelled: true)
    let recording = Recording(engine)
    let taken = try await recording.snapshot(after: Self.audio([(true, 2), (false, 0.3)]))
    let early = Task { await recording.session.text(upTo: taken) }
    await engine.begun.reaches(1)
    recording.tape.play(Self.audio([(true, 0.1)]))
    #expect(await early.value == nil)
    #expect(recording.session.failure == nil)
    #expect(await recording.session.finalText() == "part 1")
  }

  /// The sound came between taking the snapshot and asking for its text: nothing is decoded.
  @Test func anEarlyDecodeThatIsOutOfDateIsNotAskedFor() async throws {
    let engine = Engine()
    let recording = Recording(engine)
    let taken = try await recording.snapshot(after: Self.audio([(true, 2), (false, 0.3)]))
    recording.tape.play(Self.audio([(true, 0.1)]))
    #expect(await recording.session.text(upTo: taken) == nil)
    #expect(!recording.session.isSnapshotQueued)
    #expect(await engine.heard.isEmpty)
  }

  /// Still waiting behind a segment, the early decode is dropped and never runs.
  @Test func anEarlyDecodeThatHasNotStartedIsDropped() async throws {
    let engine = HeldEngine(stopsWhenCancelled: false)
    let recording = Recording(engine)
    let taken = try await recording.snapshot(
      after: Self.audio([(true, 9), (false, 0.8), (true, 2), (false, 0.3)])
    )
    let early = Task { await recording.session.text(upTo: taken) }
    await engine.begun.reaches(1)
    while !recording.session.isSnapshotQueued { await Task.yield() }
    recording.tape.play(Self.audio([(true, 0.1)]))
    engine.gate.open()
    #expect(await early.value == nil)
    #expect(await recording.session.finalText() == "part 0 part 1")
    #expect(engine.begun.count == 2, "the segment and the ending, nothing in between")
  }

  // MARK: - Proof that the silence gate will pass

  /// The 5 ms at the end are loud only in a window that is not complete yet; with what follows
  /// the finished recording is silent, and nothing of it may have been sent.
  @Test func onlyACompleteWindowProvesTheSilenceGate() {
    let start = Self.square(33, 2.01) + Self.square(219, 0.005)
    let whole = start + Self.square(33, 0.2)
    #expect(!DictationSilenceGate.analyze(samples: start, sampleRate: 16_000).isSilent)
    #expect(DictationSilenceGate.analyze(samples: whole, sampleRate: 16_000).isSilent)
    let session = session(Engine())
    feed(start, to: session)
    #expect(!session.passesSilenceGate)
    feed(Self.square(33, 0.2), to: session)
    #expect(!session.passesSilenceGate)
  }

  /// Whenever it says yes, the gate agrees, whatever follows.
  @Test func theProofNeverSaysMoreThanTheGate() {
    var noise = SeededNoise(seed: 21)
    var proven = 0
    for _ in 0..<200 {
      let level = -60 + Double(noise.next() + 1) * 7
      let length = 0.005 + Double(noise.next() + 1) * 0.03
      let start = Self.square(20, 0.1 + Double(noise.next() + 1) * 0.02) + Self.sound(level, length)
      let session = session(Engine())
      feed(start, to: session)
      guard session.passesSilenceGate else { continue }
      proven += 1
      for rest in [0.0, 0.01, 0.5] {
        let whole = start + Self.square(20, rest)
        #expect(!DictationSilenceGate.analyze(samples: whole, sampleRate: 16_000).isSilent)
      }
    }
    #expect(proven > 20)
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
