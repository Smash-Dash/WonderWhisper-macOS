import Foundation
import Observation

/// What Command Mode remembers, as the open session uses it: which memories go with its requests,
/// and what the user asked to have remembered. Nothing here is waited for by a turn.
@MainActor
@Observable
final class CommandMemoryUse {
  /// What the panel says about memory.
  enum Notice: Equatable {
    /// `app` is nil for a memory that is used everywhere.
    case saved(String, app: String?)
    case undone
    case cannotUndo
    /// It named an app, and it is not clear which.
    case unclearApp
    case notSaved
    /// The undo itself went wrong.
    case notUndone
    case full
    case unavailable

    var isProblem: Bool {
      switch self {
      case .saved, .undone: return false
      case .cannotUndo, .unclearApp, .notSaved, .notUndone, .full, .unavailable: return true
      }
    }
  }

  /// The memories in the last request, for the panel.
  private(set) var inUse: [CommandMemory.Match] = []
  /// Whether the panel lists them.
  private(set) var isListOpen = false
  private(set) var notice: Notice?

  @ObservationIgnored private let library: CommandMemoryLibrary
  @ObservationIgnored private let learner: CommandMemoryLearner
  /// The apps on this Mac, for a memory that names one.
  @ObservationIgnored private let apps: @Sendable () -> [CommandInstalledApp]
  /// Counts the sessions, so that a late save does not speak up in the next one.
  @ObservationIgnored private var session = 0
  /// What was chosen for this session. It stays, so that the start of every request does too.
  @ObservationIgnored private var chosen: [CommandMemory.Match]?
  @ObservationIgnored private var isStopped = false
  @ObservationIgnored private var hasMarkedUse = false
  /// The user reads once that memory does not work, not with every draft.
  @ObservationIgnored private var hasToldUnavailable = false
  @ObservationIgnored private var saving: Task<Void, Never>?
  /// What this session saved last, and the turn that asked for it.
  @ObservationIgnored private var saved: (turn: Int, change: UUID)?

  init(
    library: CommandMemoryLibrary, defaults: UserDefaults = AppConfig.defaults,
    apps: @escaping @Sendable () -> [CommandInstalledApp] = {
      CommandInstalledApp.onThisMac()
    },
    send: @escaping CommandMemoryLearner.Send
  ) {
    self.library = library
    self.apps = apps
    learner = CommandMemoryLearner(library: library, defaults: defaults, send: send)
  }

  func beginSession() {
    session += 1
    chosen = nil
    isStopped = false
    hasMarkedUse = false
    saved = nil
    inUse = []
    isListOpen = false
    notice = nil
  }

  /// A new turn: what was said about the one before it goes.
  func beginTurn() { notice = nil }

  // MARK: - Using them

  /// The memories for the next request of the session in this app. They come from what is already
  /// loaded: before that, or when the file cannot be read, a request simply goes without.
  func memories(for bundleID: String?) -> [CommandMemory.Match] {
    inUse = current(for: bundleID ?? "")
    if inUse.isEmpty { isListOpen = false }
    return inUse
  }

  private func current(for app: String) -> [CommandMemory.Match] {
    guard !isStopped else { return [] }
    guard let store = library.store else {
      Task { await library.open() }
      return []
    }
    switch store.loadStatus {
    case .ready, .setAside: break
    // Being read again; see `CommandMemoryLibrary`.
    case .stale: return []
    case .unavailable, .eraseFailed:
      if !hasToldUnavailable {
        hasToldUnavailable = true
        notice = .unavailable
      }
      return []
    }
    guard let chosen else {
      let matches = store.memory.selected(
        for: app, types: [.style, .format, .spelling, .vocabulary, .appHabit], at: Date(),
        calendar: .current
      )
      chosen = matches
      return matches
    }
    // One that was deleted, changed or moved since is not sent any more.
    let records = Dictionary(store.memory.records.map { ($0.id, $0) }) { first, _ in first }
    return chosen.filter { match in
      guard let record = records[match.id] else { return false }
      return record.status == .active && record.covers(app)
        && record.preference.statement == match.statement
    }
  }

  /// The writer has answered with them. Once a session is enough for "used yesterday".
  func markUsed() {
    guard !hasMarkedUse, !inUse.isEmpty, let store = library.store else { return }
    hasMarkedUse = true
    _ = store.submit(.used(Set(inUse.map(\.id))))
  }

  func toggleList() { isListOpen = !isListOpen && !inUse.isEmpty }

  /// No later request of this session has them.
  func stopUsing() {
    isStopped = true
    inUse = []
    isListOpen = false
  }

  // MARK: - Remembering what was asked for

  /// Saves what turn `turn` asked to have remembered, and says so once it is on disk.
  func remember(_ request: CommandMemoryRequest, turn: Int, target: ContextTarget?) {
    let session = session
    let front = target.flatMap { target in
      target.bundleID.map { CommandInstalledApp(name: target.appName ?? $0, bundleID: $0) }
    }
    saving = Task { [library, apps, before = saving] in
      await before?.value
      // Looking through the apps takes a moment, and only words that can name one need it.
      let place = !CommandMemoryPlace.mayNameAnApp(request) ? .everywhere
        : await Task.detached(priority: .userInitiated) {
          CommandMemoryPlace(of: request, front: front, apps: apps())
        }.value
      let app: CommandInstalledApp?
      switch place {
      case .everywhere: app = nil
      case .app(let named): app = named
      case .unclear:
        if session == self.session { notice = .unclearApp }
        return
      }
      let statement = request.statement(for: place)
      let change = CommandMemory.Change.say(
        CommandMemoryTopic.preference(statement), app.map { .app($0.bundleID) } ?? .everywhere
      )
      let store = await library.open()
      var result = try? await store.submit(change).value
      if result == nil {
        // Somebody else saved in between, before this change or one that was waiting ahead of it.
        // With the file read again, this one fits after theirs.
        _ = try? await store.reload().value
        result = try? await store.submit(change).value
      }
      guard session == self.session else { return }
      switch result {
      case .applied(let id):
        saved = (turn, id)
        notice = .saved(statement, app: app?.name)
      case .full: notice = .full
      case .unchanged, .invalid, .occupied, .missing, nil: notice = .notSaved
      }
    }
  }

  /// Whether what the panel says was saved can be taken back.
  var canUndo: Bool {
    if case .saved = notice { return true }
    return false
  }

  /// Takes back what was saved last.
  @discardableResult
  func undo() -> Task<Void, Never>? {
    guard let saved, let store = library.store else { return nil }
    self.saved = nil
    let session = session
    return Task {
      let result = try? await store.undo(saved.change).value
      guard session == self.session else { return }
      switch result {
      case .undone: notice = .undone
      case .noLongerPossible: notice = .cannotUndo
      case nil: notice = .notUndone
      }
    }
  }

  /// The user says that the words of this turn were text and not a request. What it saved goes,
  /// also when it is still being saved.
  func reread(turn: Int) {
    let session = session
    let saving = saving
    Task {
      await saving?.value
      guard session == self.session, let saved, saved.turn == turn else { return }
      await undo()?.value
    }
  }

  // MARK: - Learning

  @discardableResult
  func learn(
    from paste: CommandMemoryLearner.Paste, settings: CommandLLMSettings
  ) -> Task<Void, Never>? {
    learner.learn(from: paste, settings: settings)
  }
}
