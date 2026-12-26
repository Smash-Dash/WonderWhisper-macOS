import Foundation
import Observation

/// The Memory page's state and actions. Every change goes through the shared store, and every
/// result of one ends in a short notice with a way on.
@MainActor
@Observable
final class CommandMemoryPageModel {
  typealias Record = CommandMemory.Record

  enum Editor: Equatable {
    case add
    case edit(UUID)
    /// Using a memory again would replace others with the same topic: these are shown first.
    case use(UUID)
  }

  enum Confirmation: Equatable {
    case delete(Record)
    case everything
  }

  struct Notice: Equatable {
    enum Action: Equatable { case undo(UUID), show(UUID) }

    let text: String
    var action: Action?
    var isProblem = false
  }

  private(set) var openRow: UUID?
  private(set) var editor: Editor?
  private(set) var confirmation: Confirmation?
  private(set) var notice: Notice?
  /// Where Show takes the list.
  private(set) var scrollTarget: UUID?
  private(set) var isWorking = false
  var draft = CommandMemoryDraft()
  var editedText = ""
  var learns: Bool {
    didSet { CommandMemoryLearning.set(learns, in: defaults) }
  }

  let library: CommandMemoryLibrary
  let services: CommandMemoryPageServices
  @ObservationIgnored private let defaults: UserDefaults

  init(
    library: CommandMemoryLibrary? = nil, services: CommandMemoryPageServices? = nil,
    defaults: UserDefaults = AppConfig.defaults
  ) {
    self.library = library ?? .shared
    self.services = services ?? CommandMemoryPageServices()
    self.defaults = defaults
    learns = CommandMemoryLearning.isOn(in: defaults)
  }

  // MARK: - What is shown

  var memory: CommandMemory { library.store?.memory ?? CommandMemory() }
  var status: CommandMemoryStore.LoadStatus? { library.store?.loadStatus }
  var isUsable: Bool { status == .ready || status == .setAside }
  var showsSetAside: Bool { status == .setAside && !library.hasSeenSetAside }

  var groups: [CommandMemoryGroup] {
    CommandMemoryGroup.groups(
      memory.records, now: services.now(), calendar: services.calendar(), appName: services.appName
    )
  }

  func record(_ id: UUID) -> Record? { memory.records.first { $0.id == id } }

  func status(of record: Record) -> Record.Status {
    record.pageStatus(at: services.now(), calendar: services.calendar())
  }

  func subtitle(of record: Record) -> String {
    CommandMemoryCopy.subtitle(
      record, status: status(of: record), now: services.now(), calendar: services.calendar(),
      appName: services.appName
    )
  }

  /// When an unused memory goes, once it is no longer in use. Nil while it is, or if it stays.
  func removal(of record: Record) -> String? {
    guard record.status == .dormant,
          let date = record.removalDate(calendar: services.calendar()) else { return nil }
    return CommandMemoryCopy.removal(date, now: services.now(), calendar: services.calendar())
  }

  func canSave(_ id: UUID) -> Bool {
    guard let record = record(id), !isWorking else { return false }
    let value = edited(record)
    return value.isValid && value != record.preference
  }

  func isTooLong(_ id: UUID) -> Bool {
    record(id).map { edited($0).statement.utf8.count > 512 } ?? false
  }

  var canAdd: Bool {
    !isWorking && isUsable && !draft.isEmpty && draft.problem(in: memory) == nil
      && draft.preference.isValid
  }

  /// The other memories that using this one again would replace.
  func othersReplaced(byUsing record: Record) -> [Record] {
    memory.recordsReplaced(by: record.preference, in: record.scope).filter { $0.id != record.id }
  }

  /// The apps a memory names: where it is used, where it was seen and where it is not used.
  func apps(of record: Record) -> [String] {
    var ids: [String] = []
    if case .app(let id) = record.scope { ids.append(id) }
    ids += record.evidence.map(\.bundleID)
    if let app = record.exceptedApp { ids.append(app) }
    return unique(ids)
  }

  /// Every app a memory can be limited to: those with memories and those open now, by name.
  func knownApps(except excluded: [String] = []) -> [String] {
    unique(memory.records.flatMap(apps(of:)) + services.openApps())
      .filter { !excluded.contains($0) && CommandMemory.Scope.app($0).isValid }
      .sorted { services.appName($0).lowercased() < services.appName($1).lowercased() }
  }

  /// Topics already used with the chosen type, without those that only repeat a memory's text.
  var knownTopics: [String] {
    unique(memory.records.map(\.preference).filter {
      $0.kind == draft.kind
        && $0.topic != CommandMemory.Preference(
          $0.kind, topic: CommandMemoryCopy.ownTopic(for: $0.statement), statement: $0.statement
        ).topic
    }.map(\.topic)).sorted()
  }

  private func unique(_ ids: [String]) -> [String] {
    var seen = Set<String>()
    return ids.filter { seen.insert($0).inserted }
  }

  private func edited(_ record: Record) -> CommandMemory.Preference {
    .init(record.preference.kind, topic: record.preference.topic, statement: editedText)
  }

  // MARK: - Opening and closing

  func open() async { await library.open() }

  func tryAgain() async {
    guard let store = library.store else { return }
    if store.loadStatus == .eraseFailed {
      await deleteEverything()
    } else {
      _ = try? await store.reload().value
    }
  }

  func dismissSetAside() { library.hasSeenSetAside = true }

  func toggle(_ id: UUID) { openRow = openRow == id ? nil : id }

  func startAdding() {
    draft = CommandMemoryDraft()
    editor = .add
  }

  func startEditing(_ id: UUID) {
    guard let record = record(id) else { return report(.init(text: CommandMemoryCopy.missing)) }
    editedText = record.preference.statement
    editor = .edit(id)
  }

  func closeEditor() { editor = nil }

  func askToDelete(_ id: UUID) {
    guard let record = record(id) else { return report(.init(text: CommandMemoryCopy.missing)) }
    confirmation = .delete(record)
  }

  func askToDeleteEverything() { confirmation = .everything }
  func cancelConfirmation() { confirmation = nil }
  func dismissNotice() { notice = nil }

  func show(_ id: UUID) {
    notice = nil
    editor = nil
    openRow = id
    scrollTarget = id
  }

  func didScroll() { scrollTarget = nil }

  // MARK: - Changes

  func add() async {
    guard canAdd else { return }
    if await submit(.say(draft.preference, draft.scope), done: CommandMemoryCopy.added) {
      editor = nil
    }
  }

  func saveEdit() async {
    guard case .edit(let id) = editor, canSave(id), let record = record(id) else { return }
    let change = CommandMemory.Change.edit(
      id, statement: edited(record).statement, scope: record.scope
    )
    if await submit(change, done: CommandMemoryCopy.changed) { editor = nil }
  }

  /// Limits a memory to one app or uses it everywhere. The place it already has is no change.
  func use(_ id: UUID, in scope: CommandMemory.Scope) async {
    guard let record = record(id) else { return report(.init(text: CommandMemoryCopy.missing)) }
    guard record.scope != scope || record.exceptedApp != nil else { return }
    await submit(.edit(id, statement: record.preference.statement, scope: scope),
                 done: CommandMemoryCopy.changed)
  }

  /// "Use now" and "Use again". The store has no edit that only changes a status, so the memory
  /// is said again under its own ID. That keeps its pin and drops its examples until Undo.
  func useAsIs(_ id: UUID) async {
    guard let record = record(id) else { return report(.init(text: CommandMemoryCopy.missing)) }
    if editor != .use(id), !othersReplaced(byUsing: record).isEmpty {
      editor = .use(id)
      return
    }
    if await submit(.say(record.preference, record.scope, id: id), done: CommandMemoryCopy.inUse) {
      editor = nil
    }
  }

  func togglePin(_ id: UUID) async {
    guard let record = record(id) else { return report(.init(text: CommandMemoryCopy.missing)) }
    await submit(.pin(id, !record.pinned), done: nil)
  }

  func confirm() async {
    guard let confirmation else { return }
    self.confirmation = nil
    switch confirmation {
    case .delete(let record):
      if await submit(.delete(record.id), done: CommandMemoryCopy.deleted) {
        if openRow == record.id { openRow = nil }
        if editor == .edit(record.id) || editor == .use(record.id) { editor = nil }
      }
    case .everything:
      await deleteEverything()
    }
  }

  func undo() async {
    guard case .undo(let change) = notice?.action, let store = library.store else { return }
    await working {
      let result = try await store.undo(change).value
      report(.init(text: result == .undone
        ? CommandMemoryCopy.undone : CommandMemoryCopy.cannotUndo))
    }
  }

  func export() async {
    let text = memory.markdown()
    do {
      if try await services.export(text) { report(.init(text: CommandMemoryCopy.exported)) }
    } catch {
      report(.init(text: CommandMemoryCopy.exportFailed, isProblem: true))
    }
  }

  /// A failure shows in the store's status, which the page puts at its top.
  private func deleteEverything() async {
    guard let store = library.store, !isWorking else { return }
    isWorking = true
    defer { isWorking = false }
    openRow = nil
    editor = nil
    notice = nil
    do {
      try await store.deleteEverything().value
      report(.init(text: CommandMemoryCopy.deletedEverything))
    } catch {}
  }

  /// True when the change was made. `done` is what the notice says; a spoken memory or an edit
  /// can be undone from it. Pin and delete end any earlier Undo, so its notice goes.
  @discardableResult
  private func submit(_ change: CommandMemory.Change, done: String?) async -> Bool {
    guard let store = library.store else { return false }
    var isDone = false
    await working {
      let result = try await store.submit(
        change, at: services.now(), calendar: services.calendar()
      ).value
      switch result {
      case .applied(let id):
        isDone = true
        notice = nil
        if let done {
          report(.init(text: done, action: change.canBeUndone ? .undo(id) : nil))
        }
      case .unchanged: report(.init(text: CommandMemoryCopy.nothingChanged))
      case .invalid: report(.init(text: CommandMemoryCopy.invalid, isProblem: true))
      case .full: report(.init(text: CommandMemoryCopy.full, isProblem: true))
      case .missing: report(.init(text: CommandMemoryCopy.missing, isProblem: true))
      case .occupied: report(occupied(change))
      }
    }
    return isDone
  }

  private func working(_ action: () async throws -> Void) async {
    guard !isWorking else { return }
    isWorking = true
    defer { isWorking = false }
    do {
      try await action()
    } catch CocoaError.fileWriteFileExists {
      report(.init(text: CommandMemoryCopy.changedElsewhere, isProblem: true))
    } catch {
      report(.init(text: CommandMemoryCopy.saveFailed, isProblem: true))
    }
  }

  /// Names the memory in the way, and Show goes to it.
  private func occupied(_ change: CommandMemory.Change) -> Notice {
    let target: (record: Record, scope: CommandMemory.Scope)? = switch change {
    case .edit(let id, _, let scope): record(id).map { ($0, scope) }
    case .pin(let id, _): record(id).map { ($0, $0.scope) }
    default: nil
    }
    let other = target.flatMap { target in
      memory.records.first {
        $0.id != target.record.id && $0.scope == target.scope && $0.status == .active
          && $0.preference.sameTopic(as: target.record.preference)
      }
    }
    var place: String?
    if case .app(let id) = target?.scope { place = services.appName(id) }
    return Notice(
      text: CommandMemoryCopy.occupied(by: other?.preference.statement, in: place),
      action: other.map { .show($0.id) }, isProblem: true
    )
  }

  private func report(_ notice: Notice) { self.notice = notice }
}

private extension CommandMemory.Change {
  var canBeUndone: Bool {
    switch self {
    case .say, .edit: return true
    case .learn, .used, .pin, .delete: return false
    }
  }
}
