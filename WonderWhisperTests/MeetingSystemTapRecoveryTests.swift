import Foundation
import AVFoundation
import Testing
@testable import WonderWhisper

private final class FakeSystemTap: MeetingSystemAudioTapping {
  /// When set, a start waits here until the test lets it go on or its task is cancelled.
  var startGate: StartGate?
  var samplesHandler: HWSystemAudioTapSamplesHandler?
  var interruptionHandler: ((Error) -> Void)?
  var failuresRemaining = 0
  private(set) var startCount = 0
  private(set) var isRunning = false

  func start(processIDs: [NSNumber]) async throws {
    #expect(!isRunning)
    if let startGate { try await startGate.wait() }
    if failuresRemaining > 0 {
      failuresRemaining -= 1
      throw NSError(domain: "FakeSystemTap", code: 1)
    }
    startCount += 1
    isRunning = true
  }

  func stop() async { isRunning = false }

  /// Delivers `seconds` of 16 kHz audio as the IOProc would, stamped at `hostTime`.
  func emit(seconds: Double, hostTime: Double, value: Float = 0.5) {
    guard isRunning else { return }
    let samples = [Float](repeating: value, count: Int(seconds * 16_000))
    let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
    samplesHandler?(data, 16_000, hostTime, HWSystemTapLoss())
  }
}

/// Holds starts until opened, as a device that is slow to become ready would.
private final class StartGate: @unchecked Sendable {
  let waiting = Tally()
  let cancelled = Tally()
  private let opened = Tally()

  func open() { opened.add(1) }

  func wait() async throws {
    waiting.add(1)
    while opened.value == 0 {
      do {
        try await Task.sleep(nanoseconds: 1_000_000)
      } catch {
        cancelled.add(1)
        throw error
      }
    }
  }

  /// Returns once `count` starts have arrived.
  func arrivals(_ count: Int) async throws {
    while waiting.value < count { try await Task.sleep(nanoseconds: 1_000_000) }
  }
}

struct MeetingSystemTapRecoveryTests {
  @Test func recoveryRetriesWithGrowingDelaysThenGivesUpUntilReset() {
    var recovery = MeetingSystemTapRecovery()
    #expect(recovery.recordFailure() == 1)
    #expect(recovery.recordFailure() == 2)
    #expect(recovery.recordFailure() == 4)
    #expect(recovery.recordFailure() == nil)
    recovery.reset()
    #expect(recovery.recordFailure() == 1)
  }

  @Test func tapRebuildPadsTheGapInSavedAudioWithoutOverlap() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tap = FakeSystemTap()
    let service = MeetingCaptureService(systemTap: tap, systemTapRetryDelays: [])
    let chunks = ChunkCollector()
    service.prepareRecording(
      directory: directory,
      onChunk: { chunks.append($0) },
      onError: { _ in }
    )
    try await service.startSystemTap(processIDs: [], scope: nil)

    tap.emit(seconds: 1, hostTime: 100)
    await service.rebuildSystemTap(reason: "test")
    tap.emit(seconds: 1, hostTime: 103)
    let files = await service.stop()

    #expect(tap.startCount == 2)
    let samples = try readSamples(files.filter { $0.hasPrefix("system") }, in: directory)
    // One second, two seconds of silence for the outage, then one second: no overlap, no shift.
    #expect(abs(samples.count - 4 * 16_000) <= 160)
    #expect(samples[8_000] > 0.4)
    #expect(samples[2 * 16_000] == 0)
    #expect(samples[3 * 16_000 + 8_000] > 0.4)

    let system = chunks.all.filter { $0.source == .systemAudio }
    #expect(system.contains { abs($0.startTime - 3) < 0.01 })
    #expect(!system.contains { $0.startTime > 1.05 && $0.startTime < 2.95 })
    for (earlier, later) in zip(system, system.dropFirst()) {
      #expect(later.startTime >= earlier.startTime + earlier.duration - 0.001)
    }
  }

  @Test func aLongOutageIsPaddedInFullWithoutACap() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tap = FakeSystemTap()
    let service = MeetingCaptureService(systemTap: tap, systemTapRetryDelays: [])
    service.prepareRecording(directory: directory, onChunk: { _ in }, onError: { _ in })
    try await service.startSystemTap(processIDs: [], scope: nil)

    tap.emit(seconds: 1, hostTime: 100)
    await service.rebuildSystemTap(reason: "test")
    tap.emit(seconds: 1, hostTime: 801)  // 700 s outage, beyond the old 600 s padding cap
    let files = await service.stop()

    let frames = try savedFrameCount(files.filter { $0.hasPrefix("system") }, in: directory)
    #expect(frames == 702 * 16_000)
  }

  @Test func shortRebuildGapsAddUpInsteadOfDrifting() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tap = FakeSystemTap()
    let service = MeetingCaptureService(systemTap: tap, systemTapRetryDelays: [])
    service.prepareRecording(directory: directory, onChunk: { _ in }, onError: { _ in })
    try await service.startSystemTap(processIDs: [], scope: nil)

    // Eleven seconds of audio with ten 25 ms gaps, each below the padding threshold.
    var hostTime = 100.0
    tap.emit(seconds: 1, hostTime: hostTime)
    for _ in 0..<10 {
      hostTime += 1.025
      await service.rebuildSystemTap(reason: "test")
      tap.emit(seconds: 1, hostTime: hostTime)
    }
    let files = await service.stop()

    let frames = try savedFrameCount(files.filter { $0.hasPrefix("system") }, in: directory)
    #expect(frames == Int(11.25 * 16_000))
  }

  @Test func failedRebuildReportsLostCallAudioAndALaterRebuildClearsIt() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tap = FakeSystemTap()
    let service = MeetingCaptureService(systemTap: tap, systemTapRetryDelays: [])
    let reports = LostReports()
    service.prepareRecording(
      directory: directory,
      onChunk: { _ in },
      onError: { _ in },
      onSystemAudioLost: { reports.append($0) }
    )
    try await service.startSystemTap(processIDs: [], scope: nil)

    tap.failuresRemaining = 1
    await service.rebuildSystemTap(reason: "test")
    #expect(reports.all == [true])
    #expect(!tap.isRunning)

    await service.rebuildSystemTap(reason: "test")
    #expect(reports.all == [true, false])
    #expect(tap.isRunning)

    _ = await service.stop()
    await service.rebuildSystemTap(reason: "after stop")
    #expect(!tap.isRunning)
    #expect(tap.startCount == 2)
  }

  @Test func rapidWakesCancelTheWaitingRebuildAndOnlyTheLastOneFinishes() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tap = FakeSystemTap()
    let service = MeetingCaptureService(systemTap: tap, systemTapRetryDelays: [])
    let reports = LostReports()
    service.prepareRecording(
      directory: directory, onChunk: { _ in }, onError: { _ in },
      onSystemAudioLost: { reports.append($0) }
    )
    try await service.startSystemTap(processIDs: [], scope: nil)
    tap.emit(seconds: 1, hostTime: 100)

    let gate = StartGate()
    tap.startGate = gate
    var rebuilds: [Task<Void, Never>] = []
    for wake in 1...3 {
      rebuilds.append(Task { await service.rebuildSystemTap(reason: "wake \(wake)") })
      try await gate.arrivals(wake)
    }
    gate.open()
    for rebuild in rebuilds { await rebuild.value }
    #expect(gate.cancelled.value == 2)
    #expect(tap.startCount == 2)
    #expect(tap.isRunning)
    // Being replaced is not a failure.
    #expect(reports.all.isEmpty)

    tap.emit(seconds: 1, hostTime: 102)
    let files = await service.stop()
    #expect(try savedFrameCount(files, in: directory) == 3 * 16_000)
  }

  @Test func stopCancelsARebuildThatIsStillWaiting() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tap = FakeSystemTap()
    let service = MeetingCaptureService(systemTap: tap, systemTapRetryDelays: [])
    service.prepareRecording(directory: directory, onChunk: { _ in }, onError: { _ in })
    try await service.startSystemTap(processIDs: [], scope: nil)
    tap.emit(seconds: 1, hostTime: 100)

    let gate = StartGate()
    tap.startGate = gate
    let rebuild = Task { await service.rebuildSystemTap(reason: "wake") }
    try await gate.arrivals(1)
    let files = await service.stop()  // would never return if it waited for the gate
    await rebuild.value
    #expect(gate.cancelled.value == 1)
    #expect(!tap.isRunning)
    #expect(!service.isCapturing)
    #expect(try savedFrameCount(files, in: directory) == 16_000)
  }

  @Test func aTapThatCannotStartLeavesScreenCaptureKitToTakeOver() async throws {
    let tap = FakeSystemTap()
    tap.failuresRemaining = 1
    let service = MeetingCaptureService(systemTap: tap, systemTapRetryDelays: [])
    await #expect(throws: NSError.self) {
      try await service.startSystemTap(processIDs: [], scope: nil)
    }
    #expect(!service.isCapturing)
    #expect(tap.samplesHandler == nil)
    #expect(tap.interruptionHandler == nil)
    // Recovery is off, so a wake does not bring the tap up next to ScreenCaptureKit.
    await service.rebuildSystemTap(reason: "wake")
    #expect(tap.startCount == 0)
  }

  @Test func cancellingTheFirstStartIsNotAFallback() async throws {
    let tap = FakeSystemTap()
    let gate = StartGate()
    tap.startGate = gate
    let service = MeetingCaptureService(systemTap: tap, systemTapRetryDelays: [])
    let start = Task { try await service.startSystemTap(processIDs: [], scope: nil) }
    try await gate.arrivals(1)
    start.cancel()
    await #expect(throws: CancellationError.self) { try await start.value }
    #expect(!service.isCapturing)
  }

  @Test func anInterruptedTapIsRebuilt() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tap = FakeSystemTap()
    let service = MeetingCaptureService(systemTap: tap, systemTapRetryDelays: [])
    service.prepareRecording(directory: directory, onChunk: { _ in }, onError: { _ in })
    try await service.startSystemTap(processIDs: [], scope: nil)
    tap.interruptionHandler?(NSError(domain: "FakeSystemTap", code: 2))
    for _ in 0..<12_000 where tap.startCount < 2 {
      try await Task.sleep(nanoseconds: 5_000_000)
    }
    #expect(tap.startCount == 2)
    _ = await service.stop()
    #expect(!tap.isRunning)
  }

  private func readSamples(_ filenames: [String], in directory: URL) throws -> [Float] {
    var samples: [Float] = []
    for name in filenames.sorted() {
      let file = try AVAudioFile(forReading: directory.appendingPathComponent(name))
      let buffer = try #require(AVAudioPCMBuffer(
        pcmFormat: file.processingFormat,
        frameCapacity: AVAudioFrameCount(file.length)
      ))
      try file.read(into: buffer)
      let channel = try #require(buffer.floatChannelData?.pointee)
      samples += Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
    return samples
  }

  private func savedFrameCount(_ filenames: [String], in directory: URL) throws -> Int {
    try filenames.reduce(0) {
      $0 + Int(try AVAudioFile(forReading: directory.appendingPathComponent($1)).length)
    }
  }

  private func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "MeetingSystemTapRecoveryTests-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }
}

private final class ChunkCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var chunks: [MeetingAudioChunk] = []
  var all: [MeetingAudioChunk] { lock.withLock { chunks } }
  func append(_ chunk: MeetingAudioChunk) { lock.withLock { chunks.append(chunk) } }
}

private final class LostReports: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [Bool] = []
  var all: [Bool] { lock.withLock { values } }
  func append(_ value: Bool) { lock.withLock { values.append(value) } }
}
