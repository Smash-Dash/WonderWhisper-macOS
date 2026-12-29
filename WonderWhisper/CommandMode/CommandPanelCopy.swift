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

  // Looking up a fact
  static let lookingUp = "Looking it up…"
  static let lookItUp = "Look it up"
  static let lookupOffered =
    "This detail is missing. Look it up or fill it in before you paste."
  /// What a click on the control would search for.
  static func lookupHelp(_ words: String) -> String { "Searches the web for “\(words)”" }
  /// The same beside a notice, when the draft has more than one gap.
  static func lookupWords(_ words: String, control: String) -> String {
    "“\(control)” searches the web for “\(words)”."
  }
  static let lookupNotFound =
    "Couldn’t find that information. Fill in the missing detail before you paste."
  static let lookupFailed =
    "Couldn’t search the web. Try again or fill in the missing detail."
  static func source(_ source: CommandSource) -> String {
    "Source: " + (source.title.map { "\(short($0)) · " } ?? "") + source.host
  }
  static let sources = "Sources:"
  /// Read out for a control that opens a page.
  static func openSource(_ host: String) -> String { "Open \(host) in your browser" }

  // What was read for the draft
  static func reference(_ kind: CommandReference.Kind) -> String {
    switch kind {
    case .windowText: return "Window text"
    case .messages: return "Messages"
    case .notes: return "Notes"
    case .earlierDraft: return "Earlier draft"
    }
  }
  /// Read out for the control that takes it out of the next request.
  static func removeReference(_ kind: CommandReference.Kind) -> String {
    switch kind {
    case .windowText: return "Stop using the window text"
    case .messages: return "Stop using the messages"
    case .notes: return "Stop using your notes"
    case .earlierDraft: return "Stop using the earlier draft"
    }
  }

  // Memory
  static func memories(_ count: Int) -> String { count == 1 ? "1 memory" : "\(count) memories" }
  static let showMemories = "Show the memories for this session"
  static let hideMemories = "Hide memories"
  static let stopMemories = "Stop using memories in this session"
  static func memory(_ notice: CommandMemoryUse.Notice) -> String {
    switch notice {
    case .saved(let statement, let app):
      let place = app.map { "for \($0)" } ?? "for use everywhere"
      return "Saved \(place): \(CommandMemoryCopy.quoted(CommandMemoryCopy.short(statement)))"
    case .undone: return "Removed from memory."
    case .cannotUndo: return CommandMemoryCopy.cannotUndo
    case .unclearApp:
      return "Couldn’t tell where to use this, so it wasn’t saved. Add it on the Memory page."
    case .notSaved: return "Couldn’t save that to memory. Try adding it on the Memory page."
    case .notUndone: return "Couldn’t undo that change. Check the Memory page."
    case .full: return CommandMemoryCopy.full
    case .unavailable: return "Couldn’t open your memories, so Command Mode isn’t using them."
    }
  }
  static let undoMemory = "Undo"

  // Earlier sessions
  static let recent = "Earlier sessions"
  static let noRecent = "No earlier sessions yet."
  static let recentGone = "Couldn’t open that session."
  static func drafts(_ count: Int) -> String {
    count == 0 ? "No drafts" : count == 1 ? "1 draft" : "\(count) drafts"
  }
  /// "10:42" today, then "Yesterday", then "12 Dec".
  static func time(_ date: Date, now: Date, calendar: Calendar) -> String {
    if calendar.isDate(date, inSameDayAs: now) {
      return date.formatted(Date.FormatStyle(
        locale: Locale(identifier: "en_GB"), calendar: calendar, timeZone: calendar.timeZone
      ).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
       calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
    return CommandMemoryCopy.shortDate(date, calendar: calendar)
  }

  // Settings
  static let lookupSetting = "Look up information on the web"
  static let lookupSettingDetail = "Searches start automatically only if you’ve just asked for "
    + "a fact and said all the main words in the brackets. Otherwise, choose “Look it up” to send "
    + "the search words shown in brackets."
  static let lookupSettingInfo =
    "Searches go through OpenRouter and Exa. They may keep a record of your searches."
  static let screenContextDetail = "Text around the cursor and key terms from the active window."
  static let screenContextInfo = "Command Mode reads the active window on this Mac. It sends "
    + "nearby text, such as the conversation you’re replying to, and key terms to the model."
  static let excludedApps = "Excluded apps"
  static let excludedAppsDetail = "In these apps, Command Mode reads only the text you select."
  static let addApp = "Add App…"
  static let excludeApp = "Exclude"
  static func includeApp(_ name: String) -> String { "Remove \(name) from excluded apps" }

  // Notices
  static let writerFailed = "Couldn’t write a draft. Try again."
  static let writerBusy = "The model is busy. Try again in a moment."
  static func keptWordsWouldChange(_ words: [String]) -> String {
    words.count == 1
      ? "Your draft hasn’t changed. That would have changed “\(short(words[0]))”."
      : "Your draft hasn’t changed. That would have changed kept words."
  }
  static let nothingChanged = "Your draft hasn’t changed. Try saying it another way."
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
    case .earlierSession: return "This is from an earlier session"
    }
  }
}
