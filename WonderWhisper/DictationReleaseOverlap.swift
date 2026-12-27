import Foundation

/// Work done while the release tail is still recording: the transcript up to a moment of quiet
/// after the key was released, and the cleanup of it. It is a guess that the tail holds nothing
/// more, so it is used only once the finished recording proves that, and only for a request
/// whose text and settings come out the same.
struct DictationReleaseOverlap {
  struct Cleanup {
    let call: DictationCleanupCall
    /// The answer, and how long the request took.
    let task: Task<(answer: StreamedCleanup, seconds: TimeInterval), Never>
  }

  /// Waits for quiet, decodes and sends.
  let task: Task<Void, Never>
  var snapshot: DictationSegmentSession.Snapshot?
  /// Why there is no snapshot, once that is known.
  var missed: DictationOverlapTimings.Reason?
  var text: Task<String?, Never>?
  var cleanup: Cleanup?

  func cancel() {
    task.cancel()
    text?.cancel()
    cleanup?.task.cancel()
  }
}
