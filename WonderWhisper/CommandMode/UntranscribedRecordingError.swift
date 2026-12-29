import Foundation

/// A Command or Beeper recording that could not be transcribed.
struct UntranscribedRecordingError: Error {
  /// The History entry it was given; nil without a History. The entry can still fail to save:
  /// `HistoryStore.hasRecording(ofSaved:)` knows.
  let historyEntry: UUID?
  let reason: String

  /// What Beeper says about it.
  func beeperStatus(isInHistory: Bool) -> String {
    "Beeper message not sent. \(reason)"
      + (isInHistory ? " Use Reprocess in History to try again." : "")
  }
}
