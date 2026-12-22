import CoreAudio
import Foundation
import Testing
@testable import WonderWhisper

/// The real tap capture on a fake Core Audio: delivery, format changes and teardown.
@Suite(.serialized) struct SystemTapCaptureTests {
  private struct Rig {
    let hardware = FakeTapHardware()
    let deliveries = TapDeliveries()
    let capture: HWSystemAudioTapCapture

    init() {
      capture = HWSystemAudioTapCapture(
        hardware: hardware, readinessTimeout: 1, recheckInterval: 0.05
      )
      capture.samplesHandler = { [deliveries] in deliveries.receive($0, $1, $2, $3) }
    }

    /// Plays `count` frames counting up from `start` into the running IOProc.
    func play(_ start: Int, _ count: Int, at seconds: Double) throws {
      let ring = try #require(hardware.ring)
      FakeIOThread.call(
        ring, buffers: [((start..<start + count).map(Float.init), 1)],
        hostTime: FakeIOThread.ticks(seconds)
      )
    }
  }

  private func ramp(_ range: Range<Int>) -> [Float] { range.map(Float.init) }

  private func wait(for condition: () -> Bool) async throws {
    for _ in 0..<12_000 where !condition() { try await Task.sleep(nanoseconds: 5_000_000) }
    #expect(condition())
  }

  @Test func audioArrivesWhileRunningWithItsRateAndTime() async throws {
    let rig = Rig()
    try await rig.capture.start(processIDs: [])
    for index in 0..<4 {
      try rig.play(index * 480, 480, at: 7 + Double(index) * 0.01)
    }
    try await wait { rig.deliveries.samples.count == 1_920 }
    #expect(rig.deliveries.samples == ramp(0..<1_920))
    let first = try #require(rig.deliveries.all.first)
    #expect(first.sampleRate == 48_000)
    #expect(abs(first.hostTime - 7) < 1e-6)
    await rig.capture.stop()
  }

  @Test func stopTearsDownInOrderAndDeliversTheTail() async throws {
    let rig = Rig()
    try await rig.capture.start(processIDs: [])
    try rig.play(0, 512, at: 1)
    await rig.capture.stop()
    // Delivered before stop returned, without waiting for the timer.
    #expect(rig.deliveries.samples == ramp(0..<512))
    #expect(rig.hardware.calls == [
      "createTap", "listen format", "createDevice", "listen streams", "unlisten streams",
      "createIOProc", "start",
      "stop", "destroyIOProc", "unlisten format", "destroyDevice", "destroyTap"
    ])
    await rig.capture.stop()
    #expect(rig.hardware.calls.count == 12)
  }

  @Test func aLossAtTheVeryEndIsReportedWithoutAudio() async throws {
    let rig = Rig()
    try await rig.capture.start(processIDs: [])
    try rig.play(0, 512, at: 1)
    try rig.play(0, 20_000, at: 1.01)  // larger than any buffer the ring takes
    await rig.capture.stop()
    let last = try #require(rig.deliveries.all.last)
    #expect(rig.deliveries.samples == ramp(0..<512))
    #expect(last.samples.isEmpty)
    #expect(last.loss.packets == 1)
    #expect(last.loss.frames == 20_000)
    #expect(last.hostTime.isNaN)
  }

  @Test func aRateChangeDeliversOldAudioAtTheOldRateFirst() async throws {
    let rig = Rig()
    try await rig.capture.start(processIDs: [])
    try rig.play(0, 480, at: 1)
    rig.hardware.sampleRate = 24_000
    rig.hardware.notify(kAudioTapPropertyFormat)
    try await wait { rig.hardware.count("start") == 2 }
    try rig.play(480, 240, at: 1.05)
    await rig.capture.stop()
    #expect(rig.deliveries.samples == ramp(0..<720))
    #expect(rig.deliveries.all.map(\.sampleRate) == [48_000, 24_000])
    // Same tap and device; only the IOProc and its ring were replaced.
    #expect(rig.hardware.count("createDevice") == 1)
    #expect(rig.hardware.count("destroyIOProc") == 2)
  }

  @Test func aNotificationWithoutARateChangeKeepsTheIOProc() async throws {
    let rig = Rig()
    try await rig.capture.start(processIDs: [])
    rig.hardware.notify(kAudioTapPropertyFormat)
    rig.hardware.notify(kAudioTapPropertyFormat)
    await rig.capture.stop()
    #expect(rig.hardware.count("createIOProc") == 1)
  }

  @Test func anInvalidFormatInterruptsAndAValidOneResumes() async throws {
    let rig = Rig()
    let interruptions = Tally()
    rig.capture.interruptionHandler = { _ in interruptions.add(1) }
    try await rig.capture.start(processIDs: [])
    try rig.play(0, 480, at: 1)
    rig.hardware.sampleRate = 0
    rig.hardware.notify(kAudioTapPropertyFormat)
    try await wait { interruptions.value == 1 }
    #expect(rig.deliveries.samples == ramp(0..<480))
    #expect(rig.hardware.ring == nil)

    rig.hardware.sampleRate = 44_100
    rig.hardware.notify(kAudioTapPropertyFormat)
    try await wait { rig.hardware.ring != nil }
    await rig.capture.stop()
    #expect(interruptions.value == 1)
  }

  @Test func aFailedRestartAfterARateChangeInterrupts() async throws {
    let rig = Rig()
    let interruptions = Tally()
    rig.capture.interruptionHandler = { _ in interruptions.add(1) }
    try await rig.capture.start(processIDs: [])
    rig.hardware.sampleRate = 96_000
    rig.hardware.startFailures = 1
    rig.hardware.notify(kAudioTapPropertyFormat)
    try await wait { interruptions.value == 1 }
    #expect(rig.hardware.ring == nil)
    await rig.capture.stop()
    #expect(rig.hardware.count("createIOProc") == rig.hardware.count("destroyIOProc"))
  }

  @Test func aLateNotificationFromAnOldTapDoesNothing() async throws {
    let rig = Rig()
    try await rig.capture.start(processIDs: [])
    await rig.capture.stop()
    try await rig.capture.start(processIDs: [])
    // The new tap runs at another rate than the notification would find.
    rig.hardware.sampleRate = 8_000
    rig.hardware.notifyRemovedListeners()
    await rig.capture.stop()
    #expect(rig.hardware.count("createIOProc") == 2)
    #expect(rig.hardware.listenerCount == 0)
  }

  @Test func aFailedStartIsTriedAgainOnANewTap() async throws {
    let rig = Rig()
    rig.hardware.startFailures = 1
    try await rig.capture.start(processIDs: [])
    try rig.play(0, 100, at: 1)
    await rig.capture.stop()
    #expect(rig.deliveries.samples == ramp(0..<100))
    #expect(rig.hardware.count("start") == 2)
    #expect(rig.hardware.count("destroyTap") == 2)
  }

  @Test func startThrowsWhenEveryAttemptFailsAndLeavesNothingBehind() async {
    let rig = Rig()
    rig.hardware.startFailures = 3
    await #expect(throws: (any Error).self) { try await rig.capture.start(processIDs: []) }
    for (made, undone) in [
      ("createTap", "destroyTap"), ("createDevice", "destroyDevice"),
      ("createIOProc", "destroyIOProc"), ("listen format", "unlisten format")
    ] {
      #expect(rig.hardware.count(made) == 3)
      #expect(rig.hardware.count(undone) == 3)
    }
  }

  @Test func repeatedStartAndStopUnderLoadLosesNothing() async throws {
    let rig = Rig()
    var played = 0
    for round in 0..<15 {
      try await rig.capture.start(processIDs: [])
      nonisolated(unsafe) let ring = try #require(rig.hardware.ring)
      // The IO thread keeps calling until Core Audio stops it.
      let stops = Tally()
      let isDone = DispatchSemaphore(value: 0)
      let count = Tally()
      Thread.detachNewThread {
        while stops.value == 0 {
          let start = played + count.value
          FakeIOThread.call(
            ring, buffers: [((start..<start + 64).map { Float($0 % 1_000_003) }, 1)],
            hostTime: FakeIOThread.ticks(Double(round + 1))
          )
          count.add(64)
          usleep(100)
        }
        isDone.signal()
      }
      rig.hardware.onCall = { call in
        guard call == "stop" else { return }
        stops.add(1)
        isDone.wait()
      }
      while count.value < 640 { try await Task.sleep(nanoseconds: 1_000_000) }
      await rig.capture.stop()
      played += count.value
    }
    let lost = rig.deliveries.all.reduce(0) { $0 + $1.loss.frames }
    #expect(lost == 0)
    #expect(rig.deliveries.samples == (0..<played).map { Float($0 % 1_000_003) })
    #expect(rig.hardware.count("destroyTap") == 15)
  }

  @Test func aCallbackAfterAFailedDestroyIsHarmless() async throws {
    let rig = Rig()
    rig.hardware.destroyIOProcStatus = kAudioHardwareUnspecifiedError
    try await rig.capture.start(processIDs: [])
    let ring = try #require(rig.hardware.ring)
    await rig.capture.stop()
    // Core Audio kept the IOProc, so its ring must still be valid memory, and closed.
    FakeIOThread.call(ring, buffers: [([1, 2, 3], 1)], hostTime: 1)
    #expect(rig.deliveries.samples.isEmpty)
  }

  @Test func releasingARunningCaptureTearsItDown() async throws {
    let hardware = FakeTapHardware()
    var capture: HWSystemAudioTapCapture? = HWSystemAudioTapCapture(
      hardware: hardware, readinessTimeout: 1, recheckInterval: 0.05
    )
    try await capture?.start(processIDs: [])
    capture = nil
    #expect(hardware.calls.suffix(5) == [
      "stop", "destroyIOProc", "unlisten format", "destroyDevice", "destroyTap"
    ])
  }
}
