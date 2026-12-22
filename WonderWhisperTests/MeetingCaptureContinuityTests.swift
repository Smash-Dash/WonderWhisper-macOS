import Foundation
import AVFoundation
import Testing
@testable import WonderWhisper

/// Native audio through the real capture service: what it saves, and what live consumers get.
struct MeetingCaptureContinuityTests {
  private func constant(_ frames: Int, _ value: Float = 0.5) -> [Float] {
    [Float](repeating: value, count: frames)
  }

  private func frame(_ time: TimeInterval) -> Int { Int((time * 16_000).rounded()) }

  /// Start and end frame of each stretch of chunks with no hole between them.
  private func stretches(_ chunks: [MeetingAudioChunk]) -> [Range<Int>] {
    chunks.reduce(into: []) { result, chunk in
      let start = frame(chunk.startTime)
      let end = start + chunk.samples.count
      if let last = result.last, last.upperBound == start {
        result[result.count - 1] = last.lowerBound..<end
      } else {
        result.append(start..<end)
      }
    }
  }

  @Test func aGapOfTwentyNineMillisecondsIsJitterAndThirtyOneIsAGap() async throws {
    for (gap, isGap) in [(0.029, false), (0.031, true)] {
      let rig = try MeetingCaptureRig()
      try await rig.startTap()
      // 1.0137 s, so a partial native batch is pending when the audio after the gap arrives.
      rig.tap.emit(constant(48_658), rate: 48_000, hostTime: 100)
      let resumed = 100 + 48_658.0 / 48_000 + gap
      rig.tap.emit(constant(48_000), rate: 48_000, hostTime: resumed)
      let files = await rig.service.stop()

      let audioFrames = 96_658.0 / 3
      let saved = try rig.saved(files, .systemAudio)
      #expect(abs(Double(saved.count) - audioFrames - (isGap ? gap * 16_000 : 0)) <= 1)
      let live = stretches(rig.chunks(of: .systemAudio))
      #expect(live.count == (isGap ? 2 : 1))
      if isGap {
        #expect(abs(live[0].upperBound - 16_219) <= 1)
        #expect(live[1].lowerBound - live[0].upperBound == 496)
        // Saved once, as silence, exactly where live audio has its hole.
        #expect(saved[(live[0].upperBound + 2)..<(live[1].lowerBound - 2)].allSatisfy { $0 == 0 })
        #expect(live[1].upperBound == saved.count)
      }
    }
  }

  @Test func aLongTapGapWithoutARebuildIsKeptOnTheTimeline() async throws {
    let rig = try MeetingCaptureRig()
    try await rig.startTap()
    rig.tap.emit(constant(44_100), rate: 44_100, hostTime: 10)
    rig.tap.emit(constant(44_100), rate: 44_100, hostTime: 18.5)
    let files = await rig.service.stop()
    #expect(try rig.saved(files, .systemAudio).count == 152_000)
    #expect(stretches(rig.chunks(of: .systemAudio)) == [0..<16_000, 136_000..<152_000])
  }

  @Test func aShortTapLossIsPaddedOnceAndStaysVisibleLive() async throws {
    let rig = try MeetingCaptureRig()
    try await rig.startTap()
    // 480 lost frames are 10 ms, well inside what a clock step may be.
    var hostTime = 60.0
    for index in 0..<5 {
      let loss = HWSystemTapLoss(packets: 1, frames: 480)
      rig.tap.emit(
        constant(24_000), rate: 48_000, hostTime: hostTime,
        after: index == 0 ? HWSystemTapLoss() : loss
      )
      hostTime += 0.51
    }
    let files = await rig.service.stop()

    let saved = try rig.saved(files, .systemAudio)
    #expect(saved.count == 40_640)
    let expected: [Range<Int>] = [
      0..<8_000, 8_160..<16_160, 16_320..<24_320, 24_480..<32_480, 32_640..<40_640
    ]
    #expect(stretches(rig.chunks) == expected)
    for stretch in expected.dropLast() {
      let end = stretch.upperBound
      let hole = saved[(end + 1)..<(end + 159)]
      #expect(hole.allSatisfy { $0 == 0 })
      #expect(saved[end - 40] > 0.4)
    }
  }

  @Test func aLossIsReconciledWithTheClockNotAddedToIt() async throws {
    // The clock says half a second passed while the tap counted 10 ms: the clock is right.
    let rig = try MeetingCaptureRig()
    try await rig.startTap()
    rig.tap.emit(constant(16_000), rate: 16_000, hostTime: 5)
    rig.tap.emit(
      constant(16_000), rate: 16_000, hostTime: 6.5,
      after: HWSystemTapLoss(packets: 1, frames: 160)
    )
    // A count far beyond the clock only counts up to it, plus jitter.
    rig.tap.emit(
      constant(16_000), rate: 16_000, hostTime: 7.6,
      after: HWSystemTapLoss(packets: 1, frames: 9_000_000)
    )
    let files = await rig.service.stop()
    #expect(try rig.saved(files, .systemAudio).count == 58_080)
    #expect(stretches(rig.chunks) == [0..<16_000, 24_000..<40_000, 42_080..<58_080])
  }

  @Test func aLossBeforeTheFirstAudioOrOfUnknownLengthAddsNothing() async throws {
    let rig = try MeetingCaptureRig()
    try await rig.startTap()
    rig.tap.emit(
      constant(16_000), rate: 16_000, hostTime: 5, after: HWSystemTapLoss(packets: 3, frames: 900)
    )
    rig.tap.emit(
      constant(16_000), rate: 16_000, hostTime: 6, after: HWSystemTapLoss(packets: 1, frames: 0)
    )
    let files = await rig.service.stop()
    #expect(try rig.saved(files, .systemAudio).count == 32_000)
    #expect(stretches(rig.chunks) == [0..<32_000])
  }

  @Test func aLossAtTheEndIsSavedAsSilence() async throws {
    let rig = try MeetingCaptureRig()
    try await rig.startTap()
    rig.tap.emit(constant(48_000), rate: 48_000, hostTime: 5)
    rig.tap.samplesHandler?(Data(), 48_000, .nan, HWSystemTapLoss(packets: 2, frames: 2_400))
    let files = await rig.service.stop()
    let saved = try rig.saved(files, .systemAudio)
    #expect(saved.count == 16_800)
    #expect(saved[16_002...].allSatisfy { $0 == 0 })
    #expect(stretches(rig.chunks) == [0..<16_000])
  }

  @Test func aDelayBetweenDeliveriesAddsNothing() async throws {
    let rig = try MeetingCaptureRig()
    try await rig.startTap()
    rig.tap.emit(constant(8_000), rate: 16_000, hostTime: 5)
    // Late to arrive, but captured on time.
    try await Task.sleep(nanoseconds: 120_000_000)
    rig.tap.emit(constant(8_000), rate: 16_000, hostTime: 5.5)
    let files = await rig.service.stop()
    #expect(try rig.saved(files, .systemAudio).count == 16_000)
    #expect(stretches(rig.chunks) == [0..<16_000])
  }

  @Test func aSameRateRebuildFlushesEverythingInOrderAndDoesNotPadTheConverter() async throws {
    let rig = try MeetingCaptureRig()
    try await rig.startTap()
    let first = MeetingTestAudio.tone(440, rate: 48_000, frames: 16_161)
    rig.tap.emit(first, rate: 48_000, hostTime: 50)
    await rig.service.rebuildSystemTap(reason: "test")
    // Everything before the rebuild is out: three full chunks and the partial one.
    #expect(rig.chunks.map(\.samples.count) == [1_600, 1_600, 1_600, 587])
    rig.tap.emit(first, rate: 48_000, hostTime: 50 + 16_161.0 / 48_000)
    let files = await rig.service.stop()

    let saved = try rig.saved(files, .systemAudio)
    #expect(saved.count == 10_774)
    #expect(stretches(rig.chunks) == [0..<10_774])
    // Live and saved hold the same samples (saved as 16-bit).
    let live = rig.chunks.flatMap(\.samples)
    #expect(zip(live, saved).allSatisfy { abs($0 - $1) < 1e-4 })
  }

  @Test func tapRateChangesWithPartialBuffersStayContiguous() async throws {
    let rig = try MeetingCaptureRig()
    try await rig.startTap()
    var hostTime = 7.0
    var exactFrames = 0.0
    for index in 0..<40 {
      let rate = [48_000.0, 44_100, 16_000, 96_000][index % 4]
      let frames = 5_003 + index * 91
      rig.tap.emit(constant(frames), rate: rate, hostTime: hostTime)
      hostTime += Double(frames) / rate
      exactFrames += Double(frames) * 16_000 / rate
    }
    let files = await rig.service.stop()
    #expect(abs(Double(try rig.saved(files, .systemAudio).count) - exactFrames) <= 1)
    let live = stretches(rig.chunks)
    #expect(abs(Double(live.last?.upperBound ?? 0) - exactFrames) <= 1)
    // The clock in a Double may place an epoch one frame late, never early and never more.
    for (earlier, later) in zip(live, live.dropFirst()) {
      #expect((0...1).contains(later.lowerBound - earlier.upperBound))
    }
  }

  @Test func theScreenCaptureKitFallbackKeepsBothSourcesWhole() async throws {
    let rig = try MeetingCaptureRig()
    try await rig.service.startStream(using: { QuietStream() })
    let system = MeetingTestAudio.tone(500, rate: 48_000, frames: 50_000)
    let microphone = MeetingTestAudio.tone(700, rate: 44_100, frames: 50_000)
    try rig.deliver(system, rate: 48_000, at: 20, source: .systemAudio, channels: 2)
    try rig.deliver(microphone, rate: 44_100, at: 20, source: .microphone)
    let files = await rig.service.stop()
    #expect(rig.errors.isEmpty)
    #expect(abs(try rig.saved(files, .systemAudio).count - 16_667) <= 1)
    #expect(abs(try rig.saved(files, .microphone).count - 18_141) <= 1)
    for source in [MeetingAudioSource.systemAudio, .microphone] {
      #expect(stretches(rig.chunks(of: source)).count == 1)
    }
  }

  @Test func aStreamRestartFlushesTheOldMicrophoneBeforeTheNewOne() async throws {
    let rig = try MeetingCaptureRig()
    let first = QuietStream()
    var streams = [first, QuietStream()]
    try await rig.service.startStream(using: { streams.removeFirst() })
    try rig.deliver(constant(12_345), rate: 48_000, at: 5, source: .microphone)
    rig.service.handleStreamStop(first, error: NSError(domain: "test", code: 1))
    await rig.service.streamRecoveriesFinished()
    #expect(stretches(rig.chunks) == [0..<4_115])
    // The replacement delivers another rate two seconds after the first buffer.
    try rig.deliver(constant(24_000), rate: 24_000, at: 7, source: .microphone)
    let files = await rig.service.stop()
    #expect(stretches(rig.chunks) == [0..<4_115, 32_000..<48_000])
    let saved = try rig.saved(files, .microphone)
    #expect(saved.count == 48_000)
    #expect(saved[4_200..<31_900].allSatisfy { $0 == 0 })
  }

  @Test func stopKeepsTheFinalTail() async throws {
    let rig = try MeetingCaptureRig()
    try await rig.startTap()
    var signal = constant(10_001, 0)
    signal[9_999] = 1
    rig.tap.emit(signal, rate: 48_000, hostTime: 3)
    let files = await rig.service.stop()
    let saved = try rig.saved(files, .systemAudio)
    #expect(saved.count == 3_334)
    #expect(saved.indices.max { abs(saved[$0]) < abs(saved[$1]) } == 3_333)
    #expect(rig.chunks.map(\.samples.count) == [1_600, 1_600, 134])
  }

  @Test func aResumedMeetingAppliesItsOffsetToFilesOnly() async throws {
    let rig = try MeetingCaptureRig(timelineOffset: 120)
    try await rig.startTap()
    rig.tap.emit(constant(48_000), rate: 48_000, hostTime: 900)
    let files = await rig.service.stop()
    #expect(files == ["\(MeetingAudioSource.systemAudio.filenamePrefix)-0001-120000.caf"])
    // The coordinator adds the offset to live chunks, so here they start at zero.
    #expect(stretches(rig.chunks) == [0..<16_000])
  }

  @Test func aNewRecordingStartsWithNothingFromTheLastOne() async throws {
    let rig = try MeetingCaptureRig()
    try await rig.startTap()
    rig.tap.emit(constant(7_000, 0.9), rate: 48_000, hostTime: 500)
    // No stop: a failed start leaves partial audio in the native batch and the converter.
    rig.prepare(segmentIndexes: [.systemAudio: 5])
    try await rig.startTap()
    rig.tap.emit(constant(48_000, 0.1), rate: 48_000, hostTime: 40)
    let files = await rig.service.stop()
    let saved = try rig.saved(files, .systemAudio)
    #expect(saved.count == 16_000)
    #expect(saved.allSatisfy { abs($0) < 0.2 })
    #expect(stretches(rig.chunks) == [0..<16_000])
  }

  @Test func aWriterFailureIsReportedOnce() async throws {
    let rig = try MeetingCaptureRig()
    for index in 1...40 {
      let name = String(format: "%@-%04d.caf", MeetingAudioSource.systemAudio.filenamePrefix, index)
      try Data().write(to: rig.directory.appendingPathComponent(name))
    }
    try await rig.startTap()
    rig.tap.emit(constant(48_000), rate: 48_000, hostTime: 1)
    _ = await rig.service.stop()
    #expect(rig.errors.count == 1)
    #expect(rig.errors.first is MeetingAudioSegmentWriterError)
  }

  @Test func anInvalidTimeKeepsTheAudioAndTheSharedOrigin() async throws {
    let rig = try MeetingCaptureRig()
    try await rig.startTap()
    rig.tap.emit(constant(48_000), rate: 48_000, hostTime: 100)
    rig.tap.emit(constant(4_800), rate: 48_000, hostTime: .nan)
    // Still measured from 100 s: an invalid time must not restart the meeting's clock.
    rig.tap.emit(constant(48_000), rate: 48_000, hostTime: 102)
    let files = await rig.service.stop()
    #expect(try rig.saved(files, .systemAudio).count == 48_000)
    #expect(stretches(rig.chunks) == [0..<17_600, 32_000..<48_000])
  }

  @Test func theMicrophoneIsSavedUngatedAndTheGateSeesNoGaps() async throws {
    let rig = try MeetingCaptureRig()
    try await rig.service.startStream(using: { QuietStream() })
    // Quiet steady noise, which a strict gate turns down.
    var state: UInt32 = 7
    let noise = (0..<144_000).map { _ -> Float in
      state = state &* 1_664_525 &+ 1_013_904_223
      return (Float(state >> 16) / 65_536 - 0.5) * 0.004
    }
    try rig.deliver(noise, rate: 48_000, at: 1, source: .microphone)
    let files = await rig.service.stop()
    let gate = MeetingLiveMicrophoneGate(
      mode: .strict, muteRecorder: MeetingMicrophoneMuteRecorder()
    )
    let gated = rig.chunks.flatMap { gate.process($0) } + gate.flush()
    func power(_ samples: some Sequence<Float>) -> Float { samples.reduce(0) { $0 + $1 * $1 } }
    let live = rig.chunks.flatMap(\.samples)
    let saved = try rig.saved(files, .microphone)
    #expect(saved.count == 48_000)
    #expect(abs(power(saved) / power(live) - 1) < 0.01)
    #expect(power(gated.flatMap(\.samples)) != power(live))
    #expect(stretches(gated) == [0..<48_000])
  }

  @Test func theSameSoundInBothSourcesLinesUpInStereo() async throws {
    let rig = try MeetingCaptureRig()
    try await rig.startTap()
    func click(rate: Double, at time: Double) -> [Float] {
      var samples = constant(Int(rate * 2), 0)
      samples[Int((rate * time).rounded())] = 1
      return samples
    }
    // The microphone starts half a second later, at another rate and with two channels.
    rig.tap.emit(click(rate: 44_100, at: 1.5), rate: 44_100, hostTime: 30)
    try rig.deliver(
      click(rate: 48_000, at: 1), rate: 48_000, at: 30.5, source: .microphone, channels: 2
    )
    _ = await rig.service.stop()

    let aligner = MeetingStereoAligner()
    let frames = rig.chunks.flatMap { aligner.ingest($0) } + aligner.finish()
    func peak(_ samples: [Float]) -> Int? {
      samples.indices.max { abs(samples[$0]) < abs(samples[$1]) }
    }
    #expect(peak(frames.flatMap(\.system)) == 24_000)
    #expect(peak(frames.flatMap(\.microphone)) == 24_000)
    #expect(!aligner.hasDiscardedLateAudio)
  }
}

private final class QuietStream: MeetingCaptureStream {
  func startCapture() async throws {}
  func stopCapture() async throws {}
}
