import AVFoundation
import Foundation
import Testing
@testable import WonderWhisper

/// What the `[Timing]` line says about the microphone tap: the first buffer sizes, how often the
/// tap was replaced, and the signed gap between the last delivered audio and the tap's removal.
struct DictationTapDiagnosticsTests {
  private typealias Buffer = DictationTapDiagnostics.Buffer

  private static func isClose(_ value: TimeInterval?, _ expected: TimeInterval) -> Bool {
    value.map { abs($0 - expected) < 0.000_001 } ?? false
  }

  // MARK: - Collecting

  @Test func noBuffersMeansNoSizesAndNoGap() {
    var monitor = DictationTapMonitor()
    monitor.tapRemoved(at: 100)
    #expect(monitor.diagnostics() == .init(firstBuffers: [], generationChanges: 0, endGap: nil))
  }

  /// Fewer than five, exactly five and six buffers of different lengths: the first five are
  /// kept, and the gap always counts from the last one.
  @Test(arguments: [1, 3, 5, 6])
  func theFirstFiveBuffersAreKeptAndTheLastOneSetsTheEnd(count: Int) {
    let lengths = [960, 1_024, 480, 4_800, 961, 733]
    var monitor = DictationTapMonitor()
    var start: TimeInterval = 100
    for length in lengths.prefix(count) {
      monitor.accept(frames: length, sampleRate: 48_000, capturedAt: start)
      start += Double(length) / 48_000
    }
    monitor.tapRemoved(at: start + 0.012)

    let result = monitor.diagnostics()
    #expect(result.firstBuffers == lengths.prefix(min(count, 5)).map { Buffer(frames: $0, sampleRate: 48_000) })
    #expect(result.generationChanges == 0)
    #expect(Self.isClose(result.endGap, 0.012))
  }

  /// The end is the whole buffer's: 1,000 frames at 48 kHz hold one 20 ms level frame and a
  /// remainder the release tail skips, and the remainder is delivered audio too.
  @Test func theEndIncludesTheRemainderTheReleaseTailSkips() {
    var monitor = DictationTapMonitor()
    monitor.accept(frames: 1_000, sampleRate: 48_000, capturedAt: 100)
    monitor.tapRemoved(at: 100.030)
    #expect(Self.isClose(monitor.diagnostics().endGap, 0.030 - 1_000.0 / 48_000))
  }

  @Test func audioPastTheRemovalGivesANegativeGap() {
    var monitor = DictationTapMonitor()
    monitor.accept(frames: 4_800, sampleRate: 48_000, capturedAt: 100)
    monitor.tapRemoved(at: 100.080)
    #expect(Self.isClose(monitor.diagnostics().endGap, -0.020))
  }

  @Test(arguments: [nil, 0, -1, .nan, .infinity] as [TimeInterval?])
  func aLastBufferWithoutAValidHostTimeHasNoGap(capturedAt: TimeInterval?) {
    var monitor = DictationTapMonitor()
    monitor.accept(frames: 960, sampleRate: 48_000, capturedAt: 100)
    monitor.accept(frames: 960, sampleRate: 48_000, capturedAt: capturedAt)
    monitor.tapRemoved(at: 100.050)
    var result = monitor.diagnostics()
    #expect(result.firstBuffers.count == 2)
    #expect(result.endGap == nil)

    // A later buffer with a time makes the end known again.
    monitor.accept(frames: 960, sampleRate: 48_000, capturedAt: 100.040)
    result = monitor.diagnostics()
    #expect(Self.isClose(result.endGap, -0.010))
  }

  @Test func anUnusableRateOrRemovalHasNoGap() {
    var badRate = DictationTapMonitor()
    badRate.accept(frames: 960, sampleRate: 0, capturedAt: 100)
    badRate.tapRemoved(at: 100.050)
    #expect(badRate.diagnostics().endGap == nil)

    var badClock = DictationTapMonitor()
    badClock.accept(frames: 960, sampleRate: 48_000, capturedAt: 100)
    badClock.tapRemoved(at: .nan)
    #expect(badClock.diagnostics().endGap == nil)

    // A removal that raised is never recorded.
    var notRemoved = DictationTapMonitor()
    notRemoved.accept(frames: 960, sampleRate: 48_000, capturedAt: 100)
    #expect(notRemoved.diagnostics().endGap == nil)
  }

  /// A failed warm hold removes the tap a second time while it stops the engine.
  @Test func theFirstRemovalCounts() {
    var monitor = DictationTapMonitor()
    monitor.accept(frames: 960, sampleRate: 48_000, capturedAt: 100)
    monitor.tapRemoved(at: 100.030)
    monitor.tapRemoved(at: 100.500)
    #expect(Self.isClose(monitor.diagnostics().endGap, 0.010))
  }

  @Test func aRouteRestartForgetsTheOldEndAndCountsTheNewTap() {
    var monitor = DictationTapMonitor()
    monitor.accept(frames: 960, sampleRate: 48_000, capturedAt: 100)
    monitor.captureInterrupted()
    monitor.tapReplaced()
    monitor.tapRemoved(at: 101)
    var result = monitor.diagnostics()
    #expect(result.generationChanges == 1)
    #expect(result.endGap == nil)

    // The new route's buffers follow the old ones, at their own rate.
    monitor.accept(frames: 320, sampleRate: 16_000, capturedAt: 100.970)
    result = monitor.diagnostics()
    #expect(result.firstBuffers == [
      Buffer(frames: 960, sampleRate: 48_000), Buffer(frames: 320, sampleRate: 16_000)
    ])
    #expect(Self.isClose(result.endGap, 0.010))
  }

  /// The restart failed, so no tap replaced the old one: a buffer it had already queued must
  /// not bring back an end that the much later stop would be measured from.
  @Test func aCaptureLostToARouteChangeHasNoGap() {
    var monitor = DictationTapMonitor()
    monitor.captureInterrupted()
    monitor.accept(frames: 960, sampleRate: 48_000, capturedAt: 100)
    monitor.tapRemoved(at: 102)
    let result = monitor.diagnostics()
    #expect(result.generationChanges == 0)
    #expect(result.endGap == nil)
  }

  // MARK: - The recorder's own buffer path (no engine, no microphone)

  private static func buffer(_ frames: AVAudioFrameCount, rate: Double = 48_000) throws -> AVAudioPCMBuffer {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    return buffer
  }

  private static func writer(_ url: URL) throws -> DictationCaptureWriter {
    try DictationCaptureWriter(fileURL: url, fileSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000.0, AVNumberOfChannelsKey: 1,
      AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
    ])
  }

  /// A late callback from a replaced tap is dropped before it is counted, and a second dictation
  /// (a warm reuse goes through the same step) starts with nothing from the first.
  @Test func staleBuffersAreNeverCountedAndEachCaptureStartsFresh() throws {
    let urls = [DictationAudioFixtures.temporaryURL(), DictationAudioFixtures.temporaryURL()]
    defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
    let recorder = AudioRecorder()

    // Before a capture has a writer, nothing is counted.
    let first = recorder.nextTapGeneration()
    recorder.consumeCaptureBuffer(try Self.buffer(512), capturedAt: 99, generation: first)
    #expect(recorder.tapMonitor.diagnostics().firstBuffers.isEmpty)

    recorder.beginCaptureState(writer: try Self.writer(urls[0]), waitsForSignal: false)
    recorder.consumeCaptureBuffer(try Self.buffer(960), capturedAt: 100, generation: first)
    let second = recorder.nextTapGeneration()
    recorder.consumeCaptureBuffer(try Self.buffer(4_096), capturedAt: 100.02, generation: first)
    var result = recorder.tapMonitor.diagnostics()
    #expect(result.firstBuffers == [Buffer(frames: 960, sampleRate: 48_000)])
    #expect(result.generationChanges == 1)
    recorder.consumeCaptureBuffer(try Self.buffer(441, rate: 44_100), capturedAt: 100.1, generation: second)
    result = recorder.tapMonitor.diagnostics()
    #expect(result.firstBuffers.last == Buffer(frames: 441, sampleRate: 44_100))

    let reused = recorder.nextTapGeneration()
    recorder.beginCaptureState(writer: try Self.writer(urls[1]), waitsForSignal: false)
    #expect(recorder.tapMonitor.diagnostics() == .init(firstBuffers: [], generationChanges: 0, endGap: nil))
    recorder.consumeCaptureBuffer(try Self.buffer(1_024), capturedAt: 200, generation: reused)
    #expect(recorder.tapMonitor.diagnostics().firstBuffers == [Buffer(frames: 1_024, sampleRate: 48_000)])
  }

  /// The recorder notes the removal on both stop paths, through the one helper that reads the
  /// clock right before it, and the render thread's tap block only hands the buffer over.
  @Test func bothStopPathsRecordTheRemovalAndTheTapBlockStaysMinimal() throws {
    let source = try String(
      contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("WonderWhisper/AudioRecorder.swift"),
      encoding: .utf8
    )
    // Cold stop, warm hold and the fallback after a failed hold.
    #expect(source.components(separatedBy: "self.removeCaptureTap(from:").count - 1 == 3)
    let start = try #require(source.range(of: "let generation = nextTapGeneration()"))
    let end = try #require(source.range(of: "/// The generation of a tap about to be installed"))
    #expect(!source[start.upperBound..<end.lowerBound].contains("tapMonitor"))
  }

  // MARK: - Reaching the timing line

  @Test func theControllerPutsTheRecordersDiagnosticsOnTheLine() async throws {
    var script = DictationReplayHarness.Script()
    script.tapDiagnostics = DictationTapDiagnostics(
      firstBuffers: [Buffer(frames: 960, sampleRate: 48_000), Buffer(frames: 1_024, sampleRate: 48_000)],
      generationChanges: 1, endGap: -0.0034
    )
    let harness = try await DictationReplayHarness.make(
      script, pace: .scripted(DictationReplayHarness.ScriptedClock())
    )
    defer { harness.cleanUp() }
    let timings = try #require(await harness.dictate().timings)
    #expect(timings.logLine().contains(
      " tapFrames=960,1024 tapRatesHz=48000,48000 tapGenerationChanges=1 tapEndGapMs=-3 "
    ))
    #expect(try abs(#require(timings.unaccounted)) < 0.000_001)
  }

  /// The legacy recorder has no tap, and a cancelled dictation never reads one.
  @Test func legacyAndCancelledDictationsHaveNoTapValues() async throws {
    let harness = try await DictationReplayHarness.make(
      DictationReplayHarness.Script(), pace: .scripted(DictationReplayHarness.ScriptedClock())
    )
    defer { harness.cleanUp() }
    let missing = " tapFrames=- tapRatesHz=- tapGenerationChanges=- tapEndGapMs=- "
    let legacy = try #require(await harness.dictate().timings)
    #expect(legacy.logLine().contains(missing))

    await harness.controller.toggle(userPrompt: "")
    await harness.controller.cancel()
    let cancelled = try #require(harness.reports.stageTimings.last)
    #expect(cancelled.outcome == "cancelled")
    #expect(cancelled.logLine().contains(missing))
  }
}
