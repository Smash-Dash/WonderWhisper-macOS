import Foundation

/// Decides where a recording may be cut while it is still running, from 20 ms frame levels of the
/// 16 kHz samples the engine will hear.
///
/// A segment ends in a pause of 500 ms or more once it is 8 s or longer. When none comes, it is
/// cut at the quietest 100 ms of its last 13 s as it reaches 28 s. The cut is always in the middle of
/// 100 ms of the least sound around, so both sides keep the whole of every word.
struct DictationSegmenter {
  typealias Frame = DictationReleaseTail.Frame

  static let sampleRate = 16_000
  static let frameSamples = 320
  static let shortestSegmentSeconds: TimeInterval = 8
  static let longestSegmentSeconds: TimeInterval = 28
  static let pauseSeconds: TimeInterval = 0.5
  /// How far back a cut without a pause looks for the quietest place.
  static let forcedSearchSeconds: TimeInterval = 13
  /// A cut is in the middle of the quietest stretch this long (100 ms).
  private static let quietestFrames = 5
  /// Sound shorter than this (a click, a breath) is not counted as speech.
  static let speechFrames = 5

  private static func frames(_ seconds: TimeInterval) -> Int {
    Int((seconds / DictationReleaseTail.frameSeconds).rounded())
  }

  /// The number of frames of the open segment to cut off, or nil to keep it open. `open` holds
  /// the open segment's frames, `classifier` the recording's noise floor.
  static func cut(
    open: ArraySlice<Frame>, classifier: DictationReleaseTail.Classifier?
  ) -> Int? {
    guard open.count >= frames(shortestSegmentSeconds) else { return nil }
    if let classifier {
      let pause = frames(pauseSeconds)
      let recent = open.suffix(pause)
      // Quiet throughout: a soft word is not speech, and no pause either. Until something was
      // clearly louder, the floor may be the voice itself.
      if recent.count == pause, recent.allSatisfy(classifier.isQuiet),
         holdsSpeech(open, classifier: classifier) {
        return quietestCentre(recent) - open.startIndex
      }
    }
    guard open.count >= frames(longestSegmentSeconds) else { return nil }
    return quietestCentre(open.suffix(frames(forcedSearchSeconds))) - open.startIndex
  }

  /// The frame index in the middle of the 100 ms with the least energy.
  private static func quietestCentre(_ frames: ArraySlice<Frame>) -> Int {
    let length = quietestFrames
    let powers = frames.map { pow(10, $0.levelDBFS / 10) }
    var best = (start: 0, power: Float.infinity)
    for start in 0...(max(0, powers.count - length)) {
      let power = powers[start..<min(powers.count, start + length)].reduce(0, +)
      if power < best.power { best = (start, power) }
    }
    return frames.startIndex + best.start + length / 2
  }

  /// Whether `frames` hold 100 ms of speech, gaps of up to two frames allowed.
  static func holdsSpeech(
    _ frames: ArraySlice<Frame>, classifier: DictationReleaseTail.Classifier?
  ) -> Bool {
    // Without a floor nothing is known about the room: assume speech.
    guard let classifier else { return true }
    var speech = 0
    var gap = 0
    for frame in frames {
      if classifier.isSpeech(frame) {
        speech += 1
        gap = 0
        if speech >= speechFrames { return true }
      } else {
        gap += 1
        if gap > DictationReleaseTail.extensionGapFrames { speech = 0 }
      }
    }
    return false
  }
}
