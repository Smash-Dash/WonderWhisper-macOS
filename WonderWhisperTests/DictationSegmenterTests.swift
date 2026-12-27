import Foundation
import Testing
@testable import WonderWhisper

/// Where a running recording may be cut, from frame levels alone.
struct DictationSegmenterTests {
  private typealias Tail = DictationReleaseTail

  /// 20 ms frames: each run is a level and how long it lasts.
  private func frames(_ runs: [(level: Float, seconds: Double)]) -> [Tail.Frame] {
    var result: [Tail.Frame] = []
    for run in runs {
      for _ in 0..<Int((run.seconds / Tail.frameSeconds).rounded()) {
        result.append(.init(start: Double(result.count) * Tail.frameSeconds, levelDBFS: run.level))
      }
    }
    return result
  }

  private func cut(_ runs: [(level: Float, seconds: Double)]) -> Int? {
    let open = frames(runs)
    return DictationSegmenter.cut(open: open[...], classifier: .init(open))
  }

  /// From the first sample on nothing but a voice: its level is all the floor there is.
  @Test func steadySoundWithoutAnythingLouderIsNotAPause() {
    #expect(cut([(-20, 12)]) == nil)
    #expect(cut([(-28, 0.2), (-20, 5), (-27, 7)]) == nil)
  }

  @Test func aPauseCutsOnlyAfterEightSeconds() throws {
    #expect(cut([(-20, 7), (-60, 0.5)]) == nil)
    let place = try #require(cut([(-20, 8), (-60, 0.5)]))
    #expect((400..<425).contains(place), "inside the pause")
  }

  @Test func aPauseShorterThanHalfASecondDoesNotCut() {
    #expect(cut([(-20, 9), (-60, 0.48)]) == nil)
    #expect(cut([(-20, 9), (-60, 0.5)]) != nil)
    // The pause has to be the last thing heard: 500 ms with a word in it is no pause.
    #expect(cut([(-60, 1), (-20, 9), (-60, 0.3), (-20, 0.1), (-60, 0.2)]) == nil)
  }

  /// Too soft for speech and too loud for the room: a pause is quiet all the way through.
  @Test func aSoftStretchIsNoPause() {
    #expect(cut([(-60, 0.5), (-20, 9), (-52, 0.5)]) == nil)
    #expect(cut([(-60, 0.5), (-20, 9), (-60, 0.3), (-52, 0.02), (-60, 0.18)]) == nil)
    #expect(cut([(-60, 0.5), (-20, 9), (-55, 0.5)]) != nil)
  }

  @Test func withoutAPauseItCutsAtTheQuietestPlaceByTwentyEightSeconds() throws {
    #expect(cut([(-60, 0.2), (-20, 27.7)]) == nil)
    let dip: [(level: Float, seconds: Double)] = [
      (-60, 0.2), (-20, 19.8), (-34, 0.1), (-20, 5), (-30, 0.1), (-20, 2.8)
    ]
    let place = try #require(cut(dip))
    #expect((1_000..<1_005).contains(place), "the deepest dip of the last 13 s, not the later one")
  }

  @Test func aForcedCutNeverReachesBackToAShortSegment() throws {
    // The quietest place of all is at 5 s, too early to cut.
    let place = try #require(cut([(-20, 5), (-60, 0.2), (-20, 22.8)]))
    #expect(Double(place) * Tail.frameSeconds >= DictationSegmenter.shortestSegmentSeconds)
  }

  @Test func withoutANoiseFloorOnlyTheLengthCuts() {
    let quiet = frames([(-20, 9), (-60, 1)])
    #expect(DictationSegmenter.cut(open: quiet[...], classifier: nil) == nil)
    let long = frames([(-20, 28)])
    #expect(DictationSegmenter.cut(open: long[...], classifier: nil) != nil)
  }

  @Test func aClickIsNotSpeechAndAWordIs() {
    let click = frames([(-60, 1), (-20, 0.04), (-60, 1)])
    #expect(!DictationSegmenter.holdsSpeech(click[...], classifier: .init(click)))
    let word = frames([(-60, 1), (-20, 0.1), (-60, 1)])
    #expect(DictationSegmenter.holdsSpeech(word[...], classifier: .init(word)))
    #expect(DictationSegmenter.holdsSpeech(click[...], classifier: nil), "unknown room: assume speech")
  }
}
