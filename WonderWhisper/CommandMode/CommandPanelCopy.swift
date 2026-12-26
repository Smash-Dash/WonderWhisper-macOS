import Foundation

/// Every line of text the Command panel shows, in one place.
enum CommandPanelCopy {
  static let listening = "Listening"
  static let transcribing = "Transcribing"
  static let original = "Selected text"
  static func draft(_ number: Int) -> String { "Draft \(number)" }

  // Keys
  static let change = "Change"
  static let talk = "Talk"
  static let undo = "Undo"
  static let copy = "Copy"
  static let tryAgain = "Try again"
  static let cancel = "Cancel"
  static let stop = "Stop"
  static let close = "Close"
  static let paste = "Paste"
  static let pasteHere = "Paste here"
  static let pasteAsSpoken = "Paste as spoken"
  static let useAsText = "Use as text"
  static let useAsInstruction = "Use as instruction"

  // Notices
  static let writerFailed = "The model didn't answer. Your words are safe."
  static let stopped = "Stopped. Your words are safe."
  static let transcriptionFailed = "That couldn't be transcribed. The recording is in History."
  static let noSpeech = "No words were heard."
  static let lookup = "Not looked up. Fill the gap before you paste."
  static let unconfirmed = "Sent, but not confirmed. Check that it arrived."
  static let busy = "Wait for the recording to finish, then paste."
  static let notTrusted = "Allow Accessibility in System Settings, then paste."
  static let notSent = "Nothing was pasted."
  static let choosePlace = "Click where the text should go, then paste."

  static func mismatch(_ mismatch: CommandPlaceMismatch) -> String {
    switch mismatch {
    case .appClosed: return "That app is closed"
    case .otherApp: return "You moved to another app"
    case .otherWindow: return "You moved to another window"
    case .otherTitle: return "You moved to another page or message"
    case .otherField: return "You moved to another field"
    case .selectionChanged: return "The selected text changed"
    case .secureField: return "Password fields are never pasted into"
    case .unknownPlace: return "This app doesn't say where the text would go"
    case .alreadyPasted: return "This was pasted already"
    }
  }
}
