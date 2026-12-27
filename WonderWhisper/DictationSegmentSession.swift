import Foundation

/// One dictation transcribed while the user is still talking, for an engine that can
/// (`DictationSegmentTranscribing`).
///
/// The recorder hands it every 16 kHz sample it writes to the recording, from the first one on
/// its audio queue. `DictationSegmenter` cuts them into segments that never overlap and leave
/// nothing out; each is decoded in turn, one at a time. At the stop only the open segment is
/// left. Anything that raises a doubt sets `failure`, and the caller transcribes the whole file
/// as if this had never run.
final class DictationSegmentSession: @unchecked Sendable {
  /// Why the whole file has to be transcribed instead.
  enum Failure: String, Sendable {
    case engineError
    /// The engine ran out of output room inside a segment.
    case capped
    /// A segment was not silent and came back empty.
    case emptySpeech
    /// The microphone skipped audio.
    case gap
    /// The microphone changed or was restarted.
    case routeChange
    /// The samples seen are not the samples in the file.
    case sampleMismatch
    /// A segment looked too silent to decode, and that is not certain or there is no other text.
    case notDecoded
  }

  /// The recording up to a moment of quiet during the release tail.
  struct Snapshot: Sendable {
    /// Samples since the start of the recording.
    let end: Int
    /// The level of the room, proven before the key was released.
    fileprivate let room: Float
    fileprivate let segment: Segment
  }

  /// What the first moments after the release of the key were.
  enum Release: Sendable {
    case quiet(Snapshot)
    /// The recording does not show how quiet its room is, so quiet cannot be told from a soft word.
    case noRoom
    /// No 60 ms of quiet, or not provably, soon enough for a decode to pay off.
    case sound
    /// The session was cancelled or cannot be used.
    case stopped
  }

  /// What became of a snapshot once the recording was complete.
  enum TailVerdict: String, Sendable {
    /// Nothing but quiet followed it.
    case quiet
    /// A frame after it was not provably quiet.
    case sound
    /// The audio after it is not provably whole.
    case unproven
  }

  fileprivate struct Segment: Sendable {
    let samples: [Int16]
    let holdsSpeech: Bool
    /// One frame or more is not quiet: a click, or a word too soft to count as speech.
    let holdsSound: Bool
  }

  private enum Piece: Sendable {
    case text(String)
    /// Room noise: not decoded, which is not the same as nothing said.
    case silent
    /// Failed, cancelled or no longer wanted.
    case unusable
  }

  /// The levels of the full frames captured since the key was released.
  private struct AfterRelease {
    /// The room as it was known at the release; nil when it was not proven.
    let room: Float?
    var levels: [Float] = []
  }

  private typealias Frame = DictationReleaseTail.Frame

  /// A buffer that starts this much later or earlier than the previous one ended left audio out:
  /// half of the shortest buffer a microphone delivers.
  static let gapTolerance: TimeInterval = 0.01
  /// A cut is looked for every 100 ms: often enough for a pause of 500 ms.
  static let cutCheckFrames = 5
  /// Quiet frames (60 ms) after the release that end a word for a snapshot, and the last frame
  /// after it they may start with. A decode that starts later than 120 ms after the release ends
  /// too little before today's to be worth the wait for it when it is not used.
  static let snapshotQuietFrames = 3
  static let snapshotLatestFrame = 3
  /// How far above the proven room a frame is still quiet, in dB. Far stricter than the release
  /// tail: what is quiet here is not transcribed.
  static let quietMargin: Float = 3

  private let engine: any DictationSegmentTranscribing
  private let settings: TranscriptionSettings
  /// The levels, for the noise floor and to wait on.
  private let levels = DictationReleaseTailFrames()

  private let lock = NSLock()
  // Everything below is guarded by `lock`.
  private var open: [Int16] = []
  private var openFrames: [Frame] = []
  private var openStart = 0
  private var cutsAllowed = true
  /// Frames the open segment needs before it is looked at for a cut again.
  private var nextCutCheck = 0
  private var cancelled = false
  private var failureReason: Failure?
  private var pieces: [Piece] = []
  private var cuts = 0
  private var gate = DictationSilenceGateWatch(sampleRate: Double(DictationSegmenter.sampleRate))
  /// Capture time of the first sample, by the newest buffer's own time.
  private var firstSampleAt: TimeInterval?
  private var arrivedSeconds: TimeInterval = 0
  private var releasedAt: TimeInterval?
  /// A buffer after the release did not say when it was captured, so nothing proves that the
  /// quiet around it is one run.
  private var isUntimedAfterRelease = false
  private var afterRelease: AfterRelease?
  private var snapshot: Snapshot?
  private var heardAfterSnapshot = false
  private var expectedStart: TimeInterval?
  private var receivedBuffer = false
  /// Samples seen when the recording was last not provably without a gap.
  private var unprovenAt = -1
  /// The last decode asked for. Each waits for the one before it.
  private var lastDecode: Task<Piece, Never>?
  private var decodes: [Task<Piece, Never>] = []
  /// The decode of the snapshot, whose text is worth nothing once more is said.
  private var snapshotDecode: Task<Piece, Never>?
  /// Runs on the audio queue right after a segment was cut; for tests.
  var onCut: (() -> Void)?

  init(engine: any DictationSegmentTranscribing, settings: TranscriptionSettings) {
    self.engine = engine
    self.settings = settings
  }

  var failure: Failure? { lock.withLock { failureReason } }
  /// Segments cut while recording.
  var cutCount: Int { lock.withLock { cuts } }
  /// Whether the finished recording passes `DictationSilenceGate`, whatever follows.
  var passesSilenceGate: Bool { lock.withLock { gate.hasPassed } }

  // MARK: - From the recorder, on its audio queue

  /// The next buffer's place in time, before its samples. `capturedAt` nil: not known.
  func bufferWillArrive(capturedAt: TimeInterval?, seconds: TimeInterval) {
    let hasGap = lock.withLock { () -> Bool in
      defer {
        expectedStart = capturedAt.map { $0 + seconds }
        firstSampleAt = capturedAt.map { $0 - arrivedSeconds }
        arrivedSeconds += seconds
        receivedBuffer = true
      }
      if capturedAt == nil, releasedAt != nil { isUntimedAfterRelease = true }
      guard receivedBuffer else { return false }
      guard let capturedAt, let expectedStart else {
        unprovenAt = openStart + open.count
        return false
      }
      return abs(capturedAt - expectedStart) > Self.gapTolerance
    }
    if hasGap { fail(.gap) }
  }

  func captureInterrupted() { fail(.routeChange) }

  /// The recording's file could not be written: it holds less than what arrives here.
  func fileFailed() { fail(.sampleMismatch) }

  /// The next samples, once they are in the file.
  func append(_ samples: UnsafeBufferPointer<Int16>) {
    var outdated: Task<Piece, Never>?
    let hasCut = lock.withLock { () -> Bool in
      guard failureReason == nil, !cancelled else { return false }
      gate.note(samples)
      open.append(contentsOf: samples)
      while (openFrames.count + 1) * DictationSegmenter.frameSamples <= open.count {
        let start = openFrames.count * DictationSegmenter.frameSamples
        let frame = Frame(
          start: Double(openStart + start) / Double(DictationSegmenter.sampleRate),
          levelDBFS: Self.level(open[start..<start + DictationSegmenter.frameSamples])
        )
        openFrames.append(frame)
        noteAfterRelease(frame)
        levels.append(frame)
      }
      if heardAfterSnapshot { outdated = snapshotDecode }
      // Queued before the lock is let go: whatever is asked for next comes after it.
      guard let ready = cutIfDue() else { return false }
      enqueue(ready, isCut: true)
      return true
    }
    outdated?.cancel()
    if hasCut { onCut?() }
  }

  /// Under the lock, before `levels` has the frame: the room is the one known at the release.
  private func noteAfterRelease(_ frame: Frame) {
    guard let releasedAt, let firstSampleAt, firstSampleAt + frame.start >= releasedAt else { return }
    if afterRelease == nil { afterRelease = AfterRelease(room: levels.room.proven) }
    afterRelease?.levels.append(frame.levelDBFS)
    if let snapshot, !Self.isQuiet(frame.levelDBFS, in: snapshot.room) { heardAfterSnapshot = true }
  }

  /// Takes a finished segment off the open one. Under the lock.
  private func cutIfDue() -> Segment? {
    let shortest = Int(DictationSegmenter.shortestSegmentSeconds / DictationReleaseTail.frameSeconds)
    guard cutsAllowed, openFrames.count >= max(shortest, nextCutCheck) else { return nil }
    nextCutCheck = openFrames.count + Self.cutCheckFrames
    let classifier = DictationReleaseTail.Classifier(levels.room)
    guard let frames = DictationSegmenter.cut(open: openFrames[...], classifier: classifier) else { return nil }
    let count = frames * DictationSegmenter.frameSamples
    let segment = Self.segment(
      Array(open[..<count]), frames: openFrames[..<frames], classifier: classifier
    )
    open.removeFirst(count)
    openFrames.removeFirst(frames)
    openStart += count
    nextCutCheck = 0
    cuts += 1
    return segment
  }

  // MARK: - At the stop

  /// The key was released at `time`, on the clock of `bufferWillArrive`. Audio captured before
  /// it never counts as quiet after it.
  func keyReleased(at time: TimeInterval) {
    lock.withLock { releasedAt = time }
  }

  /// Waits for the first quiet 60 ms captured after the release and takes the recording so far.
  /// From then on nothing is cut any more. It decides by the audio, never by how late it runs.
  func snapshotOnceQuiet() async -> Release {
    while !Task.isCancelled {
      let seen = levels.count
      if let decided = releaseSoFar() { return decided }
      await levels.waitForAppend(after: seen, timeoutNanoseconds: 100_000_000)
    }
    return .stopped
  }

  /// What the audio so far says about it; nil while there is too little to tell.
  func releaseSoFar() -> Release? { lock.withLock { decideRelease() } }

  /// Whether the decode of the snapshot has been asked for.
  var isSnapshotQueued: Bool { lock.withLock { snapshotDecode != nil } }

  /// Under the lock.
  private func decideRelease() -> Release? {
    guard failureReason == nil, !cancelled else { return .stopped }
    guard !isUntimedAfterRelease else { return .sound }
    guard let afterRelease else { return nil }
    guard let room = afterRelease.room else { return .noRoom }
    let quiet = afterRelease.levels.map { Self.isQuiet($0, in: room) }
    let length = Self.snapshotQuietFrames
    let start = (0...Self.snapshotLatestFrame).first {
      $0 + length <= quiet.count && quiet[$0..<$0 + length].allSatisfy { $0 }
    }
    guard let start else {
      return quiet.count < Self.snapshotLatestFrame + length ? nil : .sound
    }
    guard quiet[start...].allSatisfy({ $0 }) else { return .sound }
    cutsAllowed = false
    let taken = Snapshot(
      end: openStart + open.count, room: room,
      segment: openSegment(DictationReleaseTail.Classifier(levels.room))
    )
    snapshot = taken
    return .quiet(taken)
  }

  private static func isQuiet(_ levelDBFS: Float, in room: Float) -> Bool {
    levelDBFS.isFinite && levelDBFS < room + quietMargin
  }

  /// The transcript up to `snapshot`; nil when the whole file is needed.
  func text(upTo snapshot: Snapshot) async -> String? {
    await transcript(endingWith: snapshot.segment, isSnapshot: true)
  }

  /// The recording is complete, with `fileSamples` samples in its file.
  func finish(fileSamples: Int) {
    let isWhole = lock.withLock { () -> Bool in
      cutsAllowed = false
      return openStart + open.count == fileSamples
    }
    if !isWhole { fail(.sampleMismatch) }
  }

  /// Whether the recording so far holds nothing but the room after `snapshot`. Every sample is
  /// looked at, the last frame reaching back to be a full one.
  func verdict(after snapshot: Snapshot) -> TailVerdict {
    lock.withLock {
      guard failureReason == nil, unprovenAt < snapshot.end else { return .unproven }
      let length = DictationSegmenter.frameSamples
      var start = snapshot.end - openStart
      guard start >= 0, start <= open.count else { return .unproven }
      // Something much quieter came: what was taken for the room was not it.
      guard !heardAfterSnapshot, levels.room.agrees(with: snapshot.room) else { return .sound }
      // The floor may have turned out lower since.
      let room = levels.room.capped(snapshot.room)
      while start < open.count {
        let from = max(0, min(start, open.count - length))
        let level = Self.level(open[from..<min(open.count, from + length)])
        guard Self.isQuiet(level, in: room) else { return .sound }
        start += length
      }
      return .quiet
    }
  }

  /// The whole finished recording; nil when the whole file is needed.
  func finalText() async -> String? {
    let classifier = DictationReleaseTail.Classifier(levels.room)
    return await transcript(endingWith: lock.withLock { openSegment(classifier) })
  }

  func fail(_ reason: Failure) {
    end {
      guard failureReason == nil else { return false }
      failureReason = reason
      return true
    }
  }

  /// The dictation was cancelled: nothing more is decoded.
  func cancel() {
    end {
      cancelled = true
      return true
    }
  }

  /// Drops the audio, and every decode that has not started with it, when `isOver` says so.
  private func end(when isOver: () -> Bool) {
    let dropped = lock.withLock { () -> [Task<Piece, Never>]? in
      guard isOver() else { return nil }
      open = []
      openFrames = []
      pieces = []
      return decodes
    }
    guard let dropped else { return }
    dropped.forEach { $0.cancel() }
    // Wakes whoever waits for more audio.
    levels.reset()
  }

  /// Returns once no decode is running.
  func settle() async {
    _ = await lock.withLock { lastDecode }?.value
  }

  // MARK: - Decoding

  /// Queues a decode behind the ones before it, under the lock: one runs at a time, and cut
  /// segments keep their order. `isCut`: the text belongs to the transcript whatever comes after.
  @discardableResult
  private func enqueue(_ segment: Segment, isCut: Bool) -> Task<Piece, Never> {
    let previous = lastDecode
    let task = Task.detached(priority: .userInitiated) { [self] in
      _ = await previous?.value
      let piece = await decode(segment)
      if isCut { lock.withLock { pieces.append(piece) } }
      return piece
    }
    lastDecode = task
    decodes.append(task)
    return task
  }

  private func transcript(endingWith last: Segment, isSnapshot: Bool = false) async -> String? {
    let queued = lock.withLock { () -> Task<Piece, Never>? in
      // Out of date before it was asked for.
      if isSnapshot, heardAfterSnapshot { return nil }
      let decode = enqueue(last, isCut: false)
      if isSnapshot { snapshotDecode = decode }
      return decode
    }
    guard let decode = queued else { return nil }
    let ending = await withTaskCancellationHandler { await decode.value } onCancel: { decode.cancel() }
    let all = lock.withLock { () -> [Piece]? in
      guard failureReason == nil, !cancelled, !decode.isCancelled else { return nil }
      return pieces + [ending]
    }
    guard let all else { return nil }
    var texts: [String] = []
    for piece in all {
      switch piece {
      case .text(let text): texts.append(text)
      case .silent: continue
      case .unusable: return nil
      }
    }
    // The caller has found the recording not to be silent.
    guard !texts.isEmpty else {
      fail(.notDecoded)
      return nil
    }
    return texts.joined(separator: " ")
  }

  private func decode(_ segment: Segment) async -> Piece {
    guard !Task.isCancelled, !lock.withLock({ cancelled || failureReason != nil }) else { return .unusable }
    let samples = segment.samples.map { Float($0) / 32_768 }
    let analysis = DictationSilenceGate.analyze(
      samples: samples, sampleRate: Double(DictationSegmenter.sampleRate)
    )
    // Room noise alone makes an engine invent words, and the whole file would not show them.
    if analysis.isSilent, !segment.holdsSpeech {
      guard segment.holdsSound else { return .silent }
      fail(.notDecoded)
      return .unusable
    }
    do {
      let result = try await engine.transcribeSegment(samples, settings: settings)
      guard !Task.isCancelled else { return .unusable }
      if result.isCapped { fail(.capped) }
      let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
      if text.rangeOfCharacter(from: .alphanumerics) != nil { return .text(text) }
      fail(.emptySpeech)
    } catch {
      // Stopped because nobody wants it any more: that is no fault of the engine.
      guard !Task.isCancelled else { return .unusable }
      AppLog.dictation.error("Segment transcription failed: \(SpeechEngineLog.describe(error), privacy: .public)")
      fail(.engineError)
    }
    return .unusable
  }

  private func openSegment(_ classifier: DictationReleaseTail.Classifier?) -> Segment {
    Self.segment(open, frames: openFrames[...], classifier: classifier)
  }

  private static func segment(
    _ samples: [Int16], frames: ArraySlice<Frame>, classifier: DictationReleaseTail.Classifier?
  ) -> Segment {
    Segment(
      samples: samples,
      holdsSpeech: DictationSegmenter.holdsSpeech(frames, classifier: classifier),
      holdsSound: classifier.map { !frames.allSatisfy($0.isQuiet) } ?? true
    )
  }

  private static func level(_ samples: ArraySlice<Int16>) -> Float {
    var power: Float = 0
    for sample in samples {
      let value = Float(sample) / 32_768
      power += value * value
    }
    guard power > 0 else { return -160 }
    return 10 * log10(power / Float(samples.count))
  }
}
