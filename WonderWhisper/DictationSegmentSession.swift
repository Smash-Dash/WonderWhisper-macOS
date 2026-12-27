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
  }

  /// The recording up to a moment of quiet during the release tail.
  struct Snapshot: Sendable {
    /// Samples since the start of the recording.
    let end: Int
    fileprivate let segment: Segment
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
  }

  private typealias Frame = DictationReleaseTail.Frame

  /// A buffer that starts this much later or earlier than the previous one ended left audio out:
  /// half of the shortest buffer a microphone delivers.
  static let gapTolerance: TimeInterval = 0.01
  /// Quiet frames (60 ms) that end a word for a snapshot.
  static let snapshotQuietFrames = 3

  private let engine: any DictationSegmentTranscribing
  private let settings: TranscriptionSettings
  /// The levels of the last 30 s, for the noise floor and to wait on.
  private let levels = DictationReleaseTailFrames()

  private let lock = NSLock()
  // Everything below is guarded by `lock`.
  private var open: [Int16] = []
  private var openFrames: [Frame] = []
  private var openStart = 0
  private var cutsAllowed = true
  private var cancelled = false
  private var failureReason: Failure?
  private var texts: [String] = []
  private var cuts = 0
  private var heardLoudSound = false
  private var expectedStart: TimeInterval?
  private var receivedBuffer = false
  /// Samples seen when the recording was last not provably without a gap.
  private var unprovenAt = -1
  /// The last decode asked for. Each waits for the one before it.
  private var lastDecode: Task<String, Never>?

  init(engine: any DictationSegmentTranscribing, settings: TranscriptionSettings) {
    self.engine = engine
    self.settings = settings
  }

  var failure: Failure? { lock.withLock { failureReason } }
  /// Segments cut while recording.
  var cutCount: Int { lock.withLock { cuts } }
  /// Whether some of the audio decoded so far passes `DictationSilenceGate` whatever follows it.
  var hasLoudSound: Bool { lock.withLock { heardLoudSound } }

  // MARK: - From the recorder, on its audio queue

  /// The next buffer's place in time, before its samples. `capturedAt` nil: not known.
  func bufferWillArrive(capturedAt: TimeInterval?, seconds: TimeInterval) {
    let hasGap = lock.withLock { () -> Bool in
      defer {
        expectedStart = capturedAt.map { $0 + seconds }
        receivedBuffer = true
      }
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

  func append(_ samples: UnsafeBufferPointer<Int16>) {
    var ready: Segment?
    lock.withLock {
      guard failureReason == nil, !cancelled else { return }
      open.append(contentsOf: samples)
      while (openFrames.count + 1) * DictationSegmenter.frameSamples <= open.count {
        let start = openFrames.count * DictationSegmenter.frameSamples
        let frame = Frame(
          start: Double(openStart + start) / Double(DictationSegmenter.sampleRate),
          levelDBFS: Self.level(open[start..<start + DictationSegmenter.frameSamples])
        )
        openFrames.append(frame)
        levels.append(frame)
      }
      ready = cutIfDue()
    }
    if let ready { enqueue(ready, isCut: true) }
  }

  /// Takes a finished segment off the open one. Under the lock.
  private func cutIfDue() -> Segment? {
    guard cutsAllowed,
          openFrames.count >= Int(DictationSegmenter.shortestSegmentSeconds / DictationReleaseTail.frameSeconds)
    else { return nil }
    let classifier = DictationReleaseTail.Classifier(levels.snapshotAndCount().frames)
    guard let frames = DictationSegmenter.cut(open: openFrames[...], classifier: classifier) else { return nil }
    let count = frames * DictationSegmenter.frameSamples
    let segment = Segment(
      samples: Array(open[..<count]),
      holdsSpeech: DictationSegmenter.holdsSpeech(openFrames[..<frames], classifier: classifier)
    )
    open.removeFirst(count)
    openFrames.removeFirst(frames)
    openStart += count
    cuts += 1
    return segment
  }

  // MARK: - At the stop

  /// Waits until the last 60 ms are quiet, then takes the recording so far. From then on nothing
  /// is cut any more. Nil when the task is cancelled first or the session cannot be used.
  func snapshotOnceQuiet() async -> Snapshot? {
    while !Task.isCancelled {
      let (frames, seen) = levels.snapshotAndCount()
      let last = frames.suffix(Self.snapshotQuietFrames)
      if let classifier = DictationReleaseTail.Classifier(frames),
         last.count == Self.snapshotQuietFrames, last.allSatisfy(classifier.isQuiet) {
        return lock.withLock {
          guard failureReason == nil, !cancelled else { return nil }
          cutsAllowed = false
          return Snapshot(end: openStart + open.count, segment: openSegment(classifier))
        }
      }
      guard failure == nil else { return nil }
      await levels.waitForAppend(after: seen, timeoutNanoseconds: 100_000_000)
    }
    return nil
  }

  /// The transcript up to `snapshot`; nil when the whole file is needed.
  func text(upTo snapshot: Snapshot) async -> String? {
    await transcript(endingWith: snapshot.segment)
  }

  /// The recording is complete, with `fileSamples` samples in its file.
  func finish(fileSamples: Int) {
    let isWhole = lock.withLock { () -> Bool in
      cutsAllowed = false
      return openStart + open.count == fileSamples
    }
    if !isWhole { fail(.sampleMismatch) }
  }

  /// Whether the finished recording holds nothing but quiet after `snapshot`. Every sample is
  /// looked at, the last frame reaching back to be a full one. A level between quiet and speech
  /// is not quiet.
  func verdict(after snapshot: Snapshot) -> TailVerdict {
    let classifier = DictationReleaseTail.Classifier(levels.snapshotAndCount().frames)
    return lock.withLock {
      guard failureReason == nil, unprovenAt < snapshot.end else { return .unproven }
      let length = DictationSegmenter.frameSamples
      var start = snapshot.end - openStart
      guard start >= 0, start <= open.count else { return .unproven }
      guard let classifier else { return start == open.count ? .quiet : .sound }
      while start < open.count {
        let from = max(0, min(start, open.count - length))
        let frame = Frame(start: 0, levelDBFS: Self.level(open[from..<min(open.count, from + length)]))
        guard classifier.isQuiet(frame) else { return .sound }
        start += length
      }
      return .quiet
    }
  }

  /// The whole finished recording; nil when the whole file is needed.
  func finalText() async -> String? {
    let classifier = DictationReleaseTail.Classifier(levels.snapshotAndCount().frames)
    return await transcript(endingWith: lock.withLock { openSegment(classifier) })
  }

  func fail(_ reason: Failure) {
    lock.withLock {
      guard failureReason == nil else { return }
      failureReason = reason
      dropAudio()
    }
  }

  /// The dictation was cancelled: nothing more is decoded.
  func cancel() {
    lock.withLock {
      cancelled = true
      dropAudio()
    }
  }

  /// Returns once no decode is running.
  func settle() async {
    _ = await lock.withLock { lastDecode }?.value
  }

  // MARK: - Decoding

  /// Queues a decode behind the ones before it: one runs at a time, and cut segments keep their
  /// order. `isCut`: the text belongs to the transcript whatever comes after it.
  @discardableResult
  private func enqueue(_ segment: Segment, isCut: Bool) -> Task<String, Never> {
    lock.withLock {
      let previous = lastDecode
      let task = Task.detached(priority: .userInitiated) { [self] in
        _ = await previous?.value
        let text = await decode(segment)
        if isCut { lock.withLock { texts.append(text) } }
        return text
      }
      lastDecode = task
      return task
    }
  }

  private func transcript(endingWith last: Segment) async -> String? {
    let decode = enqueue(last, isCut: false)
    let ending = await withTaskCancellationHandler { await decode.value } onCancel: { decode.cancel() }
    return lock.withLock {
      // A decode cancelled before it ran has no text, which is not the same as nothing said.
      guard failureReason == nil, !cancelled, !decode.isCancelled else { return nil }
      return (texts + [ending]).filter { !$0.isEmpty }.joined(separator: " ")
    }
  }

  /// One segment's text; empty also when it failed, which `failure` then says.
  private func decode(_ segment: Segment) async -> String {
    guard !Task.isCancelled, !lock.withLock({ cancelled || failureReason != nil }) else { return "" }
    let samples = segment.samples.map { Float($0) / 32_768 }
    let analysis = DictationSilenceGate.analyze(
      samples: samples, sampleRate: Double(DictationSegmenter.sampleRate)
    )
    if analysis.loudestWindowDBFS >= DictationSilenceGate.silenceThresholdDBFS {
      lock.withLock { heardLoudSound = true }
    }
    // Room noise alone makes an engine invent words, and the whole file would not show them.
    if analysis.isSilent, !segment.holdsSpeech { return "" }
    do {
      let result = try await engine.transcribeSegment(samples, settings: settings)
      if result.isCapped { fail(.capped) }
      let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
      if text.rangeOfCharacter(from: .alphanumerics) != nil { return text }
      if segment.holdsSpeech || !analysis.isSilent { fail(.emptySpeech) }
    } catch {
      AppLog.dictation.error("Segment transcription failed: \(SpeechEngineLog.describe(error), privacy: .public)")
      fail(.engineError)
    }
    return ""
  }

  private func openSegment(_ classifier: DictationReleaseTail.Classifier?) -> Segment {
    Segment(samples: open, holdsSpeech: DictationSegmenter.holdsSpeech(openFrames[...], classifier: classifier))
  }

  private func dropAudio() {
    open = []
    openFrames = []
    texts = []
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
