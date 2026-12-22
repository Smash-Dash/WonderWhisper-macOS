import CoreAudio
import Foundation
import Testing
@testable import WonderWhisper

/// The lock-free ring between Core Audio's IO thread and the tap's delivery queue.
struct SystemTapRingTests {
  /// Owns a ring and reads it the way the delivery queue does.
  private final class Ring {
    struct Batch {
      let samples: [Float]
      let hostTime: UInt64
      let loss: HWSystemTapLoss
    }

    let pointer: OpaquePointer
    private var buffer = [Float](repeating: 0, count: HWSystemTapMaximumSliceFrames)

    init(
      rate: Double = 48_000,
      frames: Int = HWSystemTapFrameCapacity,
      packets: Int = HWSystemTapPacketCapacity
    ) throws {
      pointer = try #require(HWSystemTapRingCreate(rate, UInt32(frames), UInt32(packets)))
    }

    deinit { HWSystemTapRingDestroy(pointer) }

    func write(_ samples: [Float], at seconds: Double?) {
      FakeIOThread.call(
        pointer, buffers: [(samples, 1)], hostTime: seconds.map(FakeIOThread.ticks)
      )
    }

    func read() -> Batch? {
      var batch = HWSystemTapBatch()
      guard HWSystemTapRingRead(pointer, &buffer, UInt32(buffer.count), &batch) else { return nil }
      return Batch(
        samples: Array(buffer[..<Int(batch.frames)]), hostTime: batch.hostTime,
        loss: batch.lossBefore
      )
    }

    func readAll() -> [Batch] {
      var batches: [Batch] = []
      while let batch = read() { batches.append(batch) }
      return batches
    }
  }

  private func ramp(_ start: Int, _ count: Int) -> [Float] {
    (start..<start + count).map(Float.init)
  }

  @Test func manyWrapsKeepEverySampleInOrder() throws {
    let ring = try Ring(frames: 1_024, packets: 8)
    var written = 0
    var read: [Float] = []
    for index in 0..<400 {
      let count = 1 + (index * 37) % 500
      ring.write(ramp(written, count), at: 5 + Double(written) / 48_000)
      written += count
      let batches = ring.readAll()
      #expect(batches.allSatisfy { $0.loss.packets == 0 })
      read += batches.flatMap(\.samples)
    }
    #expect(written > 90 * 1_024)
    #expect(read == ramp(0, written))
  }

  @Test func aBurstIsReadAsOneBatchWithTheFirstPacketsTime() throws {
    let ring = try Ring()
    for index in 0..<20 {
      ring.write(ramp(index * 512, 512), at: 9 + Double(index * 512) / 48_000)
    }
    let batches = ring.readAll()
    #expect(batches.count == 1)
    #expect(batches.first?.samples == ramp(0, 10_240))
    #expect(batches.first?.hostTime == FakeIOThread.ticks(9))
    #expect(ring.read() == nil)
  }

  @Test func theStandardRingHoldsHalfASecondAtTheHighestRateInTheSmallestBuffers() throws {
    let ring = try Ring(rate: Double(HWSystemTapMaximumSampleRate))
    for index in 0..<12_000 {
      ring.write(ramp(index * 16, 16), at: 1 + Double(index * 16) / 384_000)
    }
    // And one buffer of the largest size on top.
    ring.write(ramp(192_000, 16_384), at: 1.5)
    let batches = ring.readAll()
    #expect(batches.flatMap(\.samples) == ramp(0, 208_384))
    #expect(batches.allSatisfy { $0.loss.packets == 0 })
  }

  @Test func aFullRingDropsTheNewestPacketsAndNeverUnreadAudio() throws {
    let ring = try Ring(frames: 1_024, packets: 64)
    for index in 0..<2 { ring.write(ramp(index * 400, 400), at: 1 + Double(index * 400) / 48_000) }
    // Only 224 frames are free: whole packets are dropped, not cut.
    ring.write(ramp(800, 300), at: 1 + 800.0 / 48_000)
    ring.write(ramp(1_100, 311), at: 1 + 1_100.0 / 48_000)
    // A smaller one still fits, and reports the loss before it.
    ring.write(ramp(1_411, 200), at: 1 + 1_411.0 / 48_000)

    let batches = ring.readAll()
    #expect(batches.map(\.samples) == [ramp(0, 800), ramp(1_411, 200)])
    #expect(batches.map(\.loss.packets) == [0, 2])
    #expect(batches.map(\.loss.frames) == [0, 611])
    // Reported once.
    ring.write(ramp(1_611, 10), at: 1 + 1_611.0 / 48_000)
    #expect(ring.read()?.loss.packets == 0)
  }

  @Test func aFullPacketTableDropsLikeFullAudio() throws {
    let ring = try Ring(frames: 4_096, packets: 4)
    for index in 0..<7 { ring.write(ramp(index * 16, 16), at: 1 + Double(index * 16) / 48_000) }
    #expect(ring.readAll().flatMap(\.samples) == ramp(0, 64))
    #expect(HWSystemTapRingClose(ring.pointer, 1))
    let loss = HWSystemTapRingTakeTrailingLoss(ring.pointer)
    #expect(loss.packets == 3)
    #expect(loss.frames == 48)
    #expect(HWSystemTapRingTakeTrailingLoss(ring.pointer).packets == 0)
  }

  @Test func oversizedBuffersAreDroppedAndCounted() throws {
    let ring = try Ring()
    ring.write(ramp(0, 16_385), at: 1)
    ring.write(ramp(0, 16_384), at: 2)
    let batch = try #require(ring.read())
    #expect(batch.samples.count == 16_384)
    #expect(batch.loss.packets == 1)
    #expect(batch.loss.frames == 16_385)
  }

  @Test func interleavedPlanarAndMixedChannelsAreAveraged() throws {
    let left: [Float] = [1, 2, 3, 4]
    let right: [Float] = [3, 6, 9, 12]
    let interleaved = zip(left, right).flatMap { [$0, $1] }
    let layouts: [([(samples: [Float], channels: UInt32)], [Float])] = [
      ([(left, 1)], left),
      ([(interleaved, 2)], [2, 4, 6, 8]),
      ([(left, 1), (right, 1)], [2, 4, 6, 8]),
      // Stereo plus one mono buffer, and six planar channels.
      ([(interleaved, 2), ([5, 7, 9, 11], 1)], [3, 5, 7, 9]),
      (Array(repeating: (left, 1), count: 3) + Array(repeating: (right, 1), count: 3), [2, 4, 6, 8])
    ]
    for (buffers, expected) in layouts {
      let ring = try Ring()
      FakeIOThread.call(ring.pointer, buffers: buffers, hostTime: 1)
      #expect(ring.read()?.samples == expected)
    }
  }

  @Test func planarStereoSurvivesTheWrap() throws {
    let ring = try Ring(frames: 1_024, packets: 8)
    for index in 0..<40 {
      let samples = ramp(index * 300, 300)
      FakeIOThread.call(
        ring.pointer, buffers: [(samples, 1), (samples.map { $0 + 2 }, 1)], hostTime: 1
      )
      #expect(ring.read()?.samples == samples.map { $0 + 1 })
    }
  }

  @Test func malformedBuffersAreRefusedAndMarkTheGap() throws {
    let ring = try Ring()
    let good: [Float] = [1, 2, 3, 4]
    // Different frame counts, half a stereo frame, no channels, more channels than supported.
    FakeIOThread.call(ring.pointer, buffers: [(good, 1), ([1, 2, 3], 1)], hostTime: 1)
    FakeIOThread.call(ring.pointer, buffers: [([1, 2, 3], 2)], hostTime: 1)
    FakeIOThread.call(ring.pointer, buffers: [(good, 0)], hostTime: 1)
    FakeIOThread.call(
      ring.pointer, buffers: Array(repeating: (good, 1), count: 33), hostTime: 1
    )
    ring.write(good, at: 2)
    let unmeasured = try #require(ring.read())
    #expect(unmeasured.samples == good)
    #expect(unmeasured.loss.packets == 4)
    #expect(unmeasured.loss.frames == 0)

    // The length is known here: too many interleaved channels, and a buffer without data.
    FakeIOThread.call(
      ring.pointer, buffers: [([Float](repeating: 1, count: 66), 33)], hostTime: 1
    )
    var list = AudioBufferList(
      mNumberBuffers: 1,
      mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 400, mData: nil)
    )
    FakeIOThread.call(ring.pointer, list: &list, hostTime: 1)
    ring.write(good, at: 3)
    let measured = try #require(ring.read())
    #expect(measured.loss.packets == 2)
    #expect(measured.loss.frames == 102)
  }

  @Test func emptyInputIsNotALoss() throws {
    let ring = try Ring()
    FakeIOThread.call(ring.pointer, buffers: [], hostTime: 1)
    FakeIOThread.call(ring.pointer, buffers: [([], 1)], hostTime: 1)
    ring.write([1], at: 2)
    #expect(ring.read()?.loss.packets == 0)
  }

  @Test func aBatchEndsWhereTheClockDoesNotFollowOn() throws {
    let ring = try Ring()
    ring.write(ramp(0, 480), at: 1)
    ring.write(ramp(480, 480), at: 1.0105)  // half a millisecond late
    ring.write(ramp(960, 480), at: 1.025)  // five milliseconds late
    ring.write(ramp(1_440, 480), at: 0.5)  // the clock went back
    let batches = ring.readAll()
    #expect(batches.map(\.samples.count) == [960, 480, 480])
    #expect(batches.map(\.hostTime) == [1, 1.025, 0.5].map(FakeIOThread.ticks))
  }

  @Test func missingTimesFollowOnAndTheCallTimeStandsIn() throws {
    let ring = try Ring()
    ring.write([1], at: nil)
    ring.write([2], at: 4)
    ring.write([3], at: nil)
    // The input time is missing but the callback's own time is known.
    FakeIOThread.call(ring.pointer, buffers: [([4], 1)], hostTime: nil, now: FakeIOThread.ticks(8))
    let batches = ring.readAll()
    #expect(batches.map(\.samples) == [[1], [2, 3], [4]])
    #expect(batches.map(\.hostTime) == [0, FakeIOThread.ticks(4), FakeIOThread.ticks(8)])
  }

  @Test func aClosedRingRefusesLateCallbacks() throws {
    let ring = try Ring()
    ring.write([1, 2], at: 1)
    #expect(HWSystemTapRingClose(ring.pointer, 1))
    ring.write([3, 4], at: 2)
    #expect(ring.readAll().flatMap(\.samples) == [1, 2])
    #expect(HWSystemTapRingTakeTrailingLoss(ring.pointer).packets == 0)
  }

  @Test func unsupportedRatesAreRefused() {
    for rate in [0, -1, 384_001, Double.nan, .infinity] {
      #expect(HWSystemTapRingCreate(rate, 1_024, 8) == nil)
    }
  }

  @Test func aConcurrentWriterAndReaderAgreeOnEverySample() async throws {
    // A small ring and a reader that starts late, so the writer finds it full at least once.
    let ring = try Ring(frames: 16_384, packets: 32)
    nonisolated(unsafe) let pointer = ring.pointer
    let packets = 5_000
    let written = Tally()
    let writer = Thread {
      var frame = 0
      for index in 0..<packets {
        let count = 16 + (index * 7_919) % 700
        let samples = (frame..<frame + count).map { Float($0 % 1_000_003) }
        FakeIOThread.call(
          pointer, buffers: [(samples, 1), (samples, 1)],
          hostTime: FakeIOThread.ticks(1 + Double(frame) / 48_000)
        )
        frame += count
        written.add(1)
      }
    }
    writer.qualityOfService = .userInteractive
    writer.start()
    while written.value < 64 { try await Task.sleep(nanoseconds: 1_000_000) }

    var position = 0
    var droppedPackets = 0
    var mismatches = 0
    func drain() {
      while let batch = ring.read() {
        position += Int(batch.loss.frames)
        droppedPackets += Int(batch.loss.packets)
        for (offset, sample) in batch.samples.enumerated()
        where sample != Float((position + offset) % 1_000_003) { mismatches += 1 }
        position += batch.samples.count
      }
    }
    while !writer.isFinished {
      drain()
      try await Task.sleep(nanoseconds: 300_000)
    }
    #expect(HWSystemTapRingClose(pointer, 1))
    drain()
    let trailingLoss = HWSystemTapRingTakeTrailingLoss(pointer)
    let trailing = Int(trailingLoss.frames)
    droppedPackets += Int(trailingLoss.packets)
    let total = (0..<packets).reduce(0) { $0 + 16 + ($1 * 7_919) % 700 }
    #expect(mismatches == 0)
    #expect(position + trailing == total)
    // At least the 32 packets that found the ring full before the reader began.
    #expect(HWSystemTapRingTakeTrailingLoss(pointer).packets == 0)
    #expect(droppedPackets >= 32)
  }
}
