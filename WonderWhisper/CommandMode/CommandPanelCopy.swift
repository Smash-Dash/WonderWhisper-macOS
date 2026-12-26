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
  static let useAsInstruction = "Use as an instruction"

  // Notices
  static let writerFailed = "Couldn’t write a draft. Try again."
  static let stopped = "Stopped. Try again when you’re ready."
  static func transcriptionFailed(isInHistory: Bool) -> String {
    isInHistory
      ? "Couldn’t transcribe that. Try again from History."
      : "Couldn’t transcribe that. Please speak again."
  }
  static let noSpeech = "Couldn’t hear any words. Please speak again."
  static let lookup = "This detail is missing. Fill it in before you paste."
  static let unconfirmed = "Couldn’t confirm the paste. Check before pasting again."
  static let busy = "Wait for the recording to finish, then paste."
  static let notTrusted =
    "Allow WonderWhisper under Accessibility in System Settings, then paste again."
  static let notSent = "Couldn’t paste. Try again."
  static let choosePlace = "Click where you want the text, then choose Paste here."

  static func mismatch(_ mismatch: CommandPlaceMismatch) -> String {
    switch mismatch {
    case .appClosed: return "That app is closed"
    case .otherApp: return "A different app is open"
    case .otherWindow: return "A different window is open"
    case .otherTitle: return "A different page or message is open"
    case .otherField: return "The typing area changed"
    case .selectionChanged: return "The selected text changed"
    case .secureField: return "Can’t paste into a password box"
    case .unknownPlace: return "Can’t tell where the text would go"
    case .alreadyPasted: return "This was pasted already"
    case .pasteAttempted: return "A paste was already attempted"
    }
  }
}
