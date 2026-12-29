import Foundation
import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit

struct MeetingAudioChunk: Sendable {
  let source: MeetingAudioSource
  let samples: [Float]
  let startTime: TimeInterval
  let duration: TimeInterval
}

/// Cuts 16 kHz audio into the 100 ms chunks live transcription receives.
final class MeetingAudioChunkFramer {
  static let sampleRate = 16_000
  private static let frameSampleCount = 1_600

  private let source: MeetingAudioSource
  private var pending = MeetingSampleQueue()
  /// Capture time of the first sample since the last reset or gap, and the samples framed since.
  private var anchorTime: TimeInterval?
  private var framedSampleCount = 0

  init(source: MeetingAudioSource) {
    self.source = source
  }

  func append(
    samples: [Float],
    startTime: TimeInterval
  ) -> [MeetingAudioChunk] {
    guard !samples.isEmpty else { return [] }
    if let nextTime = nextFrameStartTime {
      // A microphone/output route change may pause a ScreenCaptureKit source while
      // its presentation clock continues. Preserve that gap instead of assigning
      // resumed audio to a timeline the mixer has already emitted.
      if pending.count == 0, startTime.isFinite, startTime > nextTime + 0.03 {
        anchor(at: startTime)
      }
    } else {
      anchor(at: max(0, startTime))
    }
    pending.append(samples)
    return drain(includePartialFrame: false)
  }

  func finish() -> [MeetingAudioChunk] {
    let chunks = drain(includePartialFrame: true)
    reset()
    return chunks
  }

  func reset() {
    pending.removeAll()
    anchorTime = nil
    framedSampleCount = 0
  }

  /// Counted from the anchor, so a long meeting never adds up rounding errors.
  private var nextFrameStartTime: TimeInterval? {
    anchorTime.map { $0 + Double(framedSampleCount) / Double(Self.sampleRate) }
  }

  private func anchor(at time: TimeInterval) {
    anchorTime = time
    framedSampleCount = 0
  }

  private func drain(includePartialFrame: Bool) -> [MeetingAudioChunk] {
    var result: [MeetingAudioChunk] = []
    while pending.count >= Self.frameSampleCount || (includePartialFrame && pending.count > 0) {
      guard let startTime = nextFrameStartTime else { break }
      let samples = pending.read(Self.frameSampleCount) { Array($0) }
      result.append(
        MeetingAudioChunk(
          source: source,
          samples: samples,
          startTime: startTime,
          duration: Double(samples.count) / Double(Self.sampleRate)
        )
      )
      framedSampleCount += samples.count
    }
    return result
  }
}

enum MeetingAudioMeter {
  static func level(from samples: [Float]) -> Float {
    guard !samples.isEmpty else { return 0 }
    let sampleStride = max(1, samples.count / 1_024)
    var sumSquares: Float = 0
    var peak: Float = 0
    var sampleCount = 0
    for index in stride(from: 0, to: samples.count, by: sampleStride) {
      let sample = abs(samples[index])
      sumSquares += sample * sample
      peak = max(peak, sample)
      sampleCount += 1
    }
    guard sampleCount > 0 else { return 0 }
    let rms = sqrt(sumSquares / Float(sampleCount))
    return level(rms: rms, peak: peak)
  }

  /// Shared response curve. Dictation converts its dB meters into the same linear
  /// amplitude domain and calls this, so both visualizers react identically.
  static func level(rms: Float, peak: Float) -> Float {
    let energy = rms * 0.7 + peak * 0.3
    guard energy >= 0.002 else { return 0 }
    return min(1, pow(energy * 4, 0.6))
  }
}

enum MeetingCaptureError: LocalizedError {
  case noDisplay
  case alreadyCapturing
  case meetingApplicationUnavailable

  var errorDescription: String? {
    switch self {
    case .noDisplay: return "No display is available for system-audio capture."
    case .alreadyCapturing: return "A meeting capture is already active."
    case .meetingApplicationUnavailable:
      return "The detected meeting application is no longer available for audio capture."
    }
  }
}

/// Which ScreenCaptureKit stops are worth a restart, and how soon.
enum MeetingStreamRecovery {
  /// The budget resets only once a stream delivers a microphone buffer.
  static let retryDelays: [TimeInterval] = [0.25, 0.5, 1, 2, 5]
  /// With the stream running, this long without a microphone buffer means it stalled.
  static let microphoneStallTimeout: TimeInterval = 6

  /// The user or the system's privacy controls ended capture: restarting would not help.
  static func isPermanent(_ error: Error) -> Bool {
    let error = error as NSError
    guard error.domain == SCStreamErrorDomain else { return false }
    switch SCStreamError.Code(rawValue: error.code) {
    case .userDeclined, .userStopped, .missingEntitlements: return true
    default: return false
    }
  }

  /// The wait before restart attempt `failures + 1`, or nil when attempts are used up.
  static func delay(
    afterFailures failures: Int,
    delays: [TimeInterval] = retryDelays
  ) -> TimeInterval? {
    failures < delays.count ? delays[failures] : nil
  }

  /// The backoff wait. Cancelling it (the run ended) returns at once.
  static func sleep(_ delay: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
  }
}

/// Counts stream recoveries still in progress, so tests can wait for them to finish.
final class MeetingStreamRecoveryActivity: @unchecked Sendable {
  private let lock = NSLock()
  private var running = 0
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func begin() { lock.withLock { running += 1 } }

  func end() {
    let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      running -= 1
      guard running == 0 else { return [] }
      defer { waiters = [] }
      return waiters
    }
    ready.forEach { $0.resume() }
  }

  /// Returns once no recovery is running.
  func idle() async {
    await withCheckedContinuation { continuation in
      let now = lock.withLock { () -> Bool in
        if running == 0 { return true }
        waiters.append(continuation)
        return false
      }
      if now { continuation.resume() }
    }
  }
}

/// A ScreenCaptureKit stream as recovery sees it, so tests can use a fake one.
protocol MeetingCaptureStream: AnyObject {
  func startCapture() async throws
  func stopCapture() async throws
}

extension SCStream: MeetingCaptureStream {}

struct MeetingStreamStalledError: LocalizedError {
  var errorDescription: String? { "The microphone stopped delivering audio." }
}

/// The Core Audio process tap, behind a seam so tests can use a fake one.
protocol MeetingSystemAudioTapping: AnyObject {
  var samplesHandler: HWSystemAudioTapSamplesHandler? { get set }
  var interruptionHandler: ((Error) -> Void)? { get set }
  /// Throws when the tap is unavailable or the task is cancelled; nothing is left running then.
  func start(processIDs: [NSNumber]) async throws
  /// Returns once all captured audio has been delivered.
  func stop() async
}

extension HWSystemAudioTapCapture: MeetingSystemAudioTapping {
  func start(processIDs: [NSNumber]) async throws {
    let attempt = HWSystemTapStartAttempt()
    try await withTaskCancellationHandler {
      try await start(withProcessIDs: processIDs, attempt: attempt)
    } onCancel: {
      attempt.cancel()
    }
  }
}

/// When to try the system audio tap again after an output change or wake broke it.
struct MeetingSystemTapRecovery {
  /// Waits before each retry after a failed rebuild; after the last one the tap stays down until
  /// the next output change or wake.
  static let retryDelays: [TimeInterval] = [1, 2, 4]
  private(set) var failures = 0

  /// The delay before the next retry, or nil when retries are used up.
  mutating func recordFailure(delays: [TimeInterval] = retryDelays) -> TimeInterval? {
    failures += 1
    return failures <= delays.count ? delays[failures - 1] : nil
  }

  mutating func reset() { failures = 0 }
}

final class MeetingCaptureService: NSObject {
  /// Output routes settle in bursts (Bluetooth connects in steps); rebuild once after the last.
  static let systemTapRebuildDebounce: TimeInterval = 0.3
  private let systemQueue = DispatchQueue(
    label: "com.wonderwhisper.meeting.system-audio",
    qos: .userInitiated
  )
  private let microphoneQueue = DispatchQueue(
    label: "com.wonderwhisper.meeting.microphone",
    qos: .userInitiated
  )
  private let systemInput = MeetingNativeAudioInput()
  private let microphoneInput = MeetingNativeAudioInput()
  private let systemResampler = MeetingStreamResampler()
  private let microphoneResampler = MeetingStreamResampler()
  private let systemFramer = MeetingAudioChunkFramer(source: .systemAudio)
  private let microphoneFramer = MeetingAudioChunkFramer(source: .microphone)
  private let systemTap: MeetingSystemAudioTapping
  private let systemTapRetryDelays: [TimeInterval]
  private let originLock = NSLock()
  private let fatalErrorLock = NSLock()

  /// The meeting's stream and its recovery; nil when no meeting is capturing.
  private let streamRunLock = NSLock()
  private var streamRun: MeetingStreamRun?
  private let streamRetryDelays: [TimeInterval]
  private let microphoneStallTimeout: TimeInterval
  private let streamRetrySleep: (TimeInterval) async -> Void
  private let streamRecoveries = MeetingStreamRecoveryActivity()
  private var systemWriter: MeetingAudioSegmentWriter?
  private var microphoneWriter: MeetingAudioSegmentWriter?
  /// Capture time where the saved microphone audio ends; pauses are padded with silence so the
  /// saved file stays on the live timeline.
  private var microphoneWrittenEnd: TimeInterval = 0
  private var originPTS: TimeInterval?
  /// Capture time of the first saved system sample, and how many frames are saved since. Gaps
  /// after a tap rebuild or stream pause are padded so the saved length follows the live clock.
  private var systemTimelineStart: TimeInterval?
  private var systemWrittenFrames = 0
  /// What the tap had to drop in this recording, for the log.
  private var systemTapLoss = HWSystemTapLoss()
  // Tap recovery state, only touched on systemQueue.
  private var systemTapScope: MeetingApplicationScope?
  private var systemTapProcessIDs: [NSNumber] = []
  private var systemTapRecoveryActive = false
  private var systemTapRecovery = MeetingSystemTapRecovery()
  private var systemTapLost = false
  private var pendingSystemTapRebuild: DispatchWorkItem?
  /// The newest rebuild, running or finished.
  private var systemTapRebuild: Task<Void, Never>?
  private var outputDeviceListener: AudioObjectPropertyListenerBlock?
  private var wakeObserver: NSObjectProtocol?
  private var isSystemTapCapturing = false
  private var isSystemStreamOutputInstalled = false
  private var hasReportedFatalError = false
  private var onChunk: ((MeetingAudioChunk) -> Void)?
  private var onError: ((Error) -> Void)?
  private var onSystemAudioLost: ((Bool) -> Void)?

  init(
    systemTap: MeetingSystemAudioTapping = HWSystemAudioTapCapture(),
    systemTapRetryDelays: [TimeInterval] = MeetingSystemTapRecovery.retryDelays,
    streamRetryDelays: [TimeInterval] = MeetingStreamRecovery.retryDelays,
    microphoneStallTimeout: TimeInterval = MeetingStreamRecovery.microphoneStallTimeout,
    streamRetrySleep: @escaping (TimeInterval) async -> Void = MeetingStreamRecovery.sleep
  ) {
    self.systemTap = systemTap
    self.systemTapRetryDelays = systemTapRetryDelays
    self.streamRetryDelays = streamRetryDelays
    self.microphoneStallTimeout = microphoneStallTimeout
    self.streamRetrySleep = streamRetrySleep
    super.init()
  }

  var isCapturing: Bool { currentRun != nil || isSystemTapCapturing }

  private var currentRun: MeetingStreamRun? { streamRunLock.withLock { streamRun } }

  var currentStream: MeetingCaptureStream? { currentRun?.installedStream }

  /// Whether the current run is watching its stream for a microphone stall.
  var isWatchingForStreamStall: Bool { currentRun?.isWatchingForStall ?? false }

  /// Returns once every stream recovery this service began, in any meeting, has finished.
  func streamRecoveriesFinished() async { await streamRecoveries.idle() }

  func start(
    directory: URL,
    includedApplicationScope: MeetingApplicationScope? = nil,
    initialSegmentIndexes: [MeetingAudioSource: Int] = [:],
    timelineOffset: TimeInterval = 0,
    onChunk: @escaping (MeetingAudioChunk) -> Void,
    onError: @escaping (Error) -> Void,
    onSystemAudioLost: @escaping (Bool) -> Void = { _ in }
  ) async throws {
    guard currentRun == nil else { throw MeetingCaptureError.alreadyCapturing }
    try LiveSystemAccess.requireRecording()
    // A warm dictation microphone is released before this returns; none is held during the meeting.
    MeetingMicrophoneClaim.set(true)
    defer { if !isCapturing { MeetingMicrophoneClaim.set(false) } }

    let content = try await SCShareableContent.current
    let mainID = CGMainDisplayID()
    guard let display = content.displays.first(where: { $0.displayID == mainID })
      ?? content.displays.first else {
      throw MeetingCaptureError.noDisplay
    }

    let filter: SCContentFilter
    let systemAudioProcessIDs: [NSNumber]
    if let includedApplicationScope {
      let includedApplications = content.applications.filter {
        includedApplicationScope.matches(
          bundleID: $0.bundleIdentifier,
          executablePath: MeetingDetector.executablePath(for: $0.processID)
        )
      }
      guard !includedApplications.isEmpty else {
        throw MeetingCaptureError.meetingApplicationUnavailable
      }
      filter = SCContentFilter(
        display: display,
        including: includedApplications,
        exceptingWindows: []
      )
      systemAudioProcessIDs = MeetingDetector.audioProcessIDs(
        matching: includedApplicationScope
      )
      guard !systemAudioProcessIDs.isEmpty else {
        throw MeetingCaptureError.meetingApplicationUnavailable
      }
    } else {
      let ownBundleID = Bundle.main.bundleIdentifier
      let excludedApplications = content.applications.filter {
        $0.bundleIdentifier == ownBundleID
      }
      filter = SCContentFilter(
        display: display,
        excludingApplications: excludedApplications,
        exceptingWindows: []
      )
      systemAudioProcessIDs = []
    }
    let configuration = SCStreamConfiguration()
    configuration.width = 2
    configuration.height = 2
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
    configuration.queueDepth = 1
    configuration.capturesAudio = false
    configuration.captureMicrophone = true
    // On System default, a detected call records from the microphone the call app uses, so Me
    // is the voice the call hears (for example AirPods picked inside Zoom). A chosen device wins.
    let inputSelection = AudioInputSelection.load()
    let callScope = includedApplicationScope
    Self.applyMicrophone(inputSelection, callScope: callScope, to: configuration)
    let usesCallMicrophone = inputSelection == .systemDefault && callScope != nil
      && configuration.microphoneCaptureDeviceID != nil

    prepareRecording(
      directory: directory,
      initialSegmentIndexes: initialSegmentIndexes,
      timelineOffset: timelineOffset,
      onChunk: onChunk,
      onError: onError,
      onSystemAudioLost: onSystemAudioLost
    )

    do {
      do {
        try await startSystemTap(
          processIDs: systemAudioProcessIDs,
          scope: includedApplicationScope
        )
      } catch let error where !(error is CancellationError) {
        configuration.capturesAudio = true
        AppLog.dictation.warning(
          "MeetingCapture: Core Audio system tap unavailable; using ScreenCaptureKit system audio: \(error.localizedDescription)"
        )
      }

      var isFirstStream = true
      let makeStream: () throws -> MeetingCaptureStream = { [weak self] in
        guard let self else { throw CancellationError() }
        // A replacement looks up the microphone again (a chosen one may have gone), keeping the
        // call app's microphone when that is what the meeting records.
        if !isFirstStream {
          Self.applyMicrophone(AudioInputSelection.load(), callScope: callScope, to: configuration)
        }
        isFirstStream = false
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        if !self.isSystemTapCapturing {
          try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.systemQueue)
          self.isSystemStreamOutputInstalled = true
        }
        try stream.addStreamOutput(
          self,
          type: .microphone,
          sampleHandlerQueue: self.microphoneQueue
        )
        return stream
      }
      let fellBack = try await startStream(
        using: makeStream,
        fallBack: usesCallMicrophone ? {
          // The call app's microphone failed to start: this start uses System default, and a
          // later restart looks the call app's microphone up again.
          isFirstStream = true
          configuration.microphoneCaptureDeviceID = nil
        } : nil
      )
      // As dictation does: a microphone at half input volume is too quiet for the transcriber.
      // Unlike dictation this does not depend on the voice processing setting: meeting capture
      // never uses voice processing, so there is no automatic gain control to defer to. Only the
      // microphone this capture started on is raised, and nothing after a fallback.
      if !fellBack {
        let uid = configuration.microphoneCaptureDeviceID
        DispatchQueue.global(qos: .userInitiated).async {
          if let uid {
            _ = AudioDeviceManager.raiseInputVolumeIfNeeded(uid: uid)
          } else {
            _ = AudioDeviceManager.raiseInputVolumeIfNeeded(for: .systemDefault)
          }
        }
      }
      if isSystemTapCapturing {
        startSystemTapRouteMonitoring()
        AppLog.dictation.log(
          "MeetingCapture: Core Audio system tap and microphone capture started"
        )
      } else {
        AppLog.dictation.log(
          "MeetingCapture: ScreenCaptureKit system audio and microphone capture started"
        )
      }
    } catch {
      for stream in endStreamRun() {
        if let stream = stream as? SCStream { removeOutputs(from: stream) }
      }
      await stopSystemTap()
      await onSystemQueue { self.resetSystemCapture() }
      microphoneQueue.sync { resetMicrophoneCapture() }
      forgetSystemTap()
      isSystemStreamOutputInstalled = false
      self.systemWriter = nil
      self.microphoneWriter = nil
      throw error
    }
  }

  /// Resets the timeline and opens the durable writers for a new capture.
  func prepareRecording(
    directory: URL,
    initialSegmentIndexes: [MeetingAudioSource: Int] = [:],
    timelineOffset: TimeInterval = 0,
    onChunk: @escaping (MeetingAudioChunk) -> Void,
    onError: @escaping (Error) -> Void,
    onSystemAudioLost: @escaping (Bool) -> Void = { _ in }
  ) {
    self.onChunk = onChunk
    self.onError = onError
    self.onSystemAudioLost = onSystemAudioLost
    originLock.withLock { originPTS = nil }
    systemQueue.sync { resetSystemCapture() }
    microphoneQueue.sync { resetMicrophoneCapture() }
    resetFatalErrorState()
    self.systemWriter = MeetingAudioSegmentWriter(
      directory: directory,
      source: .systemAudio,
      initialSegmentIndex: initialSegmentIndexes[.systemAudio] ?? 0,
      timelineOffset: timelineOffset
    )
    self.microphoneWriter = MeetingAudioSegmentWriter(
      directory: directory,
      source: .microphone,
      initialSegmentIndex: initialSegmentIndexes[.microphone] ?? 0,
      timelineOffset: timelineOffset
    )
  }

  /// On systemQueue. Drops unfinished audio and the timeline of the previous capture.
  private func resetSystemCapture() {
    systemInput.reset()
    systemResampler.reset()
    systemFramer.reset()
    systemTimelineStart = nil
    systemWrittenFrames = 0
    systemTapLoss = HWSystemTapLoss()
  }

  /// On microphoneQueue. Drops unfinished audio and the timeline of the previous capture.
  private func resetMicrophoneCapture() {
    microphoneInput.reset()
    microphoneResampler.reset()
    microphoneFramer.reset()
    microphoneWrittenEnd = 0
  }

  /// Runs `work` on systemQueue without blocking the calling task's thread.
  private func onSystemQueue<Result>(_ work: @escaping () -> Result) async -> Result {
    await withCheckedContinuation { continuation in
      systemQueue.async { continuation.resume(returning: work()) }
    }
  }

  /// Starts the Core Audio tap; throws when it is unavailable so ScreenCaptureKit takes over, or
  /// CancellationError when the task was cancelled.
  func startSystemTap(processIDs: [NSNumber], scope: MeetingApplicationScope?) async throws {
    systemTap.samplesHandler = { [weak self] data, sampleRate, hostTime, loss in
      self?.handleSystemTapData(data, sampleRate: sampleRate, hostTime: hostTime, loss: loss)
    }
    systemTap.interruptionHandler = { [weak self] error in
      AppLog.dictation.error(
        "MeetingCapture: system audio tap stopped: \(error.localizedDescription)"
      )
      self?.systemTapWasInterrupted()
    }
    // Set before the start, so an interruption right after it is not missed.
    await onSystemQueue {
      self.systemTapScope = scope
      self.systemTapProcessIDs = processIDs
      self.systemTapRecovery.reset()
      self.systemTapLost = false
      self.systemTapRecoveryActive = true
    }
    do {
      try await systemTap.start(processIDs: processIDs)
    } catch {
      await onSystemQueue { self.endSystemTapRecovery() }
      forgetSystemTap()
      throw Task.isCancelled ? CancellationError() : error
    }
    isSystemTapCapturing = true
  }

  /// A tap made before an output change or sleep may stop delivering, so rebuild it after
  /// either. Only listens; never changes the default device.
  private func startSystemTapRouteMonitoring() {
    let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      self?.scheduleSystemTapRebuild(reason: "output device changed")
    }
    var address = Self.defaultOutputDeviceAddress
    if AudioObjectAddPropertyListenerBlock(
      AudioObjectID(kAudioObjectSystemObject),
      &address,
      systemQueue,
      listener
    ) == noErr {
      systemQueue.sync { outputDeviceListener = listener }
    }
    let observer = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification,
      object: nil,
      queue: nil
    ) { [weak self] _ in
      self?.systemQueue.async { self?.scheduleSystemTapRebuild(reason: "Mac woke") }
    }
    systemQueue.sync { wakeObserver = observer }
  }

  private static var defaultOutputDeviceAddress: AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
  }

  /// On systemQueue. A new route or wake earns a fresh set of retries.
  private func scheduleSystemTapRebuild(reason: String) {
    guard systemTapRecoveryActive else { return }
    systemTapRecovery.reset()
    scheduleSystemTapRebuild(after: Self.systemTapRebuildDebounce, reason: reason)
  }

  private func systemTapWasInterrupted() {
    let work = DispatchWorkItem { [weak self] in
      self?.scheduleSystemTapRebuild(reason: "tap format changed")
    }
    systemQueue.async(execute: work)
  }

  private func scheduleSystemTapRebuild(after delay: TimeInterval, reason: String) {
    pendingSystemTapRebuild?.cancel()
    let work = DispatchWorkItem { [weak self] in
      self?.beginSystemTapRebuild(reason: reason)
    }
    pendingSystemTapRebuild = work
    systemQueue.asyncAfter(deadline: .now() + delay, execute: work)
  }

  /// Rebuilds the tap now and returns once that finished or a newer rebuild took over.
  func rebuildSystemTap(reason: String) async {
    await onSystemQueue { self.beginSystemTapRebuild(reason: reason) }?.value
  }

  /// On systemQueue. Rebuilds run one at a time: a new one cancels the one before, which gives up
  /// waiting at once, and starts when that has finished.
  @discardableResult
  private func beginSystemTapRebuild(reason: String) -> Task<Void, Never>? {
    guard systemTapRecoveryActive else { return nil }
    pendingSystemTapRebuild = nil
    let previous = systemTapRebuild
    previous?.cancel()
    let rebuild = Task(priority: .userInitiated) { [weak self] in
      await previous?.value
      guard !Task.isCancelled else { return }
      await self?.performSystemTapRebuild(reason: reason)
    }
    systemTapRebuild = rebuild
    return rebuild
  }

  /// Stops the old tap before starting the new one, so audio never overlaps; the gap between them
  /// is padded in the saved file and left visible in chunk times.
  private func performSystemTapRebuild(reason: String) async {
    await systemTap.stop()
    let processIDs = await onSystemQueue { () -> [NSNumber] in
      self.endEpoch(of: .systemAudio)
      if let scope = self.systemTapScope {
        let current = MeetingDetector.audioProcessIDs(matching: scope)
        if !current.isEmpty { self.systemTapProcessIDs = current }
      }
      return self.systemTapProcessIDs
    }
    var failure: Error?
    do {
      try await systemTap.start(processIDs: processIDs)
    } catch {
      failure = error
    }
    // Whoever cancelled this decides what happens to the tap next.
    guard !Task.isCancelled else { return }
    await onSystemQueue { self.finishSystemTapRebuild(failure: failure, reason: reason) }
  }

  /// On systemQueue.
  private func finishSystemTapRebuild(failure: Error?, reason: String) {
    guard systemTapRecoveryActive else { return }
    guard let failure else {
      systemTapRecovery.reset()
      AppLog.dictation.log("MeetingCapture: system audio tap rebuilt (\(reason))")
      if systemTapLost {
        systemTapLost = false
        onSystemAudioLost?(false)
      }
      return
    }
    AppLog.dictation.error(
      "MeetingCapture: system audio tap rebuild failed (\(reason)): \(failure.localizedDescription)"
    )
    if let delay = systemTapRecovery.recordFailure(delays: systemTapRetryDelays) {
      scheduleSystemTapRebuild(after: delay, reason: reason)
    } else if !systemTapLost {
      systemTapLost = true
      onSystemAudioLost?(true)
    }
  }

  /// Ends recovery first so no rebuild can start the tap again, then stops the tap.
  private func stopSystemTap() async {
    let rebuild = await onSystemQueue { () -> Task<Void, Never>? in
      self.endSystemTapRecovery()
      return self.systemTapRebuild
    }
    await rebuild?.value
    await systemTap.stop()
  }

  /// On systemQueue.
  private func endSystemTapRecovery() {
    systemTapRecoveryActive = false
    pendingSystemTapRebuild?.cancel()
    pendingSystemTapRebuild = nil
    systemTapRebuild?.cancel()
    if let listener = outputDeviceListener {
      var address = Self.defaultOutputDeviceAddress
      AudioObjectRemovePropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        systemQueue,
        listener
      )
      outputDeviceListener = nil
    }
    if let wakeObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
      self.wakeObserver = nil
    }
  }

  private func forgetSystemTap() {
    systemTap.samplesHandler = nil
    systemTap.interruptionHandler = nil
    isSystemTapCapturing = false
  }

  func stop() async -> [String] {
    // A run that already ended on an error still owns this meeting's files.
    let hadRun = currentRun != nil
    let streams = endStreamRun()
    guard hadRun || isSystemTapCapturing else { return [] }
    for stream in streams {
      try? await stream.stopCapture()
      if let stream = stream as? SCStream { removeOutputs(from: stream) }
    }
    isSystemStreamOutputInstalled = false

    await stopSystemTap()
    let loss = await onSystemQueue { () -> HWSystemTapLoss in
      self.endEpoch(of: .systemAudio)
      self.systemWriter?.finish()
      return self.systemTapLoss
    }
    if loss.packets > 0 {
      AppLog.dictation.warning(
        "MeetingCapture: system audio tap dropped \(loss.packets) buffers, \(loss.frames) frames"
      )
    }
    microphoneQueue.sync {
      endEpoch(of: .microphone)
      microphoneWriter?.finish()
    }
    forgetSystemTap()
    let files = (systemWriter?.filenames ?? []) + (microphoneWriter?.filenames ?? [])
    systemWriter = nil
    microphoneWriter = nil
    onChunk = nil
    onError = nil
    onSystemAudioLost = nil
    AppLog.dictation.log("MeetingCapture: stopped with \(files.count) durable audio segments")
    MeetingMicrophoneClaim.set(false)
    return files.sorted()
  }

  /// Seconds since the first audio of either source. An invalid time is nil and never moves that
  /// shared origin.
  private func relativeTime(forAbsoluteTime absoluteTime: TimeInterval) -> TimeInterval? {
    guard absoluteTime.isFinite else { return nil }
    return originLock.withLock {
      let origin = originPTS ?? absoluteTime
      originPTS = origin
      return max(0, absoluteTime - origin)
    }
  }

  private func handleSystemTapData(
    _ data: Data,
    sampleRate: Double,
    hostTime: TimeInterval,
    loss: HWSystemTapLoss
  ) {
    guard sampleRate > 0 else { return }
    if loss.packets > 0 {
      skipLostSystemAudio(loss, sampleRate: sampleRate, resumingAt: hostTime)
    }
    guard !data.isEmpty else { return }
    let samples = data.withUnsafeBytes { bytes -> [Float] in
      Array(bytes.bindMemory(to: Float.self))
    }
    capture(samples, sampleRate: sampleRate, hostTime: hostTime, source: .systemAudio)
  }

  /// The tap dropped audio before `hostTime` (NaN at the end of a run). However short, the loss
  /// ends the epoch: live audio keeps the hole and the saved file gets the same length of silence.
  private func skipLostSystemAudio(
    _ loss: HWSystemTapLoss,
    sampleRate: Double,
    resumingAt hostTime: TimeInterval
  ) {
    systemTapLoss.packets += loss.packets
    systemTapLoss.frames += loss.frames
    endEpoch(of: .systemAudio)
    // With nothing saved yet, the first audio sets where the timeline starts.
    guard systemTimelineStart != nil else { return }
    let end = systemResampler.skip(
      Double(loss.frames) / sampleRate,
      resumingAt: relativeTime(forAbsoluteTime: hostTime)
    )
    do {
      try padSystemAudio(to: end, minimumGap: 0)
    } catch {
      reportCaptureFailure(error, source: .systemAudio)
    }
  }

  /// Handles one ScreenCaptureKit buffer, on the source's queue.
  func handle(_ sampleBuffer: CMSampleBuffer, source: MeetingAudioSource) {
    guard CMSampleBufferIsValid(sampleBuffer),
          CMSampleBufferDataIsReady(sampleBuffer) else { return }
    let input = source == .systemAudio ? systemInput : microphoneInput
    do {
      let audio = try input.read(sampleBuffer)
      if audio.isNewFormat { endEpoch(of: source) }
      capture(
        audio.samples,
        sampleRate: audio.sampleRate,
        hostTime: CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer)),
        source: source
      )
    } catch {
      reportCaptureFailure(error, source: source)
    }
  }

  /// The one path for native mono audio from the tap and both ScreenCaptureKit outputs. A gap or
  /// rate change ends the epoch before the new audio is added to anything.
  private func capture(
    _ samples: [Float],
    sampleRate: Double,
    hostTime: TimeInterval,
    source: MeetingAudioSource
  ) {
    guard !samples.isEmpty else { return }
    let resampler = resampler(for: source)
    let startTime = relativeTime(forAbsoluteTime: hostTime)
    if resampler.isBoundary(before: startTime, sampleRate: sampleRate) {
      endEpoch(of: source)
    }
    do {
      let audio = try resampler.append(samples, sampleRate: sampleRate, startTime: startTime)
      if let audio { try store(audio, source: source) }
    } catch {
      reportCaptureFailure(error, source: source)
    }
  }

  /// Ends a contiguous stretch of a source, on its queue (the tap must be stopped, or be the
  /// caller). In order: the partial native batch, the converter's tail, then the partial live
  /// chunk. The next audio starts on its own timestamp.
  private func endEpoch(of source: MeetingAudioSource) {
    do {
      if let audio = try resampler(for: source).finish() { try store(audio, source: source) }
    } catch {
      reportCaptureFailure(error, source: source)
    }
    let framer = source == .systemAudio ? systemFramer : microphoneFramer
    framer.finish().forEach { onChunk?($0) }
  }

  private func resampler(for source: MeetingAudioSource) -> MeetingStreamResampler {
    source == .systemAudio ? systemResampler : microphoneResampler
  }

  private func store(_ audio: MeetingResampledAudio, source: MeetingAudioSource) throws {
    if source == .systemAudio {
      try appendSystemSamples(audio.samples, startTime: audio.startTime)
    } else {
      try appendMicrophoneSamples(audio.samples, startTime: audio.startTime)
    }
  }

  private func reportCaptureFailure(_ error: Error, source: MeetingAudioSource) {
    AppLog.dictation.error(
      "MeetingCapture: \(source.rawValue) sample failed: \(error.localizedDescription)"
    )
    reportFatalError(error)
  }

  private func appendSystemSamples(_ samples: [Float], startTime: TimeInterval) throws {
    // Gaps too short to count are carried until they add up.
    try padSystemAudio(to: startTime, minimumGap: MeetingAudioGapPadding.minimumGap)
    try systemWriter?.append(samples: samples)
    systemWrittenFrames += samples.count
    systemFramer.append(samples: samples, startTime: startTime).forEach { onChunk?($0) }
  }

  /// Pads the whole gap between the saved audio and `time`, however long, if it is above
  /// `minimumGap`.
  private func padSystemAudio(to time: TimeInterval, minimumGap: TimeInterval) throws {
    let rate = Double(MeetingAudioChunkFramer.sampleRate)
    let origin = systemTimelineStart ?? time
    systemTimelineStart = origin
    let gap = Int(((time - origin) * rate).rounded()) - systemWrittenFrames
    if Double(gap) / rate > minimumGap { try appendSystemSilence(frames: gap) }
  }

  /// Writes silence in one-second blocks so a long outage never needs one huge buffer.
  private func appendSystemSilence(frames: Int) throws {
    let block = [Float](repeating: 0, count: MeetingAudioChunkFramer.sampleRate)
    var remaining = frames
    while remaining > 0 {
      let count = min(remaining, block.count)
      try systemWriter?.append(samples: count == block.count ? block : Array(block[..<count]))
      systemWrittenFrames += count
      remaining -= count
    }
  }

  private func appendMicrophoneSamples(_ samples: [Float], startTime: TimeInterval) throws {
    let padding = MeetingAudioGapPadding.silenceSamples(
      writtenEnd: microphoneWrittenEnd,
      chunkStart: startTime,
      sampleRate: MeetingAudioChunkFramer.sampleRate
    )
    if padding > 0 {
      try microphoneWriter?.append(samples: [Float](repeating: 0, count: padding))
    }
    try microphoneWriter?.append(samples: samples)
    microphoneWrittenEnd = max(microphoneWrittenEnd, startTime)
      + Double(samples.count) / Double(MeetingAudioChunkFramer.sampleRate)
    microphoneFramer.append(samples: samples, startTime: startTime).forEach { onChunk?($0) }
  }

  private func reportFatalError(_ error: Error) {
    fatalErrorLock.lock()
    let shouldReport = !hasReportedFatalError
    hasReportedFatalError = true
    fatalErrorLock.unlock()
    if shouldReport {
      onError?(error)
    }
  }

  private func resetFatalErrorState() {
    fatalErrorLock.lock()
    hasReportedFatalError = false
    fatalErrorLock.unlock()
  }
}

extension MeetingCaptureService: SCStreamOutput {
  func stream(
    _ stream: SCStream,
    didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
    of outputType: SCStreamOutputType
  ) {
    guard acceptsBuffer(from: stream, isMicrophone: outputType == .microphone) else { return }
    switch outputType {
    case .audio:
      handle(sampleBuffer, source: .systemAudio)
    case .microphone:
      handle(sampleBuffer, source: .microphone)
    default:
      break
    }
  }
}

extension MeetingCaptureService: SCStreamDelegate {
  func stream(_ stream: SCStream, didStopWithError error: Error) {
    handleStreamStop(stream, error: error)
  }
}

extension MeetingCaptureService {
  /// Uses the chosen microphone, or the next available one in the user's order when it is gone.
  /// On System default it uses the microphone the call app records from, when there is a call
  /// scope and the app has one; otherwise it leaves the choice to macOS.
  static func applyMicrophone(
    _ selection: AudioInputSelection,
    callScope: MeetingApplicationScope? = nil,
    to configuration: SCStreamConfiguration
  ) {
    if case .deviceUID = selection,
       let uid = AudioDeviceManager.resolvedInputUID(for: selection) {
      configuration.microphoneCaptureDeviceID = uid
    } else if selection == .systemDefault, let callScope,
              let uid = MeetingDetector.callInputDeviceUID(matching: callScope) {
      configuration.microphoneCaptureDeviceID = uid
      AppLog.dictation.log("MeetingCapture: microphone matches the call app")
    } else {
      configuration.microphoneCaptureDeviceID = nil
    }
  }

  /// Creates this meeting's run and starts its first stream. `makeStream` builds a stream with
  /// the meeting's outputs; recovery calls it again for each replacement.
  /// When the first stream fails to start (not permanently) and `fallBack` is given, that run is
  /// ended and its
  /// stream stopped, so nothing of it counts, then `fallBack` changes the configuration and a new
  /// run starts once. Returns whether it fell back.
  @discardableResult
  func startStream(
    using makeStream: @escaping () throws -> MeetingCaptureStream,
    fallBack: (() -> Void)? = nil
  ) async throws -> Bool {
    do {
      try await startRun(using: makeStream)
      return false
    } catch {
      // A user stop, a permission error or cancellation is not a microphone failure.
      guard let fallBack, !MeetingStreamRecovery.isPermanent(error),
            !(error is CancellationError) else { throw error }
      AppLog.dictation.warning(
        "MeetingCapture: call app microphone failed (\(error.localizedDescription)); using System default"
      )
      for stream in endStreamRun() {
        try? await stream.stopCapture()
        if let stream = stream as? SCStream { removeOutputs(from: stream) }
      }
      // The replacement may use another microphone at the same rate.
      markStreamGap()
      fallBack()
      try await startRun(using: makeStream)
      return true
    }
  }

  private func startRun(using makeStream: @escaping () throws -> MeetingCaptureStream) async throws {
    let run = MeetingStreamRun(
      makeStream: makeStream,
      retryDelays: streamRetryDelays,
      sleep: streamRetrySleep,
      recoveries: streamRecoveries,
      stallTimeout: microphoneStallTimeout,
      stallQueue: microphoneQueue,
      onGap: { [weak self] in self?.markStreamGap() },
      onFatal: { [weak self] in self?.reportFatalError($0) }
    )
    streamRunLock.withLock { streamRun = run }
    try await run.start()
  }

  /// Ends and forgets the meeting's run, returning its streams to stop and release.
  private func endStreamRun() -> [MeetingCaptureStream] {
    let run = streamRunLock.withLock { () -> MeetingStreamRun? in
      defer { streamRun = nil }
      return streamRun
    }
    return run?.end() ?? []
  }

  private func removeOutputs(from stream: SCStream) {
    if isSystemStreamOutputInstalled {
      try? stream.removeStreamOutput(self, type: .audio)
    }
    try? stream.removeStreamOutput(self, type: .microphone)
  }

  func acceptsBuffer(from source: AnyObject, isMicrophone: Bool) -> Bool {
    currentRun?.acceptsBuffer(from: source, isMicrophone: isMicrophone) ?? false
  }

  func handleStreamStop(_ stopped: AnyObject, error: Error) {
    currentRun?.handleStop(stopped, error: error)
  }

  /// Ends the partial frames before the outage so resumed audio starts on its own timestamps.
  private func markStreamGap() {
    microphoneQueue.sync { endEpoch(of: .microphone) }
    guard isSystemStreamOutputInstalled else { return }
    systemQueue.sync { endEpoch(of: .systemAudio) }
  }
}
