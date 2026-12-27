import Foundation

/// Every line of text the Command panel shows, in one place.
enum CommandPanelCopy {
  static let listening = "Listening"
  static let transcribing = "Transcribing"

  // Drafts
  /// The selected text, before anything was written.
  static let selection = "Selected text"
  /// The same, as the step before Draft 1.
  static let original = "Original"
  static func draft(_ number: Int, of count: Int) -> String {
    count == 1 ? "Draft \(number)" : "Draft \(number) of \(count)"
  }
  /// Read out for the two controls beside the number, and shown when the pointer rests on them.
  static let previousDraft = "Previous draft"
  /// The first of them on Draft 1, when text was selected.
  static let showOriginal = "Show original"
  static let nextDraft = "Next draft"
  static let previousDraftHint = "Press Command and left bracket"
  static let nextDraftHint = "Press Command and right bracket"

  // Keys
  static let change = "Change"
  static let talk = "Talk"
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

  // Kept words
  static func kept(_ words: String) -> String { "Kept: “\(short(words))”" }
  /// Read out for the control that lets kept words change again.
  static func unlock(_ words: String) -> String { "Stop keeping “\(short(words))”" }

  // Notices
  static let writerFailed = "Couldn’t write a draft. Try again."
  static func keptWordsWouldChange(_ words: [String]) -> String {
    words.count == 1
      ? "Your draft hasn’t changed. That would have changed “\(short(words[0]))”."
      : "Your draft hasn’t changed. That would have changed kept words."
  }
  static let restWouldChange = "Your draft hasn’t changed. That would have changed other parts."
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

  /// On one line, and with its middle left out when it is long.
  private static func short(_ words: String) -> String {
    let line = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return line.count > 44 ? "\(line.prefix(28))…\(line.suffix(12))" : line
  }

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
