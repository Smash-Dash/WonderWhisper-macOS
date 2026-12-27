/// Snapshot the scope the person actually sees. A native alert can outlive a settings change.
struct RecordDeleteConfirmation: Equatable {
  enum Kind {
    case entry
    case meeting(String)
  }

  let title: String
  let message: String

  /// `hasCommandSession`: an earlier Command Mode session on this Mac goes with the entry.
  init(
    _ kind: Kind, recordsSyncEnabled: Bool, isImported: Bool, hasCommandSession: Bool = false
  ) {
    let session = hasCommandSession
      ? " This also deletes its Command Mode session with all drafts." : ""
    if recordsSyncEnabled {
      title = "Delete from all Macs?"
      let item = switch kind {
      case .entry: "this entry and its transcript"
      case .meeting(let name): "\(name) and its transcript"
      }
      let source = isImported ? "The original Mac" : "This Mac"
      message = "This deletes \(item) from all synced Macs. \(source) will move the recording to the Bin."
        + session
    } else {
      let localMessage: String
      switch kind {
      case .entry:
        title = "Delete this entry?"
        localMessage = "This removes its text, transcript, and locally stored audio."
      case .meeting(let name):
        title = "Delete meeting?"
        localMessage = "This removes \(name), its transcript, and its locally stored audio."
      }
      message = isImported ? "This removes only the copy on this Mac." : localMessage + session
    }
  }
}
