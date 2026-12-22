import CoreAudio
import Foundation
import Testing
@testable import WonderWhisper

/// Starting the tap: waiting for the device, trying again and cancelling, on a fake Core Audio.
@Suite(.serialized) struct SystemTapStartTests {
  /// Long enough that a test only passes when it does not wait this long.
  private static let never: TimeInterval = 600

  private struct Rig {
    let hardware = FakeTapHardware()
    let capture: HWSystemAudioTapCapture

    init(readinessTimeout: TimeInterval = never, recheckInterval: TimeInterval = never) {
      capture = HWSystemAudioTapCapture(
        hardware: hardware, readinessTimeout: readinessTimeout, recheckInterval: recheckInterval
      )
    }

    /// Everything made was undone, and no listener is left.
    func expectNothingLeft(sourceLocation: SourceLocation = #_sourceLocation) {
      for (made, undone) in [
        ("createTap", "destroyTap"), ("createDevice", "destroyDevice"),
        ("createIOProc", "destroyIOProc")
      ] {
        #expect(hardware.count(made) == hardware.count(undone), sourceLocation: sourceLocation)
      }
      #expect(hardware.listenerCount == 0, sourceLocation: sourceLocation)
    }
  }

  private func wait(for condition: () -> Bool) async throws {
    for _ in 0..<12_000 where !condition() { try await Task.sleep(nanoseconds: 5_000_000) }
    #expect(condition())
  }

  @Test func aStreamReadyBeforeListeningIsFoundAtOnce() async throws {
    let rig = Rig()
    try await rig.capture.start(processIDs: [])
    #expect(rig.hardware.inputChecks.value == 1)
    #expect(rig.hardware.listenerCount == 1)  // only the format is still watched
    await rig.capture.stop()
    rig.expectNothingLeft()
  }

  @Test func aStreamThatAppearsWhileListeningBeginsIsFoundWithoutANotification() async throws {
    let rig = Rig()
    rig.hardware.hasInput = false
    rig.hardware.onCall = { [hardware = rig.hardware] call in
      if call == "listen streams" { hardware.hasInput = true }
    }
    try await rig.capture.start(processIDs: [])
    #expect(rig.hardware.inputChecks.value == 1)
    await rig.capture.stop()
  }

  @Test func aNotificationBetweenTheCheckAndTheWaitIsNotMissed() async throws {
    let rig = Rig()
    rig.hardware.hasInput = false
    // The stream appears right after a check said no. The capture is still inside that check when
    // the notification arrives.
    rig.hardware.onMissingInput = { [hardware = rig.hardware] in
      hardware.hasInput = true
      hardware.notify(kAudioDevicePropertyStreams)
      usleep(20_000)
    }
    try await rig.capture.start(processIDs: [])
    #expect(rig.hardware.inputChecks.value == 2)
    await rig.capture.stop()
  }

  @Test func outputOnlyStreamsKeepItWaiting() async throws {
    let rig = Rig()
    rig.hardware.hasInput = false
    let start = Task { try await rig.capture.start(processIDs: []) }
    try await wait { rig.hardware.inputChecks.value == 1 }
    // Streams changed, but there is still none to read from.
    for checks in 2...4 {
      rig.hardware.notify(kAudioDevicePropertyStreams)
      try await wait { rig.hardware.inputChecks.value == checks }
    }
    #expect(rig.hardware.count("createIOProc") == 0)
    rig.hardware.hasInput = true
    rig.hardware.notify(kAudioDevicePropertyStreams)
    try await start.value
    #expect(rig.hardware.count("createTap") == 1)
    await rig.capture.stop()
  }

  @Test func aStreamWithoutANotificationIsFoundByTheRecheck() async throws {
    let rig = Rig(recheckInterval: 0.01)
    rig.hardware.hasInput = false
    rig.hardware.onMissingInput = { [hardware = rig.hardware] in hardware.hasInput = true }
    try await rig.capture.start(processIDs: [])
    #expect(rig.hardware.inputChecks.value == 2)
    await rig.capture.stop()
  }

  @Test func aStreamIsLookedForOnceMoreAtTheTimeout() async throws {
    let rig = Rig(readinessTimeout: 0.05)
    rig.hardware.hasInput = false
    rig.hardware.onMissingInput = { [hardware = rig.hardware] in hardware.hasInput = true }
    try await rig.capture.start(processIDs: [])
    #expect(rig.hardware.count("createTap") == 1)
    await rig.capture.stop()
  }

  @Test func aDeviceThatNeverGetsReadyFailsAfterThreeRounds() async throws {
    let rig = Rig(readinessTimeout: 0.02)
    rig.hardware.hasInput = false
    let error = await #expect(throws: NSError.self) {
      try await rig.capture.start(processIDs: [])
    }
    #expect(error?.domain == HWSystemAudioTapErrorDomain)
    #expect(error?.code == -2)
    #expect(rig.hardware.count("createTap") == 3)
    #expect(rig.hardware.count("unlisten streams") == 3)
    rig.expectNothingLeft()
  }

  @Test func cancellingTheWaitForTheDeviceReturnsAtOnce() async throws {
    let rig = Rig()
    rig.hardware.hasInput = false
    let start = Task { try await rig.capture.start(processIDs: []) }
    try await wait { rig.hardware.inputChecks.value == 1 }
    start.cancel()
    await #expect(throws: CocoaError.self) { try await start.value }
    #expect(rig.hardware.count("createTap") == 1)
    rig.expectNothingLeft()
  }

  @Test func cancellingBetweenRoundsStartsNoFurtherOne() async throws {
    let rig = Rig()
    rig.hardware.startFailures = 3
    let attempt = HWSystemTapStartAttempt()
    rig.hardware.onCall = { if $0 == "destroyTap" { attempt.cancel() } }
    await #expect(throws: CocoaError.self) {
      try await rig.capture.start(withProcessIDs: [], attempt: attempt)
    }
    #expect(rig.hardware.count("createTap") == 1)
    rig.expectNothingLeft()
  }

  @Test func anAttemptCancelledBeforehandTouchesNothing() async throws {
    let rig = Rig()
    let attempt = HWSystemTapStartAttempt()
    attempt.cancel()
    await #expect(throws: CocoaError.self) {
      try await rig.capture.start(withProcessIDs: [], attempt: attempt)
    }
    #expect(rig.hardware.calls.isEmpty)
  }

  @Test func aDeviceThatStartsAfterCancellationIsDestroyed() async throws {
    // Core Audio cannot be interrupted, so the cancel comes while a call is under way.
    for call in ["createTap", "createDevice", "createIOProc", "start"] {
      let rig = Rig()
      let attempt = HWSystemTapStartAttempt()
      rig.hardware.onCall = { if $0 == call { attempt.cancel() } }
      await #expect(throws: CocoaError.self) {
        try await rig.capture.start(withProcessIDs: [], attempt: attempt)
      }
      #expect(rig.hardware.count("createTap") == 1)
      #expect(rig.hardware.ring == nil)
      rig.expectNothingLeft()
    }
  }

  @Test func aNewerStartReplacesOneThatIsWaiting() async throws {
    let rig = Rig()
    rig.hardware.hasInput = false
    let first = Task { try await rig.capture.start(processIDs: []) }
    try await wait { rig.hardware.inputChecks.value == 1 }
    rig.hardware.hasInput = true
    try await rig.capture.start(processIDs: [])
    await #expect(throws: CocoaError.self) { try await first.value }
    #expect(rig.hardware.ring != nil)
    #expect(rig.hardware.count("destroyTap") == 1)
    await rig.capture.stop()
    rig.expectNothingLeft()
  }

  @Test func stopEndsAStartThatIsWaiting() async throws {
    let rig = Rig()
    rig.hardware.hasInput = false
    let start = Task { try await rig.capture.start(processIDs: []) }
    try await wait { rig.hardware.inputChecks.value == 1 }
    await rig.capture.stop()
    await #expect(throws: CocoaError.self) { try await start.value }
    rig.expectNothingLeft()
  }

  @Test func startNeverRunsOnTheCallersThread() async throws {
    let rig = Rig()
    let callsOnMain = Tally()
    rig.hardware.onCall = { _ in if Thread.isMainThread { callsOnMain.add(1) } }
    rig.hardware.hasInput = false
    let start = Task { @MainActor in try await rig.capture.start(processIDs: []) }
    try await wait { rig.hardware.inputChecks.value == 1 }
    // The main actor is free while the start waits.
    await MainActor.run {}
    rig.hardware.hasInput = true
    rig.hardware.notify(kAudioDevicePropertyStreams)
    try await start.value
    #expect(callsOnMain.value == 0)
    await rig.capture.stop()
  }

  @Test func everyRequestCompletesExactlyOnceUnderChurn() async throws {
    let rig = Rig(readinessTimeout: 0.002, recheckInterval: 0.001)
    let completions = Tally()
    let requests = 300
    func request(_ index: Int) {
      rig.hardware.hasInput = index % 3 != 0
      if index % 5 == 4 {
        rig.capture.stop { completions.add(1) }
      } else {
        let attempt = HWSystemTapStartAttempt()
        rig.capture.start(withProcessIDs: [], attempt: attempt) { _ in completions.add(1) }
        if index % 7 == 0 { attempt.cancel() }
      }
    }
    for index in 0..<requests {
      request(index)
      if index % 4 == 0 { try await Task.sleep(nanoseconds: 1_000_000) }
    }
    // Requests run in order, so this one ends after all others.
    await rig.capture.stop()
    #expect(completions.value == requests)
    #expect(rig.hardware.ring == nil)
    rig.expectNothingLeft()
  }
}
