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
  static let learningOn = "After you paste, only the changes you made go to your Command Mode "
    + "model, which looks for preferences. Turn this off to stop that."
  static let learningOff = "Learning is off, so nothing is sent after a paste. "
    + "Command Mode still uses your memories."
  static let learningTopic = "learning"
  static let learningInfo = "The request holds the changes you asked for or typed. It doesn’t hold "
    + "the rest of the draft, what you first dictated or anything read from your screen.\n\n"
    + "Each memory keeps the words it was learnt from, on this Mac. When a memory fits what "
    + "you’re writing, it’s sent with your request."

  // Actions
  static let add = "Add"
  static let addHelp = "Add a memory"
  static let pageMenu = "More for Memory"
  static let export = "Export as Markdown…"
  static let deleteEverythingMenu = "Delete Everything…"
  static let edit = "Edit"
  static let useEverywhere = "Use Everywhere"
  static func onlyIn(_ app: String) -> String { "Only in \(app)" }
  static let onlyInAnother = "Only in Another App"
  static let noOtherApps = "Open the app first"
  static let delete = "Delete"
  static let deleteMenu = "Delete…"
  static let pin = "Pin"
  static let unpin = "Unpin"
  static let useNow = "Use now"
  static let useAgain = "Use again"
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
  static let topicInfo = "A new memory replaces one with the same type and topic in the same place."
  static let knownTopics = "Topics you have"
  static let place = "Use"
  static let alreadyHere = "You already have this memory."
  static func editUsesAgain(in app: String) -> String { "Saving also uses this in \(app) again." }
  static let tooLong = "This is too long. Please shorten it."
  static let topicTooLong = "The topic is too long. Please shorten it."
  static func replaces(_ count: Int) -> String {
    count == 1 ? "This replaces:" : "This replaces \(count) memories:"
  }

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
  static func deleteMessage(_ statement: String) -> String {
    "This deletes \(quoted(short(statement))) and its examples. Command Mode won’t learn it again. "
      + "You can still add it yourself. You can’t undo this."
  }
  static let deleteEverythingTitle = "Delete everything Command Mode remembers?"
  static let deleteEverythingMessage = "This deletes all memories and the examples they were "
    + "learnt from. Your History stays. You can’t undo this."
  static let deleteEverything = "Delete Everything"

  // Notices
  static let added = "Added."
  static let changed = "Changed."
  static let inUse = "Command Mode uses this now."
  static let deleted = "Deleted. Command Mode won’t learn it again."
  static let deletedEverything = "Everything is deleted."
  static let undone = "Undone."
  static let cannotUndo = "This can’t be undone any more."
  static let exported = "Exported."
  static let exportFailed = "Couldn’t save the file. Try another folder."
  static let nothingChanged = "Nothing changed. This was up to date."
  static let invalid = "Couldn’t save this text. Shorten it, then try again."
  static let full = "Memory is full. Delete a memory you don’t need, then try again."
  static let missing = "This memory is no longer here."
  static let saveFailed = "Couldn’t save that. Check that your Mac has free space, then try again."
  static let changedElsewhere = "Memory was changed somewhere else, so this wasn’t saved. "
    + "Check the list, then try again."
  static func occupied(by statement: String?, in place: String?) -> String {
    let what = statement.map { quoted(short($0)) } ?? "Another memory"
    return "\(what) already covers this \(place.map { "in \($0)" } ?? "everywhere"). "
      + "Change or delete it first."
  }

  // Store status
  static let setAside = "Your saved memories were damaged and couldn’t be read. "
    + "They were set aside, and new ones are saved as usual."
  static let unavailable = "Couldn’t open your memories, so Command Mode isn’t using them. "
    + "Nothing was deleted. A newer version of WonderWhisper may have saved them."
  static let stale = "Memory was changed somewhere else. Reading it again."
  static let eraseFailed = "Couldn’t delete everything. Some memories may still be on this Mac. "
    + "Command Mode isn’t using them."

  // Rows
  /// Read by VoiceOver before the muted line.
  static let pinnedPrefix = "Pinned. "
  static let showsDetails = "Shows what this was learnt from"
  static let hidesDetails = "Hides the details"
  static let noExamples = "No examples are kept for this memory."
  static func more(_ statement: String) -> String { "More for \(short(statement))" }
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
        return "Not in use: you later asked for something else in \(appName(id))"
      }
      return "Not in use: you later asked for something else in two apps"
    case .dormant:
      return "Not in use: unused for 90 days"
    case .active:
      var parts: [String] = []
      if let app = record.exceptedApp { parts.append("Everywhere except \(appName(app))") }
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
    "This will be deleted after \(longDate(date, now: now, calendar: calendar)) "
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
    let inner = text.replacingOccurrences(of: "“", with: "‘").replacingOccurrences(of: "”", with: "’")
    return "“\(inner)”"
  }

  static func short(_ text: String) -> String {
    let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
    return line.count <= 80 ? line : line.prefix(79).trimmingCharacters(in: .whitespaces) + "…"
  }
}
