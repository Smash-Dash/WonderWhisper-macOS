import Foundation
import Accelerate
import AVFAudio
import CoreMedia
import FluidAudio

/// One ScreenCaptureKit audio buffer as mono Float32 at its own rate.
struct MeetingNativeAudio {
  let samples: [Float]
  let sampleRate: Double
  /// The format differs from the previous buffer's, so the source changed underneath.
  let isNewFormat: Bool
}

/// Reads ScreenCaptureKit audio, whose channel count, sample format and rate follow the device.
/// Mono and stereo go through FluidAudio at the native rate. More channels are first laid out
/// as separate Float32 channels, whatever their layout, and then averaged.
/// Not thread-safe: each source uses its own on its capture queue.
final class MeetingNativeAudioInput {
  private var format: AVAudioFormat?
  private var monoConverter: AudioConverter?
  private var planarConverter: AVAudioConverter?

  func read(_ sampleBuffer: CMSampleBuffer) throws -> MeetingNativeAudio {
    let buffer = try Self.pcmBuffer(from: sampleBuffer)
    let isNewFormat = format.map { $0 != buffer.format } ?? false
    if format != buffer.format {
      format = buffer.format
      monoConverter = AudioConverter(sampleRate: buffer.format.sampleRate)
      planarConverter = nil
    }
    return MeetingNativeAudio(
      samples: try mono(buffer),
      sampleRate: buffer.format.sampleRate,
      isNewFormat: isNewFormat
    )
  }

  func reset() {
    format = nil
    monoConverter = nil
    planarConverter = nil
  }

  private func mono(_ buffer: AVAudioPCMBuffer) throws -> [Float] {
    guard buffer.frameLength > 0 else { return [] }
    guard buffer.format.channelCount > 2 else {
      return try monoConverter?.resampleBuffer(buffer) ?? []
    }
    let planar = try planarFloat(buffer)
    guard let channels = planar.floatChannelData else {
      throw AudioConverterError.failedToCreateBuffer
    }
    let frames = Int(planar.frameLength)
    let channelCount = Int(planar.format.channelCount)
    return [Float](unsafeUninitializedCapacity: frames) { mixed, initializedCount in
      guard let output = mixed.baseAddress else { return }
      let length = vDSP_Length(frames)
      vDSP_vclr(output, 1, length)
      for channel in 0..<channelCount {
        vDSP_vadd(output, 1, channels[channel], 1, output, 1, length)
      }
      var divisor = Float(channelCount)
      vDSP_vsdiv(output, 1, &divisor, output, 1, length)
      initializedCount = frames
    }
  }

  private func planarFloat(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
    let format = buffer.format
    if format.commonFormat == .pcmFormatFloat32, !format.isInterleaved { return buffer }
    if planarConverter == nil, let layout = format.channelLayout {
      planarConverter = AVAudioConverter(from: format, to: AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: format.sampleRate,
        interleaved: false,
        channelLayout: layout
      ))
    }
    guard let planarConverter else { throw AudioConverterError.failedToCreateConverter }
    guard let planar = AVAudioPCMBuffer(
      pcmFormat: planarConverter.outputFormat, frameCapacity: buffer.frameLength
    ) else {
      throw AudioConverterError.failedToCreateBuffer
    }
    try planarConverter.convert(to: planar, from: buffer)
    return planar
  }

  private static func pcmBuffer(from sampleBuffer: CMSampleBuffer) throws -> AVAudioPCMBuffer {
    guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
          let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description) else {
      throw AudioConverterError.sampleBufferFormatMissing
    }
    // AVAudioFormat has no default layout above two channels and refuses the description. The
    // channels are averaged, so which speaker each one belongs to does not matter.
    let channelCount = stream.pointee.mChannelsPerFrame
    let layout = channelCount > 2
      ? AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channelCount)
      : nil
    guard let format = AVAudioFormat(streamDescription: stream, channelLayout: layout) else {
      throw AudioConverterError.failedToCreateSourceFormat
    }
    let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
      throw AudioConverterError.failedToCreateBuffer
    }
    buffer.frameLength = frames
    guard frames > 0 else { return buffer }
    let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
      sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList
    )
    guard status == noErr else { throw AudioConverterError.sampleBufferCopyFailed(status) }
    return buffer
  }
}
