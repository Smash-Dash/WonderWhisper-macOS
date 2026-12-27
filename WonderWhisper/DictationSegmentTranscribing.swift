import Foundation

/// The text of one stretch of a recording.
struct DictationSegmentText: Equatable, Sendable {
  var text: String
  /// The engine ran out of output room before the end of the audio, so words may be missing.
  var isCapped = false
}

/// An on-device batch engine that can transcribe a recording piece by piece while the user is
/// still talking. The pieces never overlap and are never longer than
/// `DictationSegmenter.longestSegmentSeconds` plus a release tail. `transcribe(fileURL:)` stays the
/// engine's reference: every doubt about a piece ends there.
protocol DictationSegmentTranscribing: TranscriptionProvider {
  /// Whether recordings with these settings may be transcribed in pieces.
  nonisolated func transcribesSegments(settings: TranscriptionSettings) -> Bool
  /// 16 kHz mono samples to text.
  func transcribeSegment(
    _ samples: [Float], settings: TranscriptionSettings
  ) async throws -> DictationSegmentText
}
