import Accelerate
import Foundation

/// Finds speech that no recognized word covers. The recognizer sometimes writes nothing for a
/// whole sentence it heard well (upstream: "the model goes blank on some short sentences"), and
/// at the end of a live session drops words that were on screen.
enum TinyASRCoverage {
  struct MissedSpan: Equatable {
    /// Samples from the end of the word before to just ahead of the word after.
    let samples: Range<Int>
    /// Where words found there belong.
    let index: Int
  }

  static let sampleRate = 16_000
  /// 30 ms.
  private static let window = 480
  private static let shortestGap = 0.8
  /// This much of a gap must be as loud as speech.
  private static let shortestSpeech = 0.6

  static func missedSpans(in samples: [Float], words: [TinyASRWord]) -> [MissedSpan] {
    let levels = stride(from: 0, to: samples.count - window, by: window).map {
      20 * log10(max(vDSP.rootMeanSquare(samples[$0..<$0 + window]), 1e-6))
    }
    let ordered = levels.sorted()
    guard let loudest = ordered.last else { return [] }
    // Measured against this recording's own background and voice.
    let floor = ordered[ordered.count / 10]
    let voice = ordered.isEmpty ? loudest : ordered[ordered.count * 95 / 100]
    let threshold = max(floor + 10, voice - 25)

    var spans: [MissedSpan] = []
    func check(from start: Double, to end: Double, index: Int) {
      guard end - start >= shortestGap else { return }
      let first = max(0, Int(start * Double(sampleRate)))
      let last = min(samples.count, Int(end * Double(sampleRate)))
      guard first < last else { return }
      let inside = levels[min(first / window, levels.count)..<min(last / window, levels.count)]
      let speech = Double(inside.count { $0 > threshold } * window) / Double(sampleRate)
      if speech >= shortestSpeech { spans.append(MissedSpan(samples: first..<last, index: index)) }
    }
    var covered = 0.0
    for (index, word) in words.enumerated() where !word.isLineBreak {
      // The next word's first sound would be taken for a word of its own.
      check(from: covered, to: word.start - 0.1, index: index)
      covered = max(covered, word.end)
    }
    check(from: covered, to: Double(samples.count) / Double(sampleRate), index: words.count)
    return spans
  }
}
