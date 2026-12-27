import Foundation

/// Every line of text the Memory page shows, in one place. Dates and lists are written in British
/// English, like the sentences they stand in.
enum CommandMemoryCopy {
  typealias Record = CommandMemory.Record

  // Header
  static let title = "Memory"
  static let subtitle = "Your writing preferences are stored on this Mac. "
    + "Command Mode uses the ones that fit your request."
  static let learn = "Learn from my changes"
  static let learningOn = "After you paste, Command Mode sends only the changes you asked "
    + "for or typed to your model to learn your preferences. Turn this off to stop sending them."
  static let learningOff = "Learning is off. Your changes aren’t sent for learning. "
    + "Command Mode still uses your memories."
  static let learningTopic = "learning"
  static let learningInfo = "Command Mode sends only the changes you asked for or typed. It "
    + "leaves out the rest of the draft, your first dictation and anything read from your screen."
    + "\n\nExamples are kept on this Mac. When a memory fits your request, Command Mode sends "
    + "the memory to your model."

  // Actions
  static let add = "Add"
  static let addHelp = "Add a memory"
  static let continueAdding = "Continue Adding"
  static let continueHelp = "Go back to the memory you were adding"
  static let pageMenu = "More memory options"
  static let export = "Export as Markdown…"
  static let deleteEverythingMenu = "Delete Everything…"
  static let edit = "Edit"
  static let useEverywhere = "Use Everywhere"
  static func onlyIn(_ app: String) -> String { "Only in \(app)" }
  static let onlyInAnother = "Only in Another App…"
  static let noOtherApps = "Open another app to see it here"
  static let delete = "Delete"
  static let deleteMenu = "Delete…"
  static let pin = "Pin"
  static let unpin = "Unpin"
  static let useNow = "Use now"
  static let useAgain = "Use again"
  static func useHint(hasExamples: Bool) -> String {
    "Saves this as your instruction" + (hasExamples ? " and removes its examples." : ".")
  }
  static let save = "Save"
  static let cancel = "Cancel"
  static let replace = "Replace"
  static let undo = "Undo"
  static let show = "Show"
  static let tryAgain = "Try Again"
  static let showInFinder = "Show in Finder"
  static let ok = "OK"
  static let dismiss = "Dismiss"

  // Groups
  static let everywhere = "Everywhere"
  static let stillLearning = "Still learning"

  // Empty
  static let emptyTitle = "Nothing here yet"
  static func emptyMessage(learns: Bool) -> String {
    learns
      ? "Say “Always sign off with Thanks” during a command, or let Command Mode learn from "
        + "changes you make across several days."
      : "Say “Always sign off with Thanks” during a command, or add a memory yourself."
  }

  // Add
  static let statement = "Memory"
  static let statementPrompt = "Always sign off with Thanks"
  static let kind = "Type"
  static let topic = "Topic"
  static let topicPrompt = "Optional, such as sign-off"
  static let topicInfo = "A new memory replaces one with the same type and topic only if both are "
    + "for the same app or both are set to Everywhere."
  static let knownTopics = "Existing topics"
  static let place = "Use"
  static let alreadyHere = "You already have this memory."
  static func editUsesAgain(in app: String) -> String {
    "Saving will turn this memory back on in \(app)."
  }
  static let tooLong = "This is too long. Please shorten it."
  static let topicTooLong = "The topic is too long. Please shorten it."
  static func replaces(_ count: Int) -> String {
    count == 1 ? "This replaces:" : "This replaces \(count) memories:"
  }

  static let makesRoom = "Memory is full. This will be deleted to make room:"
  static let alsoChanges = "This also changes:"
  static func detail(of effect: CommandMemory.SideEffect, appName: (String) -> String) -> String? {
    switch effect.kind {
    case .replaced, .makesRoom: return nil
    case .usedEverywhere:
      guard case .app(let id) = effect.record.scope else { return nil }
      return "Will be used everywhere, not only in \(appName(id))"
    case .usedAgain(let id): return "Will be used in \(appName(id)) again"
    }
  }

  // Edit
  static let finishEdit = "Save or cancel your change first."
  static let changedMeanwhile = "This memory changed while you were editing. It’s now:"
  static func place(of record: Record, appName: (String) -> String) -> String {
    if case .app(let id) = record.scope { return onlyIn(appName(id)) }
    return record.exceptedApp.map { exceptIn(appName($0)) } ?? everywhere
  }
  private static func exceptIn(_ app: String) -> String { "Everywhere except \(app)" }

  static func name(of kind: CommandMemory.Kind) -> String {
    switch kind {
    case .style: return "Style"
    case .format: return "Format"
    case .spelling: return "Spelling"
    case .vocabulary: return "Vocabulary"
    case .appHabit: return "App habit"
    }
  }

  // Confirmations
  static let deleteTitle = "Delete this memory?"
  static func deleteMessage(_ statement: String, keepsDamagedFile: Bool) -> String {
    "This deletes \(quoted(short(statement))) and its examples. Command Mode won’t learn the same "
      + "wording again for this type of memory. You can still add it yourself. You can’t undo this."
      + (keepsDamagedFile
        ? "\n\nCommand Mode also kept a damaged memory file, and this text may still be in it. "
          + "Delete Everything removes that file too."
        : "")
  }
  static let deleteEverythingTitle = "Delete everything Command Mode remembers?"
  static func deleteEverythingMessage(keepsDamagedFile: Bool) -> String {
    "This deletes all memories and their examples. "
      + (keepsDamagedFile ? "It also deletes the damaged memory file that was kept. " : "")
      + "Command Mode can learn previously deleted preferences again. Your History stays. "
      + "You can’t undo this."
  }
  static let deleteEverything = "Delete Everything"

  // Notices
  static let added = "Added."
  static let changed = "Changed."
  static func usedAsIs(hadExamples: Bool) -> String {
    "Saved as your instruction." + (hadExamples ? " Examples removed." : "")
  }
  static let deleted = "Deleted. Different wording can still be learnt."
  static let deletedEverything = "All memories deleted."
  static let undone = "Undone."
  static let cannotUndo = "You can no longer undo this."
  static let exported = "Exported."
  static let exportFailed = "Couldn’t save the file. Try another folder."
  static let nothingChanged = "No changes were needed."
  static let invalid = "Couldn’t save this text. Shorten it, then try again."
  static let full = "Memory is full. Delete a memory you don’t need, then try again."
  static let missing = "This memory is no longer here."
  static let saveFailed = "Couldn’t save that. Check that your Mac has free space and that "
    + "WonderWhisper can write to its folder, then try again."
  static let changedElsewhere = "Your memories changed elsewhere. Check the list and try again."
  static func occupied(by statement: String?, in place: String?) -> String {
    let what = statement.map { quoted(short($0)) } ?? "Another memory"
    return "\(what) already covers this topic \(place.map { "in \($0)" } ?? "everywhere"). "
      + "Change or delete it first."
  }

  // Store status
  static let setAside = "Command Mode couldn’t read your saved memories. "
    + "It kept the original file and can save new memories."
  static let unavailable = "Couldn’t open your memories, so Command Mode isn’t using them. "
    + "Nothing was deleted. A newer version of WonderWhisper may have saved them."
  static let stale = "Your memories changed elsewhere. Reloading them now."
  static let eraseFailed = "Couldn’t delete everything. Some memories may still be on this Mac. "
    + "Command Mode isn’t using them."

  // Rows
  /// Read by VoiceOver before the muted line.
  static let pinnedPrefix = "Pinned. "
  static let showsDetails = "Shows memory details"
  static let hidesDetails = "Hides the details"
  static let noExamples = "No examples are kept for this memory."
  static func more(_ statement: String) -> String {
    "More options for \(quoted(short(statement)))"
  }
  static func earlier(_ count: Int) -> String {
    count == 1 ? "and 1 earlier example" : "and \(count) earlier examples"
  }

  /// The one muted line under a memory: whether it is in use, where it came from, last use.
  static func subtitle(
    _ record: Record, status: Record.Status, now: Date, calendar: Calendar,
    appName: (String) -> String
  ) -> String {
    switch status {
    case .candidate:
      let count = record.evidence.count
      let drafts = count == 1 ? "draft" : "drafts"
      return "Seen in \(count) pasted \(drafts)\(apps(of: record, appName))"
    case .suspended:
      if case .app(let id) = record.scope {
        return "Not in use. You asked for something different in \(appName(id))."
      }
      return "Not in use. You asked for something different in two apps."
    case .dormant:
      return "Not used for at least 90 days"
    case .active:
      var parts: [String] = []
      if let app = record.exceptedApp { parts.append(exceptIn(appName(app))) }
      let source = source(of: record, now: now, calendar: calendar, appName: appName)
      parts.append(parts.isEmpty ? source : source.prefix(1).lowercased() + source.dropFirst())
      if let used = record.lastUsed {
        parts.append("used " + day(used, now: now, calendar: calendar))
      }
      return parts.joined(separator: " · ")
    }
  }

  private static func source(
    of record: Record, now: Date, calendar: Calendar, appName: (String) -> String
  ) -> String {
    if record.origin == .said {
      // Only an edit or a change of scope sets the activation date of a spoken row.
      return record.activated.map { "You changed this \(day($0, now: now, calendar: calendar))" }
        ?? "You asked for this \(day(record.created, now: now, calendar: calendar))"
    }
    if record.scope == .everywhere { return "Learnt" + apps(of: record, appName) }
    let count = record.evidence.count
    return "Learnt from \(count) \(count == 1 ? "draft" : "drafts")\(apps(of: record, appName))"
  }

  /// " in Mail and Notes", in the order the apps were first seen.
  private static func apps(of record: Record, _ appName: (String) -> String) -> String {
    var seen = Set<String>()
    let names = record.evidence.map(\.bundleID).filter { seen.insert($0).inserted }.map(appName)
    guard let last = names.last else { return "" }
    guard names.count > 1 else { return " in " + last }
    return " in " + names.dropLast().joined(separator: ", ") + " and " + last
  }

  /// "today", "yesterday", "on 14 December", with the year when it is not this one.
  static func day(_ date: Date, now: Date, calendar: Calendar) -> String {
    if calendar.isDate(date, inSameDayAs: now) { return "today" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
       calendar.isDate(date, inSameDayAs: yesterday) { return "yesterday" }
    return "on " + longDate(date, now: now, calendar: calendar)
  }

  private static func longDate(_ date: Date, now: Date, calendar: Calendar) -> String {
    let style = style(calendar).day().month(.wide)
    return calendar.isDate(date, equalTo: now, toGranularity: .year)
      ? date.formatted(style) : date.formatted(style.year())
  }

  /// "12 Dec" beside an example.
  static func shortDate(_ date: Date, calendar: Calendar) -> String {
    date.formatted(style(calendar).day().month(.abbreviated))
  }

  private static func style(_ calendar: Calendar) -> Date.FormatStyle {
    Date.FormatStyle(
      locale: Locale(identifier: "en_GB"), calendar: calendar, timeZone: calendar.timeZone
    )
  }

  /// When a memory that is not in use goes, for the open row.
  static func removal(_ date: Date, now: Date, calendar: Calendar) -> String {
    "This may be deleted from \(longDate(date, now: now, calendar: calendar)) "
      + "unless you use or pin it."
  }

  /// "Style · sign-off". A memory added without a topic has its own text there, which says nothing.
  static func facts(_ preference: CommandMemory.Preference) -> String {
    let own = CommandMemory.Preference(
      preference.kind, topic: ownTopic(for: preference.statement), statement: preference.statement
    )
    return own.sameTopic(as: preference)
      ? name(of: preference.kind) : "\(name(of: preference.kind)) · \(preference.topic)"
  }

  /// The topic of a memory added without one: its own text, cut to the store's limit.
  static func ownTopic(for statement: String) -> String {
    var topic = statement.lowercased().precomposedStringWithCanonicalMapping
    while topic.utf8.count > 96 { topic.removeLast() }
    return topic
  }

  /// In double quotes, with those inside the text as single ones.
  static func quoted(_ text: String) -> String {
    let inner = text.replacingOccurrences(of: "“", with: "‘")
      .replacingOccurrences(of: "”", with: "’")
    return "“\(inner)”"
  }

  static func short(_ text: String) -> String {
    let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
    return line.count <= 80 ? line : line.prefix(79).trimmingCharacters(in: .whitespaces) + "…"
  }
}
