import Foundation

/// Tells, while a recording is still running, that the finished one will pass
/// `DictationSilenceGate`: one of the gate's own complete windows is loud enough already. The
/// windows are the ones the gate takes from the file, counted from its first sample, so nothing
/// recorded later can take that back.
struct DictationSilenceGateWatch {
  /// How much louder than the gate asks a window has to be, in dB.
  static let margin: Double = 1

  private(set) var hasPassed = false
  /// The samples from the start of the next window on.
  private var pending: [Float] = []
  private let window: Int
  private let hop: Int

  init(sampleRate: Double) {
    window = Int((DictationSilenceGate.windowSeconds * sampleRate).rounded())
    hop = Int((DictationSilenceGate.hopSeconds * sampleRate).rounded())
  }

  /// The next samples of the file, as they were written to it.
  mutating func note(_ samples: UnsafeBufferPointer<Int16>) {
    guard !hasPassed else { return }
    pending.append(contentsOf: samples.lazy.map { Float($0) / 32_768 })
    var start = 0
    while start + window <= pending.count {
      let level = pending.withUnsafeBufferPointer {
        DictationSilenceGate.dcRemovedLevel($0, start: start, end: start + window)
      }
      if level >= DictationSilenceGate.silenceThresholdDBFS + Self.margin {
        hasPassed = true
        pending = []
        return
      }
      start += hop
    }
    pending.removeFirst(start)
  }
}
