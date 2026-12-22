import Foundation

/// What the microphone tap really delivered during one dictation, for the `[Timing]` line.
struct DictationTapDiagnostics: Equatable, Sendable {
  struct Buffer: Equatable, Sendable {
    var frames: Int
    var sampleRate: Double
  }

  /// The first accepted buffers, at most `DictationTapMonitor.bufferLimit`.
  var firstBuffers: [Buffer]
  /// How often a route change replaced the tap.
  var generationChanges: Int
  /// From the end of the last delivered audio to the moment the tap was removed, in seconds.
  /// Negative when the audio's own time runs past the removal. It estimates coverage, not
  /// dropped samples. Nil when either end is unknown.
  var endGap: TimeInterval?
}

/// Collects `DictationTapDiagnostics` for the capture in progress. Used on the audio queue only,
/// so it adds nothing to the real-time tap callback, and it never allocates per buffer.
struct DictationTapMonitor {
  static let bufferLimit = 5

  private var firstBuffers = Array(
    repeating: DictationTapDiagnostics.Buffer(frames: 0, sampleRate: 0), count: bufferLimit
  )
  private var bufferCount = 0
  private var generationChanges = 0
  private var lastEnd: TimeInterval?
  private var removedAt: TimeInterval?
  /// A route change stopped the capture and no new tap has replaced the old one yet.
  private var interrupted = false

  /// A buffer that passed the writer, generation and mono checks. `capturedAt` is the host time
  /// of its first sample; without a valid one the end of the audio is unknown.
  mutating func accept(frames: Int, sampleRate: Double, capturedAt: TimeInterval?) {
    if bufferCount < Self.bufferLimit {
      firstBuffers[bufferCount] = .init(frames: frames, sampleRate: sampleRate)
      bufferCount += 1
    }
    lastEnd = nil
    guard !interrupted, let capturedAt, capturedAt.isFinite, capturedAt > 0,
          sampleRate.isFinite, sampleRate > 0 else { return }
    lastEnd = capturedAt + Double(frames) / sampleRate
  }

  /// A route change stopped the engine: audio delivered before it says nothing about the end.
  mutating func captureInterrupted() {
    interrupted = true
    lastEnd = nil
  }

  mutating func tapReplaced() {
    interrupted = false
    lastEnd = nil
    generationChanges += 1
  }

  /// The capture tap came off, at an uptime read just before the removal. The first removal
  /// counts: a failed warm hold removes the tap again while it stops the engine.
  mutating func tapRemoved(at uptime: TimeInterval) {
    if removedAt == nil { removedAt = uptime }
  }

  /// Read after every buffer queued before the removal has been accepted.
  func diagnostics() -> DictationTapDiagnostics {
    var endGap: TimeInterval?
    if let removedAt, removedAt.isFinite, let lastEnd { endGap = removedAt - lastEnd }
    return DictationTapDiagnostics(
      firstBuffers: Array(firstBuffers.prefix(bufferCount)),
      generationChanges: generationChanges,
      endGap: endGap
    )
  }
}
