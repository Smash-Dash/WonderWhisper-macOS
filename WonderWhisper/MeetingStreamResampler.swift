import Foundation
import AVFAudio
import FluidAudio

/// Contiguous 16 kHz mono audio and the capture time of its first sample.
struct MeetingResampledAudio {
  let samples: [Float]
  let startTime: TimeInterval
}

/// Turns one meeting source's native mono audio into 16 kHz audio with one converter per epoch.
/// An epoch is a stretch of audio with no gap and one format. The converter keeps its filter
/// state from buffer to buffer, so there are no seams inside an epoch.
///
/// Times come from frame counts, never from the buffer that happened to push the output out: the
/// converter holds back about 10 ms. An epoch's output always ends on the frame nearest to its
/// exact input length, and that exact end carries into the next epoch, so rounding never adds up.
///
/// The owner calls `finish()` before `append` whenever `isBoundary` says so or the source was
/// interrupted. Not thread-safe: each source uses its own from one queue at a time.
final class MeetingStreamResampler {
  typealias ConverterFactory = (_ input: AVAudioFormat, _ output: AVAudioFormat) -> AVAudioConverter?

  private struct Epoch {
    let sampleRate: Double
    /// Where the epoch starts on the meeting timeline, in 16 kHz frames: exact, and as placed.
    let exactStart: Double
    let startFrame: Int
    var inputFrames = 0
    var emittedFrames = 0
    /// Native frames to collect before the next conversion.
    var nextBatch: Int

    /// Where the audio received so far ends, in 16 kHz frames.
    var exactEnd: Double {
      exactStart + Double(inputFrames) * MeetingStreamResampler.outputRate / sampleRate
    }
  }

  private static let outputRate = Double(MeetingAudioChunkFramer.sampleRate)
  private static let batchDuration: TimeInterval = 0.1
  /// Added once, to a converted epoch's first batch. It covers what the converter holds back (up
  /// to 21 ms, at 8 kHz), so every later 100 ms batch completes a 100 ms live chunk.
  private static let converterLead: TimeInterval = 0.025
  /// The converter takes at most this many frames at a time. Given more, it keeps the rest for a
  /// later call, which would delay live audio by up to another 100 ms.
  private static let maximumInputFrames = 4_096
  private static let rateTolerance = 0.5

  private let makeConverter: ConverterFactory
  private var pending = MeetingSampleQueue()
  private var epoch: Epoch?
  private var converter: AVAudioConverter?
  private var inputBuffer: AVAudioPCMBuffer?
  private var outputBuffer: AVAudioPCMBuffer?
  /// Where the last epoch ended, in 16 kHz frames. A later epoch never starts before it.
  private var timelineEnd: Double = 0

  init(makeConverter: @escaping ConverterFactory = MeetingStreamResampler.makeConverter) {
    self.makeConverter = makeConverter
  }

  /// The same quality FluidAudio uses by default, which meeting audio has always had.
  static func makeConverter(from input: AVAudioFormat, to output: AVAudioFormat) -> AVAudioConverter? {
    let converter = AVAudioConverter(from: input, to: output)
    converter?.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
    converter?.sampleRateConverterQuality = AVAudioQuality.medium.rawValue
    return converter
  }

  /// Whether audio at `startTime` cannot continue the current epoch: the rate changed, or it
  /// starts more than 30 ms after the frames received so far end. Smaller steps are jitter. An
  /// invalid (nil) or earlier time is not a gap: the audio is kept and follows on.
  func isBoundary(before startTime: TimeInterval?, sampleRate: Double) -> Bool {
    guard let epoch else { return false }
    if abs(epoch.sampleRate - sampleRate) > Self.rateTolerance { return true }
    guard let startTime else { return false }
    return startTime - epoch.exactEnd / Self.outputRate > MeetingAudioGapPadding.minimumGap
  }

  /// Adds native audio and returns the 16 kHz audio that is ready, if any.
  func append(
    _ samples: [Float],
    sampleRate: Double,
    startTime: TimeInterval?
  ) throws -> MeetingResampledAudio? {
    guard !samples.isEmpty else { return nil }
    do {
      if epoch == nil { try beginEpoch(sampleRate: sampleRate, startTime: startTime) }
      pending.append(samples)
      epoch?.inputFrames += samples.count
      var output: [Float] = []
      while let batch = epoch?.nextBatch, pending.count >= batch {
        try convertPending(frames: batch, into: &output)
        epoch?.nextBatch = Self.frames(in: Self.batchDuration, at: sampleRate)
      }
      return emit(output)
    } catch {
      endEpoch()
      throw error
    }
  }

  /// Ends the epoch: converts the partial batch, drains the converter, and returns what is left.
  func finish() throws -> MeetingResampledAudio? {
    guard let ending = epoch else { return nil }
    defer { endEpoch() }
    let endFrame = Int(ending.exactEnd.rounded())
    let remaining = max(0, endFrame - ending.startFrame - ending.emittedFrames)
    var output: [Float] = []
    try convertPending(frames: pending.count, into: &output)
    if let converter {
      try convert(using: converter, input: nil, limit: remaining, into: &output)
    }
    // The converter rounds its own length, so it can be one frame out either way.
    if output.count > remaining {
      output.removeLast(output.count - remaining)
    } else {
      output.append(contentsOf: repeatElement(output.last ?? 0, count: remaining - output.count))
    }
    return emit(output)
  }

  /// Moves the timeline on over audio that was counted but lost, after `finish()`, and returns
  /// where it then ends. When the time of the next audio is known, the count never puts the end
  /// more than jitter past it. The next epoch still starts at that time if it is later, so the
  /// loss is never counted twice.
  func skip(_ duration: TimeInterval, resumingAt startTime: TimeInterval?) -> TimeInterval {
    let end = timelineEnd / Self.outputRate
    let latest = startTime.map { max($0, end) + MeetingAudioGapPadding.minimumGap }
      ?? end + MeetingAudioGapPadding.maximumGap
    timelineEnd = min(end + duration, latest) * Self.outputRate
    return timelineEnd / Self.outputRate
  }

  /// Forgets everything, including the timeline, for a new capture.
  func reset() {
    endEpoch()
    timelineEnd = 0
  }

  private func beginEpoch(sampleRate: Double, startTime: TimeInterval?) throws {
    let start = max(timelineEnd, startTime.map { $0 * Self.outputRate } ?? timelineEnd)
    var nextBatch = Self.frames(in: Self.batchDuration, at: sampleRate)
    if sampleRate != Self.outputRate {
      try prepareConverter(sampleRate: sampleRate)
      nextBatch += Self.frames(in: Self.converterLead, at: sampleRate)
    }
    epoch = Epoch(
      sampleRate: sampleRate,
      exactStart: start,
      startFrame: Int(start.rounded()),
      nextBatch: nextBatch
    )
  }

  private func endEpoch() {
    if let epoch { timelineEnd = epoch.exactEnd }
    epoch = nil
    converter = nil
    inputBuffer = nil
    outputBuffer = nil
    pending.removeAll()
  }

  private func prepareConverter(sampleRate: Double) throws {
    guard let input = Self.monoFormat(sampleRate), let output = Self.monoFormat(Self.outputRate),
          let converter = makeConverter(input, output) else {
      throw AudioConverterError.failedToCreateConverter
    }
    let outputCapacity = Double(Self.maximumInputFrames) * Self.outputRate / sampleRate + 1_024
    guard let inputBuffer = AVAudioPCMBuffer(
      pcmFormat: input, frameCapacity: AVAudioFrameCount(Self.maximumInputFrames)
    ), let outputBuffer = AVAudioPCMBuffer(
      pcmFormat: output, frameCapacity: AVAudioFrameCount(outputCapacity.rounded(.up))
    ) else {
      throw AudioConverterError.failedToCreateBuffer
    }
    self.converter = converter
    self.inputBuffer = inputBuffer
    self.outputBuffer = outputBuffer
  }

  private static func monoFormat(_ sampleRate: Double) -> AVAudioFormat? {
    AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false
    )
  }

  private static func frames(in duration: TimeInterval, at sampleRate: Double) -> Int {
    max(1, Int((sampleRate * duration).rounded(.up)))
  }

  /// Stamps output with the frames emitted before it, then counts it.
  private func emit(_ samples: [Float]) -> MeetingResampledAudio? {
    guard !samples.isEmpty, let current = epoch else { return nil }
    let startFrame = current.startFrame + current.emittedFrames
    epoch?.emittedFrames += samples.count
    return MeetingResampledAudio(
      samples: samples,
      startTime: Double(startFrame) / Self.outputRate
    )
  }

  private func convertPending(frames: Int, into output: inout [Float]) throws {
    guard let converter else {
      pending.read(frames) { output.append(contentsOf: $0) }
      return
    }
    guard let inputBuffer, let channel = inputBuffer.floatChannelData?[0] else {
      throw AudioConverterError.failedToCreateBuffer
    }
    var remaining = frames
    while remaining > 0 {
      let count = min(remaining, Self.maximumInputFrames)
      pending.read(count) { samples in
        guard let source = samples.baseAddress else { return }
        channel.update(from: source, count: samples.count)
      }
      inputBuffer.frameLength = AVAudioFrameCount(count)
      try convert(using: converter, input: inputBuffer, into: &output)
      remaining -= count
    }
  }

  /// Converts until the converter has nothing more to give. `input` is supplied once; after it the
  /// converter is told there is no data for now, which keeps its state. `input == nil` ends the
  /// stream and drains it, up to `limit` samples in `output`.
  private func convert(
    using converter: AVAudioConverter,
    input: AVAudioPCMBuffer?,
    limit: Int = .max,
    into output: inout [Float]
  ) throws {
    guard let outputBuffer, let channel = outputBuffer.floatChannelData?[0] else {
      throw AudioConverterError.failedToCreateBuffer
    }
    var supplied = false
    while output.count < limit {
      outputBuffer.frameLength = 0
      var error: NSError?
      let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
        guard let input, !supplied else {
          outStatus.pointee = input == nil ? .endOfStream : .noDataNow
          return nil
        }
        supplied = true
        outStatus.pointee = .haveData
        return input
      }
      guard status != .error else { throw AudioConverterError.conversionFailed(error) }
      output.append(contentsOf: UnsafeBufferPointer(
        start: channel, count: Int(outputBuffer.frameLength)
      ))
      if outputBuffer.frameLength == 0 || status == .endOfStream { break }
    }
    // No output and the input never read: the next buffer would overwrite it.
    guard input == nil || supplied else { throw AudioConverterError.conversionFailed(nil) }
  }
}
