import AVFoundation
import Darwin
import Foundation
import Testing
@testable import WonderWhisper

/// The adaptive release tail, driven by made-up 20 ms frame levels (no microphone).
/// Release is at t = 0; "speech" is -20 dBFS, the room -70 dBFS.
struct DictationReleaseTailTests {
  private typealias Tail = DictationReleaseTail
  private let release: TimeInterval = 0
  private let speech: Float = -20
  private let room: Float = -70

  /// Frames from `levels`, the first starting `secondsBeforeRelease` before release.
  private func frames(_ levels: [Float], secondsBeforeRelease: TimeInterval) -> [Tail.Frame] {
    levels.enumerated().map { index, level in
      Tail.Frame(start: release - secondsBeforeRelease + Double(index) * Tail.frameSeconds, levelDBFS: level)
    }
  }

  private func repeated(_ level: Float, _ count: Int) -> [Float] { Array(repeating: level, count: count) }

  /// Steps the clock in 10 ms ticks, delivering each frame 20 ms after it ends (a tap late), and
  /// returns how long after release the tail finished.
  private func finishTime(_ all: [Tail.Frame], latency: TimeInterval = 0.02) -> TimeInterval {
    for tick in 0... {
      let now = release + Double(tick) / 100
      let delivered = all.filter { $0.start + Tail.frameSeconds + latency <= now }
      if Tail.decide(frames: delivered, releasedAt: release, now: now) == .finish { return now - release }
    }
    return .infinity
  }

  @Test func wrappedFramesMatchSlidingWindowThroughCancellationAndReset() async {
    let ring = DictationReleaseTailFrames()
    for speechCount in [0, 17, 40] {
      let all = frames(repeated(room, 3_000) + repeated(speech, speechCount) + repeated(room, 40),
                       secondsBeforeRelease: 60)
      for (index, frame) in all.enumerated() {
        ring.append(frame)
        guard index >= 2_999 else { continue }
        let snapshot = ring.snapshotAndCount()
        let expected = Array(all[...index].suffix(1_500))
        #expect(snapshot.appended == index + 1)
        #expect(snapshot.frames == expected)
        let now = frame.start + Tail.frameSeconds
        let actual = Tail.decide(frames: snapshot.frames, releasedAt: 0, now: now)
        #expect(actual == Tail.decide(frames: expected, releasedAt: 0, now: now))
        if now < 0.2 { #expect(actual == .keepRecording) }
        if now >= 0.6 { #expect(actual == .finish) }
      }
      let wait = Task { await ring.waitForAppend(after: all.count, timeoutNanoseconds: 5_000_000_000) }
      wait.cancel()
      await wait.value
      #expect(ring.snapshotAndCount().frames == Array(all.suffix(1_500)))
      ring.reset()
      #expect(ring.snapshotAndCount().frames.isEmpty)
      #expect(ring.snapshotAndCount().appended == 0)
    }
  }

  @Test func aWordAfterAPauseIsKept() {
    // 240 ms of quiet before release, then a word starting 100 ms after it: the tail never
    // ends before the fixed 200 ms, so the start of the word is recorded.
    let after = repeated(room, 5) + repeated(speech, 4) + repeated(room, 40)
    let all = frames(repeated(speech, 50) + repeated(room, 12) + after, secondsBeforeRelease: 1.24)
    #expect(finishTime(all) >= 0.2)
  }

  @Test func stillTalkingAtTwoHundredMillisecondsExtendsUntilQuiet() {
    // Speech runs to 350 ms after release, then the room: stop after 8 quiet frames.
    let all = frames(repeated(room, 20) + repeated(speech, 50) + repeated(speech, 17) + repeated(room, 40),
                     secondsBeforeRelease: 1.4)
    let finished = finishTime(all)
    // 340 ms of speech + 160 ms of quiet + delivery.
    #expect(finished > 0.48 && finished < 0.54)
  }

  @Test func talkingStraightThroughStopsAtSixHundredMilliseconds() {
    let all = frames(repeated(room, 20) + repeated(speech, 120), secondsBeforeRelease: 1.4)
    #expect(abs(finishTime(all) - 0.6) < 0.011)
  }

  @Test func shortGapsBetweenSyllablesStillCountAsTalking() {
    // Speech with a 40 ms gap every 100 ms, past the 200 ms mark.
    let syllables = (0..<10).flatMap { _ in repeated(speech, 5) + repeated(room, 2) }
    let all = frames(repeated(room, 20) + syllables + repeated(room, 40), secondsBeforeRelease: 0.8)
    #expect(finishTime(all) > 0.2)
  }

  @Test func withoutSpeechTheTailIsFixed() {
    let all = frames(repeated(room, 100), secondsBeforeRelease: 1.0)
    #expect(abs(finishTime(all) - 0.2) < 0.011)
  }

  @Test func aGapInTheQuietRunDoesNotEndTheExtension() {
    // Speech past the 200 ms mark, then 4 quiet frames, 80 ms of undelivered audio and more
    // quiet: the missing audio cannot prove quiet, so 8 quiet frames are counted after the gap.
    var all = frames(repeated(room, 20) + repeated(speech, 50) + repeated(speech, 12) + repeated(room, 40),
                     secondsBeforeRelease: 1.4)
    all.removeSubrange(86..<90)
    #expect(abs(finishTime(all) - 0.58) < 0.011)
  }

  @Test func irregularTimestampsNeverProveQuiet() {
    // Speech past the mark, then 8 quiet frames with one timestamp (20 ms of audio, not 160 ms),
    // or running backwards: quiet is not proven, so the tail runs to the cap.
    let speaking = frames(repeated(room, 20) + repeated(speech, 50) + repeated(speech, 12), secondsBeforeRelease: 1.4)
    let same = speaking + Array(repeating: Tail.Frame(start: 0.24, levelDBFS: room), count: 8)
    #expect(finishTime(same) == 0.6)
    let backwards = speaking + (0..<8).map { Tail.Frame(start: 0.40 - Double($0) * Tail.frameSeconds, levelDBFS: room) }
    #expect(finishTime(backwards) == 0.6)
  }

  @Test func theTailNeverEndsBeforeExactlyTwoHundredMilliseconds() {
    #expect(Tail.decide(frames: [], releasedAt: release, now: release + 0.199_999_5) == .keepRecording)
    #expect(Tail.decide(frames: [], releasedAt: release, now: release + 0.2) == .finish)
    #expect(Tail.decide(frames: [], releasedAt: 1_000, now: 1_000.199_999_5) == .keepRecording)
  }

  /// One nanosecond short of the floor keeps recording, whatever the frames say; the floor
  /// itself ends a quiet tail.
  @Test func theFloorIsExactToTheNanosecond() {
    let quiet = frames(repeated(room, 60), secondsBeforeRelease: 1.0)
    for delivered in [[], quiet] {
      #expect(Tail.decide(frames: delivered, releasedAt: 0, now: 0.199_999_999) == .keepRecording)
      #expect(Tail.decide(frames: delivered, releasedAt: 0, now: 0.2) == .finish)
    }
    #expect(Tail.nanosecondsUntilNextDeadline(releasedAt: 0, now: 0.199_999_999) == 1)
    #expect(Tail.nanosecondsUntilNextDeadline(releasedAt: 0, now: 0.2) == 400_000_000)
  }

  @Test func noFramesMeansTheFixedTailAndAStalledStreamCannotHang() {
    #expect(Tail.decide(frames: [], releasedAt: release, now: release + 0.19) == .keepRecording)
    #expect(Tail.decide(frames: [], releasedAt: release, now: release + 0.2) == .finish)
    // Speech that stops arriving mid-extension still ends at the cap.
    let stalled = frames(repeated(room, 20) + repeated(speech, 30), secondsBeforeRelease: 0.4)
    #expect(Tail.decide(frames: stalled, releasedAt: release, now: release + 0.59) == .keepRecording)
    #expect(Tail.decide(frames: stalled, releasedAt: release, now: release + 0.6) == .finish)
  }

  @Test func theTailNeverEndsBeforeTwoHundredMilliseconds() {
    // Seeded random speech/quiet patterns around release: adaptive logic only ever extends.
    var state: UInt64 = 42
    func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state >> 33
    }
    let levels: [Float] = [speech, -35, -55, -62, room, room, room]
    for _ in 0..<300 {
      var pattern: [Float] = repeated(speech, 20)
      while pattern.count < 120 {
        pattern += repeated(levels[Int(next() % UInt64(levels.count))], 1 + Int(next() % 8))
      }
      let finished = finishTime(frames(pattern, secondsBeforeRelease: 1.4))
      #expect(finished >= 0.2 && finished <= 0.6)
    }
  }

  /// One frame far below the room (a dropout) must not turn the room's own noise into speech.
  @Test func oneStrayQuietFrameDoesNotMakeRoomNoiseSpeech() throws {
    let noise: Float = -60
    let all = frames([-90] + repeated(noise, 20) + repeated(speech, 50) + repeated(noise, 60),
                     secondsBeforeRelease: 1.6)
    let classifier = try #require(Tail.Classifier(all))
    #expect(abs(classifier.floorDBFS - noise) < 1.1)
    let roomFrame = Tail.Frame(start: 0, levelDBFS: noise)
    #expect(classifier.isQuiet(roomFrame) && !classifier.isSpeech(roomFrame))
    #expect(abs(finishTime(all) - 0.2) < 0.011)
  }

  /// A soft trailing sound well above the room is never the floor, and never quiet.
  @Test func aSoftEndingIsNotTheFloor() throws {
    let soft: Float = -58
    let all = frames(repeated(room, 6) + repeated(speech, 50) + repeated(soft, 40), secondsBeforeRelease: 1.4)
    let classifier = try #require(Tail.Classifier(all))
    #expect(abs(classifier.floorDBFS - room) < 0.01)
    #expect(!classifier.isQuiet(Tail.Frame(start: 0, levelDBFS: soft)))
  }

  /// Only 60 ms of room, then a voice without a break: every 100 ms has the voice in it, and
  /// taking that for the room would end the tail in the middle of a word.
  @Test func aShortStretchOfRoomIsStillTheFloor() throws {
    let all = frames(repeated(room, 3) + repeated(-30, 100), secondsBeforeRelease: 1)
    let classifier = try #require(Tail.Classifier(all))
    #expect(classifier.floorDBFS == room)
    #expect(classifier.isSpeech(Tail.Frame(start: 0, levelDBFS: -30)))
    #expect(finishTime(all) >= 0.6, "still talking at 200 ms")
  }

  /// 60 ms of pause is all the room there is, and the soft word after it goes on past 200 ms.
  @Test func aSoftWordAfterAShortPauseKeepsTheTailRunning() {
    let all = frames(
      repeated(-20, 97) + repeated(-80, 3) + repeated(-43, 17) + repeated(-80, 40),
      secondsBeforeRelease: 2
    )
    #expect(finishTime(all) >= 0.34)
  }

  /// No room at all but the 40 ms at the end: the 100 ms dip is a sound of the voice's own, and
  /// taking it for the room would end the tail as the word does.
  @Test func aDipInTheVoiceIsNotTheRoom() throws {
    let all = frames(
      repeated(-25, 70) + repeated(-44, 5) + repeated(-42, 8) + repeated(-65, 40),
      secondsBeforeRelease: 1.5
    )
    let atMark = Array(all[..<85])
    #expect(try #require(Tail.Classifier(atMark)).floorDBFS == -65)
    #expect(Tail.decide(frames: atMark, releasedAt: 0, now: 0.2) == .keepRecording)
  }

  /// Dips of 40 ms are all that shows the room of someone who never pauses, in a recording that
  /// has a steady soft stretch as well.
  @Test func shortDipsInARunOfWordsStillShowTheRoom() {
    let words = (0..<12).flatMap { _ in repeated(-50, 6) + repeated(-75, 2) }
    let all = frames(repeated(speech, 20) + repeated(-50, 12) + words, secondsBeforeRelease: 1.2)
    #expect(finishTime(all) >= 0.6)
  }

  /// One pair of low frames is all that shows the room under a steady fan. Left out as a
  /// dropout, the fan would be the floor and the soft word at the end cut off.
  @Test func aSinglePairOfLowFramesIsTheRoom() {
    let all = frames(
      repeated(-50, 10) + repeated(-20, 100) + repeated(-70, 2) + repeated(-43, 17) + repeated(-70, 40),
      secondsBeforeRelease: 2.24
    )
    #expect(finishTime(all) >= 0.5)
  }

  /// It was quiet at the start and a fan has run for 35 s since: the fan is the room now, and
  /// not speech that keeps the tail running.
  @Test func aRoomThatGotLouderDoesNotKeepTheTailRunning() {
    let ring = DictationReleaseTailFrames()
    let talking = (0..<34).flatMap { _ in repeated(-20, 40) + repeated(-50, 10) }
    let all = repeated(-70, 20) + talking + repeated(-20, 50) + repeated(-50, 9)
    frames(all, secondsBeforeRelease: 35.4).forEach(ring.append)
    let heard = ring.snapshotAndCount()
    #expect(heard.room.floor == -70, "early work still goes by the whole recording")
    let decision = Tail.decide(frames: heard.frames, room: heard.room, releasedAt: 0, now: 0.2)
    #expect(decision == .finish)
  }

  /// After 31 s without a pause the last word is soft, steady and over 200 ms long: it looks like
  /// a room of its own. The one low frame before it, as quiet as the start, says it is not.
  @Test func aSoftLastWordDoesNotBecomeTheRoom() {
    let ring = DictationReleaseTailFrames()
    let before = repeated(-60, 20) + repeated(-20, 1_550) + [-60] + repeated(-48, 2)
    var arriving = frames(before + repeated(-48, 17) + repeated(-60, 40), secondsBeforeRelease: 31.46)[...]
    var finished: TimeInterval?
    for tick in 0...60 where finished == nil {
      let now = Double(tick) / 100
      // Each frame arrives 20 ms after it ends.
      while let next = arriving.first, next.start + 0.04 <= now + 0.000_1 {
        ring.append(next)
        arriving.removeFirst()
      }
      let heard = ring.snapshotAndCount()
      if Tail.decide(frames: heard.frames, room: heard.room, releasedAt: 0, now: now) == .finish {
        finished = now
      }
    }
    #expect(finished == 0.52, "the word ends at 340 ms, then 160 ms of quiet")
  }

  /// The pause was 40 s ago, longer than the levels are kept, and the user has not stopped since.
  @Test func theRoomIsRememberedForTheWholeRecording() {
    let ring = DictationReleaseTailFrames()
    let voice = (0..<2_011).map { $0.isMultiple(of: 50) ? Float(-34) : -28 }
    frames(repeated(room, 12) + voice, secondsBeforeRelease: 40.24).forEach(ring.append)
    let heard = ring.snapshotAndCount()
    #expect(heard.frames.allSatisfy { $0.levelDBFS > -40 }, "the pause is no longer in them")
    #expect(ring.room.floor == room)
    let decision = Tail.decide(frames: heard.frames, room: heard.room, releasedAt: 0, now: 0.2)
    #expect(decision == .keepRecording)
  }

  /// Frames with a gap after every one (32 ms buffers hold one 20 ms frame) never prove a
  /// room: the quietest frame is the floor, as before.
  @Test func withoutAdjoiningFramesTheQuietestFrameIsTheFloor() throws {
    let spaced = [room, -30, -64, -20, -61, -25, -62, -28, -63, -29, -66].enumerated().map {
      Tail.Frame(start: Double($0.offset) * 0.032, levelDBFS: $0.element)
    }
    #expect(try #require(Tail.Classifier(spaced)).floorDBFS == room)
  }

  @Test func theEndingSaysWhyTheTailEnded() async throws {
    func ending(_ levels: [Float], at now: TimeInterval) async throws -> Tail.Ending {
      let ring = DictationReleaseTailFrames()
      frames(levels, secondsBeforeRelease: 1.4).forEach(ring.append)
      return try await Tail.waitUntilFinished(frames: ring, releasedAt: 0, clock: { now })
    }
    let talking = repeated(room, 20) + repeated(speech, 62)
    let quiet = try await ending(repeated(room, 100), at: 0.2)
    #expect(quiet.reason == .standard && abs((quiet.floorDBFS ?? 0) - room) < 0.01)
    #expect(try await ending(talking + repeated(room, 10), at: 0.45).reason == .quiet)
    #expect(try await ending(talking + repeated(speech, 20), at: 0.6).reason == .cap)
    #expect(try await ending([], at: 0.2) == Tail.Ending(reason: .standard))
  }

  @Test func captureHostTimeSharesTheDictationClock() {
    // Frames are stamped with the tap's host time and compared with `DictationClock` uptime.
    let hostNow = AVAudioTime.seconds(forHostTime: mach_absolute_time())
    #expect(abs(hostNow - DictationClock.now()) < 0.05)
  }
}
