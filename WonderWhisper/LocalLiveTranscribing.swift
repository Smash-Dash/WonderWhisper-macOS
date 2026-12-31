import Foundation

/// An on-device engine that decodes a dictation while it is recorded, with a live preview, and can
/// also transcribe the finished recording when that yields nothing.
protocol LocalLiveTranscribing: TranscriptionProvider, Actor {
  /// Whether these settings stream and the model for them is downloaded; decoding then began.
  func beginLiveStream(settings: TranscriptionSettings) async -> Bool
  /// 16 kHz mono PCM16 from the recorder, in order.
  nonisolated func enqueuePCM16(_ data: Data)
  /// Final text after the recorder stopped; throws when the stream failed.
  func endLiveStream() async throws -> String
  /// Drops the stream and its text.
  func abortLiveStream() async
  /// The dictation is over, transcribing its recording included.
  func endLiveDictation() async
}
