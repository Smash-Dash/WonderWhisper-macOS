import Foundation

/// A Command recording that could not be transcribed. Why is in the log.
struct UntranscribedRecordingError: Error {
  /// The History entry it was given; nil without a History. The entry can still fail to save:
  /// `HistoryStore.hasRecording(ofSaved:)` knows.
  let historyEntry: UUID?
}
