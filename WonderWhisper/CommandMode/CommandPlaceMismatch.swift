import Foundation

/// Why a draft was not pasted: what is no longer as it was when the session started.
enum CommandPlaceMismatch: String, Equatable, Sendable, CaseIterable {
  case appClosed
  case otherApp
  case otherWindow
  case otherTitle
  case otherField
  case selectionChanged
  /// A password or other protected field has the focus.
  case secureField
  /// The app does not say enough to know that this is the same place.
  case unknownPlace
  /// This session was pasted before and has been opened again.
  case alreadyPasted
  /// The same, but the paste before was never seen to arrive.
  case pasteAttempted
  /// It is from an earlier session, opened from the list.
  case earlierSession
}
