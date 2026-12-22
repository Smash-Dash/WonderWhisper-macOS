import Foundation
import AVFoundation
import CoreMedia
import Testing
@testable import WonderWhisper

/// Synthetic meeting audio and ways to feed it to capture and read back what was saved.
enum MeetingTestAudio {
  static func tone(_ frequency: Double, rate: Double, frames: Int, amplitude: Double = 0.5) -> [Float] {
    (0..<frames).map { Float(amplitude * cos(2 * .pi * frequency * Double($0) / rate)) }
  }

  /// A linear sweep from `low` to `high` Hz.
  static func sweep(_ low: Double, _ high: Double, rate: Double, frames: Int) -> [Float] {
    let seconds = Double(frames) / rate
    return (0..<frames).map {
      let time = Double($0) / rate
      return Float(0.4 * sin(2 * .pi * (low * time + (high - low) * time * time / (2 * seconds))))
    }
  }

  /// Zeros with a single 1.0 every `spacing` frames.
  static func impulses(every spacing: Int, frames: Int) -> [Float] {
    (0..<frames).map { $0 > 0 && $0 % spacing == 0 ? 1 : 0 }
  }

  /// Splits `samples` into buffers whose sizes repeat `sizes`.
  static func split(_ samples: [Float], sizes: [Int]) -> [ArraySlice<Float>] {
    var result: [ArraySlice<Float>] = []
    var start = 0
    while start < samples.count {
      let end = min(samples.count, start + sizes[result.count % sizes.count])
      result.append(samples[start..<end])
      start = end
    }
    return result
  }

  static func format(
    _ commonFormat: AVAudioCommonFormat = .pcmFormatFloat32,
    rate: Double,
    channels: UInt32,
    interleaved: Bool
  ) throws -> AVAudioFormat {
    let layout = try #require(AVAudioChannelLayout(
      layoutTag: channels == 1 ? kAudioChannelLayoutTag_Mono
        : channels == 2 ? kAudioChannelLayoutTag_Stereo
        : kAudioChannelLayoutTag_DiscreteInOrder | channels
    ))
    return AVAudioFormat(
      commonFormat: commonFormat, sampleRate: rate, interleaved: interleaved, channelLayout: layout
    )
  }

  /// A ScreenCaptureKit-style buffer: `channels` are laid out as `format` says.
  static func sampleBuffer(
    _ channels: [[Float]],
    format: AVAudioFormat,
    time: CMTime
  ) throws -> CMSampleBuffer {
    let frames = channels[0].count
    let buffer = try #require(AVAudioPCMBuffer(
      pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)
    ))
    buffer.frameLength = AVAudioFrameCount(frames)
    let list = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
    for (channel, samples) in channels.enumerated() {
      let data = try #require(list[format.isInterleaved ? 0 : channel].mData)
      let stride = format.isInterleaved ? channels.count : 1
      let offset = format.isInterleaved ? channel : 0
      for (index, value) in samples.enumerated() {
        if format.commonFormat == .pcmFormatInt16 {
          data.assumingMemoryBound(to: Int16.self)[index * stride + offset] = Int16(value * 32_767)
        } else {
          data.assumingMemoryBound(to: Float.self)[index * stride + offset] = value
        }
      }
    }
    var description: CMAudioFormatDescription?
    try #require(CMAudioFormatDescriptionCreate(
      allocator: nil, asbd: format.streamDescription, layoutSize: 0, layout: nil,
      magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description
    ) == noErr)
    var timing = CMSampleTimingInfo(
      duration: CMTime(value: 1, timescale: CMTimeScale(format.sampleRate)),
      presentationTimeStamp: time,
      decodeTimeStamp: .invalid
    )
    var sampleBuffer: CMSampleBuffer?
    try #require(CMSampleBufferCreate(
      allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
      formatDescription: description, sampleCount: frames, sampleTimingEntryCount: 1,
      sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
      sampleBufferOut: &sampleBuffer
    ) == noErr)
    let result = try #require(sampleBuffer)
    try #require(CMSampleBufferSetDataBufferFromAudioBufferList(
      result, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
      bufferList: buffer.audioBufferList
    ) == noErr)
    try #require(CMSampleBufferSetDataReady(result) == noErr)
    return result
  }

  /// Level of `frequency` in `samples` (Hann window), in dB relative to full scale.
  static func level(of frequency: Double, in samples: ArraySlice<Float>, rate: Double = 16_000) -> Double {
    var real = 0.0
    var imaginary = 0.0
    let count = Double(samples.count)
    for (index, sample) in samples.enumerated() {
      let window = 1 - cos(2 * .pi * Double(index) / count)
      let phase = 2 * .pi * frequency * Double(index) / rate
      real += Double(sample) * window * cos(phase)
      imaginary += Double(sample) * window * sin(phase)
    }
    return 20 * log10(max(1e-12, 2 * (real * real + imaginary * imaginary).squareRoot() / count))
  }

  static func savedSamples(_ filenames: [String], in directory: URL) throws -> [Float] {
    var samples: [Float] = []
    for name in filenames.sorted() {
      let file = try AVAudioFile(forReading: directory.appendingPathComponent(name))
      let buffer = try #require(AVAudioPCMBuffer(
        pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)
      ))
      try file.read(into: buffer)
      let channel = try #require(buffer.floatChannelData?.pointee)
      samples += UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
    }
    return samples
  }
}

/// A Core Audio tap whose buffers the test delivers itself.
final class ScriptedSystemTap: MeetingSystemAudioTapping {
  var samplesHandler: HWSystemAudioTapSamplesHandler?
  var interruptionHandler: ((Error) -> Void)?
  func start(processIDs: [NSNumber]) async throws {}
  func stop() async {}

  /// Delivers `samples` in buffers sized by `sizes`, stamped from `hostTime` on. `loss` is what
  /// the tap dropped just before them.
  func emit(
    _ samples: [Float],
    rate: Double,
    hostTime: Double,
    sizes: [Int] = [512],
    after loss: HWSystemTapLoss = HWSystemTapLoss()
  ) {
    var delivered = 0
    for slice in MeetingTestAudio.split(samples, sizes: sizes) {
      let data = slice.withUnsafeBufferPointer { Data(buffer: $0) }
      samplesHandler?(
        data, rate, hostTime + Double(delivered) / rate,
        delivered == 0 ? loss : HWSystemTapLoss()
      )
      delivered += slice.count
    }
  }
}

/// A capture service writing to its own temporary folder, with its live chunks and errors.
final class MeetingCaptureRig {
  let service: MeetingCaptureService
  let tap = ScriptedSystemTap()
  let directory: URL
  private(set) var chunks: [MeetingAudioChunk] = []
  private(set) var errors: [Error] = []

  init(timelineOffset: TimeInterval = 0) throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "MeetingCaptureRig-\(UUID().uuidString)", isDirectory: true
    )
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    service = MeetingCaptureService(
      systemTap: tap, systemTapRetryDelays: [], streamRetryDelays: [0],
      microphoneStallTimeout: 86_400, streamRetrySleep: { _ in }
    )
    prepare(timelineOffset: timelineOffset)
  }

  deinit { try? FileManager.default.removeItem(at: directory) }

  func prepare(timelineOffset: TimeInterval = 0, segmentIndexes: [MeetingAudioSource: Int] = [:]) {
    chunks = []
    errors = []
    service.prepareRecording(
      directory: directory,
      initialSegmentIndexes: segmentIndexes,
      timelineOffset: timelineOffset,
      onChunk: { [weak self] in self?.chunks.append($0) },
      onError: { [weak self] in self?.errors.append($0) }
    )
  }

  func startTap() async throws { try await service.startSystemTap(processIDs: [], scope: nil) }

  func chunks(of source: MeetingAudioSource) -> [MeetingAudioChunk] {
    chunks.filter { $0.source == source }
  }

  func saved(_ files: [String], _ source: MeetingAudioSource) throws -> [Float] {
    try MeetingTestAudio.savedSamples(
      files.filter { $0.hasPrefix(source.filenamePrefix) }, in: directory
    )
  }

  /// Delivers mono audio as ScreenCaptureKit would: one buffer per 480 frames.
  func deliver(
    _ samples: [Float],
    rate: Double,
    at time: Double,
    source: MeetingAudioSource,
    channels: UInt32 = 1
  ) throws {
    let format = try MeetingTestAudio.format(rate: rate, channels: channels, interleaved: false)
    var delivered = 0
    for slice in MeetingTestAudio.split(samples, sizes: [480]) {
      let buffer = try MeetingTestAudio.sampleBuffer(
        Array(repeating: Array(slice), count: Int(channels)),
        format: format,
        time: CMTime(seconds: time + Double(delivered) / rate, preferredTimescale: 1_000_000_000)
      )
      service.handle(buffer, source: source)
      delivered += slice.count
    }
  }
}
