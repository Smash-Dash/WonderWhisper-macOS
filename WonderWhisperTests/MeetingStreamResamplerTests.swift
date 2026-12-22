import Foundation
import AVFoundation
import FluidAudio
import Testing
@testable import WonderWhisper

struct MeetingStreamResamplerTests {
  private static let rates: [Double] = [8_000, 16_000, 44_100, 48_000, 96_000]
  /// Buffers from one frame to more than one conversion batch, never lined up with 100 ms.
  private static let irregularSizes = [1, 37, 512, 4_800, 4_097, 480, 9_001, 3]

  /// Runs `samples` through one epoch and returns everything it produced, checking that each
  /// piece starts exactly where the one before ended.
  private func resample(
    _ samples: [Float],
    rate: Double,
    sizes: [Int],
    startTime: Double = 0
  ) throws -> [Float] {
    let resampler = MeetingStreamResampler()
    var output: [Float] = []
    func collect(_ audio: MeetingResampledAudio?) {
      guard let audio else { return }
      #expect(abs(audio.startTime - startTime - Double(output.count) / 16_000) < 1e-9)
      output += audio.samples
    }
    for slice in MeetingTestAudio.split(samples, sizes: sizes) {
      collect(try resampler.append(Array(slice), sampleRate: rate, startTime: nil))
    }
    collect(try resampler.finish())
    return output
  }

  /// The whole signal through a new converter as a single buffer: no seams are possible.
  private func oneShot(_ samples: [Float], rate: Double) throws -> [Float] {
    guard rate != 16_000 else { return samples }
    let input = try MeetingTestAudio.format(rate: rate, channels: 1, interleaved: false)
    let output = try MeetingTestAudio.format(rate: 16_000, channels: 1, interleaved: false)
    let converter = try #require(MeetingStreamResampler.makeConverter(from: input, to: output))
    let source = try #require(AVAudioPCMBuffer(
      pcmFormat: input, frameCapacity: AVAudioFrameCount(samples.count)
    ))
    source.frameLength = AVAudioFrameCount(samples.count)
    source.floatChannelData?[0].update(from: samples, count: samples.count)
    let result = try #require(AVAudioPCMBuffer(
      pcmFormat: output,
      frameCapacity: AVAudioFrameCount(Double(samples.count) * 16_000 / rate) + 4_096
    ))
    var supplied = false
    var error: NSError?
    let status = converter.convert(to: result, error: &error) { _, outStatus in
      outStatus.pointee = supplied ? .endOfStream : .haveData
      defer { supplied = true }
      return supplied ? nil : source
    }
    try #require(status != .error)
    let channel = try #require(result.floatChannelData?[0])
    return Array(UnsafeBufferPointer(start: channel, count: Int(result.frameLength)))
  }

  private func largestDifference(_ left: [Float], _ right: [Float]) -> Float {
    zip(left, right).map { abs($0 - $1) }.max() ?? 0
  }

  @Test(arguments: rates)
  func irregularBuffersMatchAOneShotConversion(rate: Double) throws {
    let frames = Int(rate * 2) + 137
    let signals = [
      MeetingTestAudio.impulses(every: Int(rate / 10), frames: frames),
      MeetingTestAudio.tone(1_000, rate: rate, frames: frames),
      MeetingTestAudio.sweep(100, min(7_000, rate * 0.45), rate: rate, frames: frames)
    ]
    for signal in signals {
      let reference = try oneShot(signal, rate: rate)
      let output = try resample(signal, rate: rate, sizes: Self.irregularSizes)
      #expect(abs(Double(output.count) - Double(frames) * 16_000 / rate) <= 1)
      #expect(abs(output.count - reference.count) <= 1)
      #expect(largestDifference(output, reference) < 1e-6)
    }
  }

  @Test(arguments: rates)
  func anImpulseOnASeamStaysAtItsOwnTime(rate: Double) throws {
    let spacing = Int(rate / 10)
    let signal = MeetingTestAudio.impulses(every: spacing, frames: spacing * 10 + 1_000)
    let output = try resample(signal, rate: rate, sizes: [spacing])
    for index in 1...10 {
      let center = index * 1_600
      let window = output[(center - 40)...min(output.count - 1, center + 40)]
      #expect(window.indices.max { abs(window[$0]) < abs(window[$1]) } == center)
    }
  }

  @Test(arguments: [44_100.0, 48_000, 96_000])
  func aToneHasNoTenHertzSidebands(rate: Double) throws {
    let signal = MeetingTestAudio.tone(1_003, rate: rate, frames: Int(rate * 5))
    let output = try resample(signal, rate: rate, sizes: [512])
    // The previous behaviour: every 100 ms through a conversion that starts and ends in silence.
    let batch = Int(rate / 10)
    let fluidAudio = AudioConverter()
    let seamed = try MeetingTestAudio.split(signal, sizes: [batch]).flatMap {
      try fluidAudio.resample(Array($0), from: rate)
    }
    func worstSideband(_ samples: [Float]) -> Double {
      let steady = samples[8_000..<72_000]
      let carrier = MeetingTestAudio.level(of: 1_003, in: steady)
      return [10.0, 20, 30, 50, 100].flatMap { [1_003 - $0, 1_003 + $0] }
        .map { MeetingTestAudio.level(of: $0, in: steady) - carrier }.max() ?? 0
    }
    let continuous = worstSideband(output)
    let control = worstSideband(seamed)
    #expect(continuous < -110, "continuous \(continuous) dB, per 100 ms \(control) dB")
    #expect(control > continuous + 30, "continuous \(continuous) dB, per 100 ms \(control) dB")
  }

  @Test(arguments: rates)
  func veryShortAudioKeepsItsLength(rate: Double) throws {
    for frames in [1, 2, 3, 7, 50, 100, 333, 1_000] {
      let output = try resample(
        [Float](repeating: 0.5, count: frames), rate: rate, sizes: [frames], startTime: 0
      )
      #expect(abs(Double(output.count) - Double(frames) * 16_000 / rate) <= 0.5 + 1e-9)
    }
  }

  @Test func rateSwitchesWithPartialBuffersNeverAddUpRounding() throws {
    let resampler = MeetingStreamResampler()
    var expected = 0.0
    var end = 0
    func check(_ audio: MeetingResampledAudio?) {
      guard let audio else { return }
      // No hole and no overlap, even where the converter was replaced.
      #expect(Int((audio.startTime * 16_000).rounded()) == end)
      end += audio.samples.count
    }
    for round in 0..<300 {
      let rate = [48_000.0, 44_100, 16_000, 8_000, 96_000][round % 5]
      let frames = 1_001 + round * 7 % 613
      #expect(resampler.isBoundary(before: nil, sampleRate: rate) == (round > 0))
      check(try resampler.finish())
      #expect(abs(Double(end) - expected) <= 1)
      check(try resampler.append(
        [Float](repeating: 0.1, count: frames), sampleRate: rate, startTime: nil
      ))
      expected += Double(frames) * 16_000 / rate
    }
    check(try resampler.finish())
    #expect(abs(Double(end) - expected) <= 1)
  }

  /// 11,025 Hz has the same uneven ratio to 16 kHz as 44,100 Hz and converts in half the time.
  @Test func twoHoursOfAudioDoNotDrift() throws {
    let resampler = MeetingStreamResampler()
    let rate = 11_025.0
    let total = Int(rate) * 7_200
    let buffer = [Float](repeating: 0.1, count: 1_031)
    var received = 0
    var end = 0
    var largestLag = 0.0
    var misplaced = 0
    func collect(_ audio: MeetingResampledAudio?) {
      guard let audio else { return }
      if Int((audio.startTime * 16_000).rounded()) != end { misplaced += 1 }
      end += audio.samples.count
    }
    while received < total {
      let count = min(buffer.count, total - received)
      let samples = count == buffer.count ? buffer : Array(buffer[..<count])
      collect(try resampler.append(
        samples, sampleRate: rate, startTime: Double(received) / rate
      ))
      received += count
      largestLag = max(largestLag, Double(received) / rate - Double(end) / 16_000)
    }
    collect(try resampler.finish())
    #expect(misplaced == 0)
    #expect(largestLag < 0.25)
    #expect(abs(end - 7_200 * 16_000) <= 1)
  }

  @Test func onlyForwardGapsBeyondThirtyMillisecondsAndRateChangesAreBoundaries() throws {
    let resampler = MeetingStreamResampler()
    #expect(!resampler.isBoundary(before: 5, sampleRate: 48_000))
    // Ends at 1.01 s, with a partial native batch still pending.
    _ = try resampler.append(
      [Float](repeating: 0.1, count: 48_480), sampleRate: 48_000, startTime: 0
    )
    #expect(!resampler.isBoundary(before: 1.01, sampleRate: 48_000))
    #expect(!resampler.isBoundary(before: 1.039, sampleRate: 48_000))
    #expect(resampler.isBoundary(before: 1.041, sampleRate: 48_000))
    #expect(resampler.isBoundary(before: 60, sampleRate: 48_000))
    #expect(!resampler.isBoundary(before: 0.2, sampleRate: 48_000))
    #expect(!resampler.isBoundary(before: nil, sampleRate: 48_000))
    #expect(!resampler.isBoundary(before: 1.01, sampleRate: 48_000.2))
    #expect(resampler.isBoundary(before: 1.01, sampleRate: 44_100))
  }

  @Test func jitterIsNotAGapButAClockThatKeepsSlippingIs() throws {
    let resampler = MeetingStreamResampler()
    let buffer = [Float](repeating: 0.1, count: 480)
    for index in 0..<500 {
      let jitter = index % 2 == 0 ? 0.012 : -0.012
      let time = Double(index) * 0.01 + (index == 0 ? 0 : jitter)
      #expect(!resampler.isBoundary(before: time, sampleRate: 48_000))
      _ = try resampler.append(buffer, sampleRate: 48_000, startTime: time)
    }
    // 1.01 ms late per buffer: each step is tiny, together they pass 30 ms.
    var firstBoundary: Int?
    for index in 0..<60 where firstBoundary == nil {
      let time = 5 + Double(index) * 0.01101
      if resampler.isBoundary(before: time, sampleRate: 48_000) { firstBoundary = index }
      _ = try resampler.append(buffer, sampleRate: 48_000, startTime: time)
    }
    #expect(firstBoundary == 30)
  }

  @Test func anEpochNeverStartsBeforeThePreviousOneEnded() throws {
    let resampler = MeetingStreamResampler()
    let second = [Float](repeating: 0.1, count: 48_000)
    _ = try resampler.append(second, sampleRate: 48_000, startTime: 2)
    _ = try resampler.finish()
    let backwards = try #require(
      try resampler.append(second, sampleRate: 48_000, startTime: 1)
    )
    #expect(backwards.startTime == 3)
    _ = try resampler.finish()
    let forwards = try #require(
      try resampler.append(second, sampleRate: 48_000, startTime: 4.5)
    )
    #expect(forwards.startTime == 4.5)
    resampler.reset()
    let fresh = try #require(try resampler.append(second, sampleRate: 48_000, startTime: 0))
    #expect(fresh.startTime == 0)
  }

  @Test func eachEpochBuildsOneConverterAndSixteenKilohertzBuildsNone() throws {
    var built = 0
    let resampler = MeetingStreamResampler(makeConverter: {
      built += 1
      return MeetingStreamResampler.makeConverter(from: $0, to: $1)
    })
    for _ in 0..<600 {
      _ = try resampler.append(
        [Float](repeating: 0.1, count: 4_800), sampleRate: 48_000, startTime: nil
      )
    }
    _ = try resampler.finish()
    #expect(built == 1)
    let signal = MeetingTestAudio.sweep(100, 7_000, rate: 16_000, frames: 5_000)
    var output = try resampler.append(signal, sampleRate: 16_000, startTime: nil)?.samples ?? []
    output += try resampler.finish()?.samples ?? []
    #expect(output == signal)
    #expect(built == 1)
    _ = try resampler.append(
      [Float](repeating: 0.1, count: 4_800), sampleRate: 48_000, startTime: nil
    )
    #expect(built == 2)
  }

  @Test func aConverterThatCannotBeBuiltIsAnError() throws {
    var fails = true
    let resampler = MeetingStreamResampler(makeConverter: {
      fails ? nil : MeetingStreamResampler.makeConverter(from: $0, to: $1)
    })
    let samples = [Float](repeating: 0.1, count: 9_600)
    #expect(throws: AudioConverterError.self) {
      try resampler.append(samples, sampleRate: 48_000, startTime: 0)
    }
    #expect(try resampler.finish() == nil)
    fails = false
    let recovered = try #require(
      try resampler.append(samples, sampleRate: 48_000, startTime: 1)
    )
    #expect(recovered.startTime == 1)
  }

  /// Live chunks keep coming every 100 ms, at most the converter's lead and one capture buffer
  /// later than the audio they hold.
  @Test(arguments: rates)
  func liveChunksKeepTheirCadence(rate: Double) throws {
    let resampler = MeetingStreamResampler()
    let framer = MeetingAudioChunkFramer(source: .microphone)
    let buffer = [Float](repeating: 0.1, count: 512)
    var received = 0
    var chunks: [MeetingAudioChunk] = []
    while Double(received) < rate * 3 {
      let startTime = Double(received) / rate
      let audio = try resampler.append(buffer, sampleRate: rate, startTime: startTime)
      received += buffer.count
      if let audio { chunks += framer.append(samples: audio.samples, startTime: audio.startTime) }
      let due = Int(((Double(received - buffer.count) / rate - 0.026) * 10).rounded(.down))
      #expect(chunks.count >= due)
    }
    #expect(chunks.allSatisfy { $0.samples.count == 1_600 })
    for (index, chunk) in chunks.enumerated() {
      #expect(abs(chunk.startTime - Double(index) * 0.1) < 1e-9)
    }
  }
}

struct MeetingSampleQueueTests {
  @Test func readsReturnSamplesInOrderAcrossCompaction() {
    var queue = MeetingSampleQueue()
    var next: Float = 0
    var expected: Float = 0
    var largestStored = 0
    for round in 0..<2_000 {
      queue.append((0..<(400 + round % 300)).map { _ in
        defer { next += 1 }
        return next
      })
      while queue.count >= 1_600 {
        let frame = queue.read(1_600) { Array($0) }
        #expect(frame.count == 1_600 && frame.first == expected && frame.last == expected + 1_599)
        expected += 1_600
      }
      largestStored = max(largestStored, queue.storedCount)
    }
    // Read samples are dropped now and then, so the storage stays bounded.
    #expect(largestStored < 2 * MeetingSampleQueue.compactionThreshold)
    let left = queue.count
    #expect(queue.read(.max) { $0.count } == left)
    #expect(queue.count == 0)
    #expect(queue.storedCount == 0)
  }
}
