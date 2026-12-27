import AppKit
import Foundation

/// Everything a Command session does to the world outside it. The live one is built by
/// `DictationViewModel`; tests script it.
struct CommandModeServices {
  /// The app and window in front now.
  var target: () -> ContextTarget?
  /// Read off the main thread: the app may be slow to answer.
  var place: @Sendable (pid_t) -> CommandPlace
  /// Asks an app that tells nothing through Accessibility to turn it on.
  var askToExpose: @Sendable (ContextTarget) -> CommandExposure.Answer
  /// Whether something is selected in an app that does not tell of its selection, found out with
  /// its Copy menu item.
  var probeSelection: @Sendable (ContextTarget) -> SelectionCopyFallback.Answer
  /// The selected text, copied when the app does not tell it otherwise.
  var selectedText: @Sendable (ContextTarget) -> String?
  var fieldText: @Sendable (ContextTarget) -> ActiveTextFieldContext?
  /// The text of one field, whether or not it still has the focus.
  var text: @Sendable (_ field: any ContextAXElement, _ target: ContextTarget)
    -> ActiveTextFieldContext?
  /// Keeps typed keys from every app until they are handed over. Ends by itself soon after.
  var holdKeys: () -> CommandKeysHeld
  /// The text around the field, within the limits of `CommandWindowTextReader`.
  var windowText: @Sendable (ContextTarget) -> CommandWindowTextReader.Report
  /// Reads the open chat of a messaging app the user has connected; nil for every other app.
  var messages: (ContextTarget) -> CommandBeeperReader?
  /// Searches the user's notes; nil when there are none or the user turned that off.
  var notes: () -> CommandNotesReader?
  /// Searches the web for these words. They are all that leaves the Mac for it.
  var lookUp: @Sendable (
    _ words: String, _ settings: CommandLLMSettings
  ) async throws -> CommandLookupOutcome
  /// Opens a page in the default browser.
  var openPage: (URL) -> Void
  var write: @Sendable (
    _ messages: [CommandPrompt.Message], _ settings: CommandLLMSettings,
    _ onText: @escaping @Sendable (String) -> Void
  ) async throws -> String
  /// Does what an insertion can do ahead of it, so that less time is left between the last look
  /// at the place and the paste.
  var prepareInsertion: @Sendable (ContextTarget) async -> Void
  /// Forgets that again when there is no insertion.
  var discardInsertion: @Sendable () async -> Void
  /// Nil when the paste could not start because something else is being recorded or pasted.
  var insert: @Sendable (_ text: String, _ target: pid_t?) async -> DictationPasteMethod?
  var save: (CommandHistoryRecord) -> Task<Void, Never>?
  /// Deletes a recording that no entry in History will keep.
  var discard: (URL) -> Void
  var copy: (String) -> Void
  var writerSettings: () -> CommandLLMSettings
  var preferences: () -> CommandPreferences
  /// What Command Mode remembers. Without it a session has no memory.
  var memory: CommandMemoryUse?
  /// The sessions kept with History. Without it nothing is kept or listed.
  var sessions: CommandSessionArchive?
}

/// The user's settings that a session reads.
struct CommandPreferences: Equatable {
  var customRules: String?
  var vocabulary = ""
  var spellingRules = ""
  var readsFieldText = true
  /// Whether what is on the screen may be read at all.
  var readsScreen = true
  var looksUpFacts = true
  /// Bundle IDs of apps that nothing but the selection is read from.
  var excludedApps: [String] = []
  /// For English text: American on a Mac set to the United States, British on any other.
  var usesAmericanSpelling = false

  func excludes(_ bundleID: String?) -> Bool {
    guard let bundleID else { return false }
    return excludedApps.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
  }
}

/// What History keeps of a session.
struct CommandHistoryRecord {
  var recording: URL?
  var target: ContextTarget?
  var transcript: String
  /// The text pasted, or the draft as it was when the panel was closed.
  var output: String
  var selectedText: String?
  var fieldText: String?
  var screenTerms: String?
  var messages: [CommandPrompt.Message] = []
  var transcriptionModel: String?
  var writerModel: String?
  var transcriptionSeconds: Double?
  var writerSeconds: Double?
  var captureOutcome: HistoryCaptureOutcome?
  /// All its drafts, kept for as long as the entry.
  var session: CommandStoredSession?
}

/// The window a session is shown in.
@MainActor
protocol CommandPanelPresenting: AnyObject {
  /// In front of other windows, without the keyboard.
  func show()
  /// Gives the panel the keyboard; the app behind it stays active.
  func takeKeyboard()
  /// Gives the keyboard back and stays on screen.
  func releaseKeyboard()
  func hide()
}
