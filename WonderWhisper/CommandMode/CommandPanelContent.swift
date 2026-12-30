import Foundation

/// Something the user can do in the Command panel, by key or by click.
enum CommandPanelAction: String, CaseIterable, Sendable {
  case paste
  case escape
  /// Shows the draft before the one on screen.
  case undo
  /// Shows the draft after it.
  case redo
  case copy
  case retry
  case flipReading
  /// Opens and closes the list of earlier sessions.
  case recent
  /// Opens and closes the list of the memories in use.
  case memories
  /// Takes the memories out of the next request.
  case stopMemories
  /// Takes back what was just saved to memory.
  case undoMemory

  /// Identifies the control, for VoiceOver and the off-screen click tests.
  var controlID: String { "command.panel.\(rawValue)" }
}

/// Everything the Command panel shows for one state of a session.
struct CommandPanelContent: Equatable {
  enum Text: Equatable {
    /// The words as spoken.
    case spoken(String)
    /// A draft still being written; `line` is dimmed, or its end when that is nil.
    case arriving(String, line: Int? = nil)
    /// `changed` are the lines that differ from the version before, `kept` the locked words.
    case draft(String, changed: Set<Int>, kept: [NSRange] = [], isEditable: Bool)
  }

  struct Notice: Equatable {
    enum Tone: Equatable { case attention, failure }
    var title: String
    var detail: String?
    var tone: Tone
  }

  /// Words that stay as they are.
  struct Lock: Equatable {
    var phrase: String
    /// Whether the user can let them change now.
    var isRemovable: Bool

    /// Identifies the control that does it, by its place in the row.
    static func controlID(_ index: Int) -> String { "command.panel.unlock.\(index)" }
  }

  /// Something read for the draft, which the user can take out.
  struct Reference: Equatable {
    var kind: CommandReference.Kind
    var isRemovable: Bool
  }

  struct Quote: Equatable {
    var words: String
    /// The other way to read them; nil when they cannot be read again now.
    var flipTitle: String?
  }

  struct Key: Equatable {
    /// Nil for the Command shortcut, which works everywhere and is only shown here.
    var action: CommandPanelAction?
    var cap: String
    var title: String
    /// What else there is to know before it is used.
    var help: String?
  }

  /// The controls that show another draft.
  struct Stepper: Equatable {
    var hasPrevious: Bool
    var hasNext: Bool
    /// Says where the first control leads.
    var previousTitle = CommandPanelCopy.previousDraft
  }

  /// The memories the last request had.
  struct Memories: Equatable {
    var statements: [String]
    var isListOpen: Bool
    var isRemovable: Bool
  }

  /// What was just saved to memory, or why it was not.
  struct MemoryNotice: Equatable {
    var text: String
    var isProblem = false
    var canUndo = false
  }

  struct Button: Equatable {
    var title: String
    var isEnabled: Bool
  }

  /// Which draft is on screen.
  var badge: String?
  /// The two controls beside `badge`; nil while there is nowhere to go.
  var stepper: Stepper?
  var text: Text
  var locks: [Lock] = []
  /// The pages behind looked-up facts in the draft.
  var sources: [CommandSource] = []
  var references: [Reference] = []
  var memories: Memories?
  var memoryNotice: MemoryNotice?
  /// Whether the clock beside the number can be used; nil without one.
  var canShowRecent: Bool?
  var quote: Quote?
  var notices: [Notice] = []
  /// What is happening, when that is all the footer says.
  var status: String?
  var isListening = false
  var keys: [Key] = []
  var button: Button?

  var hasPills: Bool {
    !(locks.isEmpty && sources.isEmpty && references.isEmpty && memories == nil)
  }

  /// Identifies the control that opens a source, by its place in the row.
  static func sourceControlID(_ index: Int) -> String { "command.panel.source.\(index)" }

  /// Whether a notice is all there is to show.
  var hasNoText: Bool { text == .spoken("") && !notices.isEmpty }

  /// `offersLookup`: whether a detail that is missing can be looked up with a click.
  /// `canSearch`: whether a search that failed or was stopped can be made again.
  init(
    session: CommandSession, liveText: String, shortcut: String, offersLookup: Bool = false,
    canSearch: Bool = true
  ) {
    let draft = session.draft
    let talkAgain = Key(
      action: nil, cap: shortcut,
      title: draft == nil ? CommandPanelCopy.talk : CommandPanelCopy.change
    )
    let copy = Key(action: .copy, cap: "⌘C", title: CommandPanelCopy.copy)
    let close = Key(action: .escape, cap: "Esc", title: CommandPanelCopy.close)

    badge = Self.badge(for: session)
    if session.versions.count > 1 {
      stepper = Stepper(
        hasPrevious: session.canUndo, hasNext: session.canRedo,
        previousTitle: session.hasSelection && session.draftNumber == 1
          ? CommandPanelCopy.showOriginal : CommandPanelCopy.previousDraft
      )
    }
    if let draft {
      text = .draft(
        draft,
        changed: session.draftNumber == nil
          ? [] : CommandChangedLines.changed(from: session.previousText, to: draft),
        kept: Self.ranges(of: session.lockedPhrases, in: draft), isEditable: session.canEdit
      )
      locks = session.lockedPhrases.map { Lock(phrase: $0, isRemovable: session.canUnlock) }
    } else {
      text = .spoken(session.unansweredText ?? liveText)
    }

    sources = session.sources
    // Notes that were looked through without a match were not used.
    references = session.references.filter { !$0.text.isEmpty }
      .map { Reference(kind: $0.kind, isRemovable: session.canRemoveReferences) }

    switch session.state {
    case .listening:
      if draft != nil, !liveText.isEmpty { quote = Quote(words: liveText) }
      if draft == nil { text = .spoken(liveText) }
      isListening = true
      status = CommandPanelCopy.listening
      keys = [Key(action: .escape, cap: "Esc", title: CommandPanelCopy.cancel)]

    case .transcribing:
      if draft == nil { text = .spoken(liveText) }
      status = CommandPanelCopy.transcribing
      keys = [close]

    case .writing:
      if let partial = session.partial { text = .arriving(partial, line: session.partialLine) }
      quote = draft == nil && session.partial == nil
        ? nil : session.exchanges.last?.spoken.last.map { Quote(words: $0.transcript) }
      if session.isLookingUp { status = CommandPanelCopy.lookingUp }
      keys = [Key(action: .escape, cap: "Esc", title: CommandPanelCopy.stop)]
      button = Button(title: CommandPanelCopy.paste, isEnabled: false)

    case .ready, .failed, .pasting:
      quote = Self.quote(for: session)
      notices = Self.notices(for: session, offersLookup: offersLookup, canSearch: canSearch)
      if session.state == .ready, session.isLookingUp {
        status = CommandPanelCopy.lookingUp
        keys = [talkAgain, Key(action: .escape, cap: "Esc", title: CommandPanelCopy.stop)]
      } else if session.placeMismatch != nil, session.state == .ready {
        // An earlier session was opened to go on with it.
        keys = (session.placeMismatch == .earlierSession ? [talkAgain] : []) + [copy, close]
      } else if session.canRetry {
        keys = [Key(action: .retry, cap: "⌘R", title: CommandPanelCopy.tryAgain), close]
      } else if let search = Self.search(
        for: session, offersLookup: offersLookup, canSearch: canSearch
      ) {
        keys = [
          Key(action: .retry, cap: "⌘R", title: search.title,
              help: CommandPanelCopy.lookupHelp(search.words)),
          close
        ]
      } else {
        keys = [talkAgain] + (draft?.isEmpty == false ? [copy] : []) + [close]
      }
      if session.hasPaste || session.state == .ready {
        let title = session.pastesAsSpoken ? CommandPanelCopy.pasteAsSpoken : CommandPanelCopy.paste
        button = Button(
          title: session.placeMismatch == nil ? title : CommandPanelCopy.pasteHere,
          isEnabled: session.canPaste
        )
      }

    case .pasted:
      if let draft { text = .draft(draft, changed: [], isEditable: false) }
      notices = [Notice(title: CommandPanelCopy.unconfirmed, tone: .attention)]
      keys = [copy, close]

    case .closed:
      break
    }
  }

  /// Adds what the panel says about memory and earlier sessions, which the session itself does not
  /// know of.
  @MainActor
  mutating func add(memory: CommandMemoryUse?, of session: CommandSession, canShowRecent: Bool?) {
    self.canShowRecent = canShowRecent
    guard let memory else { return }
    if !memory.inUse.isEmpty {
      memories = Memories(
        statements: memory.inUse.map(\.statement), isListOpen: memory.isListOpen,
        isRemovable: session.canRemoveReferences
      )
    }
    memoryNotice = memory.notice.map {
      MemoryNotice(
        text: CommandPanelCopy.memory($0), isProblem: $0.isProblem, canUndo: memory.canUndo
      )
    }
  }

  /// The name of the draft on screen; nil without one.
  static func badge(for session: CommandSession) -> String? {
    if let number = session.draftNumber {
      return CommandPanelCopy.draft(number, of: session.draftCount)
    }
    guard session.currentVersion != nil else { return nil }
    return session.draftCount == 0 ? CommandPanelCopy.selection : CommandPanelCopy.original
  }

  private static func ranges(of phrases: [String], in draft: String) -> [NSRange] {
    phrases.flatMap { CommandLockedPhrase.ranges(of: $0, in: draft) }.map { NSRange($0, in: draft) }
  }

  private static func quote(for session: CommandSession) -> Quote? {
    if session.draft != nil, let unanswered = session.unansweredText {
      return Quote(words: unanswered)
    }
    guard let current = session.currentReading else { return nil }
    let flipsTo = (current.reading ?? .instruction).flipped
    return Quote(
      words: current.turn.transcript,
      flipTitle: !session.canFlipReading ? nil
        : flipsTo == .content ? CommandPanelCopy.useAsText : CommandPanelCopy.useAsInstruction
    )
  }

  private static func notices(
    for session: CommandSession, offersLookup: Bool, canSearch: Bool
  ) -> [Notice] {
    var notices: [Notice] = []
    if case .failed(let failure) = session.state {
      switch failure {
      case .transcription(let isInHistory):
        notices.append(Notice(
          title: CommandPanelCopy.transcriptionFailed(isInHistory: isInHistory), tone: .failure
        ))
      case .noSpeech: notices.append(Notice(title: CommandPanelCopy.noSpeech, tone: .attention))
      case .writing: notices.append(Notice(title: CommandPanelCopy.writerFailed, tone: .failure))
      case .busy: notices.append(Notice(title: CommandPanelCopy.writerBusy, tone: .attention))
      case .lock(let phrases):
        notices.append(Notice(
          title: CommandPanelCopy.keptWordsWouldChange(phrases), tone: .attention
        ))
      case .outsideScope:
        notices.append(Notice(title: CommandPanelCopy.restWouldChange, tone: .attention))
      case .stopped: notices.append(Notice(title: CommandPanelCopy.stopped, tone: .attention))
      }
    }
    if let problem = session.pasteProblem {
      notices.append(Notice(title: problem, tone: .attention))
    }
    if let mismatch = session.placeMismatch {
      notices.append(Notice(
        title: CommandPanelCopy.mismatch(mismatch), detail: CommandPanelCopy.choosePlace,
        tone: .attention
      ))
    }
    if notices.isEmpty,
       let notice = gapNotice(for: session, offersLookup: offersLookup, canSearch: canSearch) {
      let search = search(for: session, offersLookup: offersLookup, canSearch: canSearch)
      notices.append(Notice(
        title: notice,
        // With one gap it is plain which words are meant.
        detail: session.writtenGaps.count < 2 ? nil : search.map {
          CommandPanelCopy.lookupWords($0.words, control: $0.title)
        },
        tone: .attention
      ))
    }
    if session.changedNothing {
      notices.insert(Notice(title: CommandPanelCopy.nothingChanged, tone: .attention), at: 0)
    }
    return notices
  }

  /// The search the user can start now, by the title of its control, and all it would send.
  private static func search(
    for session: CommandSession, offersLookup: Bool, canSearch: Bool
  ) -> (title: String, words: String)? {
    if session.canLookUpAgain, canSearch, let lookup = session.lookup {
      return (CommandPanelCopy.tryAgain, lookup.words)
    }
    guard offersLookup, let gap = session.gapToOffer else { return nil }
    return (CommandPanelCopy.lookItUp, CommandLookupQuery.words(of: gap.text))
  }

  /// What to do about a detail that is missing, unless it is being looked up.
  private static func gapNotice(
    for session: CommandSession, offersLookup: Bool, canSearch: Bool
  ) -> String? {
    guard !session.isLookingUp else { return nil }
    switch session.unfilledLookup {
    case .notFound: return CommandPanelCopy.lookupNotFound
    case .failed where canSearch: return CommandPanelCopy.lookupFailed
    default: break
    }
    if offersLookup { return CommandPanelCopy.lookupOffered }
    return session.hasWrittenGap ? CommandPanelCopy.lookup : nil
  }
}

/// Which lines of a draft are new or different from the version before.
enum CommandChangedLines {
  static func changed(from old: String?, to new: String) -> Set<Int> {
    guard let old else { return [] }
    let lines = new.components(separatedBy: "\n")
    let difference = lines.difference(from: old.components(separatedBy: "\n"))
    return Set(difference.insertions.compactMap { change in
      guard case .insert(let offset, let line, _) = change,
            !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
      return offset
    })
  }
}
