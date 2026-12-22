import Foundation
import AVFoundation
import CoreMedia
import FluidAudio
import Testing
@testable import WonderWhisper

struct MeetingNativeAudioInputTests {
  private static let time = CMTime(value: 1, timescale: 1)

  /// Three or more channels must be averaged whether they arrive interleaved or one after the
  /// other: reading interleaved audio as separate channels would mix neighbouring frames.
  @Test(arguments: [3, 4, 6, 8] as [UInt32], [true, false])
  func multichannelAudioIsAveragedFrameByFrame(channels: UInt32, interleaved: Bool) throws {
    for commonFormat in [AVAudioCommonFormat.pcmFormatFloat32, .pcmFormatInt16] {
      let format = try MeetingTestAudio.format(
        commonFormat, rate: 48_000, channels: channels, interleaved: interleaved
      )
      let audio: [[Float]] = (0..<Int(channels)).map { channel in
        (0..<480).map { Float($0) / 1_000 + Float(channel) / 100 }
      }
      let result = try MeetingNativeAudioInput().read(
        try MeetingTestAudio.sampleBuffer(audio, format: format, time: Self.time)
      )
      #expect(result.sampleRate == 48_000)
      #expect(result.samples.count == 480)
      let offset = Float(channels - 1) / 200
      for (index, sample) in result.samples.enumerated() {
        #expect(abs(sample - Float(index) / 1_000 - offset) < 1e-4)
      }
    }
  }

  /// Mono and stereo still go through FluidAudio at the native rate, so they sound the same.
  @Test(arguments: [1, 2] as [UInt32], [true, false])
  func monoAndStereoMatchFluidAudio(channels: UInt32, interleaved: Bool) throws {
    let format = try MeetingTestAudio.format(
      rate: 44_100, channels: channels, interleaved: interleaved
    )
    let audio = (0..<Int(channels)).map {
      MeetingTestAudio.tone(300 + Double($0) * 200, rate: 44_100, frames: 441)
    }
    let sampleBuffer = try MeetingTestAudio.sampleBuffer(audio, format: format, time: Self.time)
    let fluidAudio = AudioConverter(sampleRate: 44_100)
    let reference = try fluidAudio.resampleBuffer(
      try fluidAudio.extractAVAudioPCMBuffer(from: sampleBuffer)
    )
    let result = try MeetingNativeAudioInput().read(sampleBuffer)
    #expect(result.samples == reference)
    #expect(result.samples.count == 441)
  }

  @Test func aFormatChangeIsReportedOnce() throws {
    let input = MeetingNativeAudioInput()
    func read(channels: UInt32, rate: Double) throws -> MeetingNativeAudio {
      try input.read(try MeetingTestAudio.sampleBuffer(
        Array(repeating: [Float](repeating: 0.25, count: 100), count: Int(channels)),
        format: try MeetingTestAudio.format(rate: rate, channels: channels, interleaved: false),
        time: Self.time
      ))
    }
    #expect(try !read(channels: 1, rate: 48_000).isNewFormat)
    #expect(try !read(channels: 1, rate: 48_000).isNewFormat)
    #expect(try read(channels: 2, rate: 48_000).isNewFormat)
    #expect(try !read(channels: 2, rate: 48_000).isNewFormat)
    let switched = try read(channels: 4, rate: 16_000)
    #expect(switched.isNewFormat && switched.sampleRate == 16_000)
    #expect(switched.samples.allSatisfy { abs($0 - 0.25) < 1e-6 })
    input.reset()
    #expect(try !read(channels: 1, rate: 48_000).isNewFormat)
  }
}
