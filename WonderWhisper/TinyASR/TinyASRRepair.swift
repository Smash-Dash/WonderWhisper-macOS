import Foundation

/// Decodes the speech a pass missed (`TinyASRCoverage`) once more, by itself. Whether the
/// recognizer goes blank depends on where the audio starts and on the beam search, so the same
/// second of speech is tried a few ways until one of them writes something.
enum TinyASRRepair {
  typealias Decode = (_ samples: [Float], _ isGreedy: Bool) throws -> [TinyASRWord]

  /// Silence put around the speech, in seconds. The first is the way of the pass itself.
  private static let attempts: [(lead: Double, trail: Double, isGreedy: Bool)] = [
    (0, 0, false), (0, 0, true), (0.6, 0, false), (0, 1, true), (0.6, 0, true)
  ]

  /// The words with what was missed put in, and how many spans that was.
  static func fill(
    _ words: [TinyASRWord], samples: [Float], decode: Decode
  ) throws -> (words: [TinyASRWord], repaired: Int) {
    var result = words
    var repaired = 0
    // From the end, so the places of earlier spans stay right.
    for span in TinyASRCoverage.missedSpans(in: samples, words: words).reversed() {
      var found = try self.words(in: Array(samples[span.samples]), decode: decode)
      guard !found.isEmpty else { continue }
      if span.index < words.count { found.closeSentence() }
      let start = Double(span.samples.lowerBound) / Double(TinyASRCoverage.sampleRate)
      result.insert(contentsOf: found.map { $0.shifted(by: start) }, at: span.index)
      repaired += 1
    }
    return (result, repaired)
  }

  private static func words(in speech: [Float], decode: Decode) throws -> [TinyASRWord] {
    func silence(_ seconds: Double) -> [Float] {
      [Float](repeating: 0, count: Int(seconds * Double(TinyASRCoverage.sampleRate)))
    }
    for attempt in attempts {
      let padded = silence(attempt.lead) + speech + silence(attempt.trail)
      let words = try decode(padded, attempt.isGreedy)
      if !words.isEmpty { return words.map { $0.shifted(by: -attempt.lead) } }
    }
    return []
  }
}

private extension [TinyASRWord] {
  /// The span's audio ends here, but more was said: no "..." for speech cut off.
  mutating func closeSentence() {
    guard let last, last.text.hasSuffix("...") else { return }
    self[count - 1] = TinyASRWord(
      last.text.dropLast(3) + ".", start: last.start, end: last.end,
      joinsPrevious: last.joinsPrevious)
  }
}
