import Foundation
import Observation

/// The Memory page's state and actions. Every change goes through the shared store, and every
/// result of one ends in a short notice with a way on. Changes wait for each other, so none is
/// dropped while another is being saved.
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

  /// Where the keyboard goes next. Show also brings the row to the middle.
  struct FocusRequest: Equatable {
    let row: UUID
    var isCentred = false
    /// The row is being edited: the keyboard goes to its text field.
    var isField = false
    private let id = UUID()

    init(row: UUID, isCentred: Bool = false, isField: Bool = false) {
      self.row = row
      self.isCentred = isCentred
      self.isField = isField
    }
  }

  private(set) var openRow: UUID?
  private(set) var editor: Editor?
  private(set) var confirmation: Confirmation?
  /// The question was answered and its deletion isn’t finished.
  private(set) var isConfirming = false
  /// A damaged file was kept when the question was asked, so the question has to mention it.
  private(set) var keepsDamagedFile = false
  private(set) var notice: Notice?
  private(set) var focusRequest: FocusRequest?
  /// The row the keyboard was on last, to go back to when a form or a question closes.
  @ObservationIgnored var lastFocusedRow: UUID?
  /// What a memory became while its text was being edited, until the person saves or cancels.
  private(set) var changedMeanwhile: Record?
  private var pending = 0
  var isWorking: Bool { pending > 0 }
  var draft = CommandMemoryDraft()
  var editedText = ""
  var learns: Bool {
    didSet { CommandMemoryLearning.set(learns, in: defaults) }
  }

  let library: CommandMemoryLibrary
  let services: CommandMemoryPageServices
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var tail: Task<Void, Never>?
  /// The memory as the person last saw it when they began or went on to edit it.
  @ObservationIgnored private var editBase: Record?
  /// The rows in their order when an editor or a question opened, to find a neighbour.
  @ObservationIgnored private var rowOrder: [UUID] = []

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
    guard let record = record(id) else { return false }
    let value = edited(record)
    return value.isValid && value != record.preference
  }

  func isTooLong(_ id: UUID) -> Bool {
    record(id).map { edited($0).statement.utf8.count > 512 } ?? false
  }

  var canAdd: Bool {
    isUsable && !draft.isEmpty && draftProblem == nil && draft.preference.isValid
  }

  var draftProblem: CommandMemoryDraft.Problem? {
    draft.problem(in: memory, at: services.now(), calendar: services.calendar())
  }

  /// What Add would do to the other memories, so the form can show it first.
  var draftEffects: [CommandMemory.SideEffect] {
    draft.isEmpty ? [] : memory.sideEffects(
      ofSaying: draft.preference, in: draft.scope, at: services.now(),
      calendar: services.calendar()
    )
  }

  /// What using this memory again would do to the others.
  func effects(ofUsing record: Record) -> [CommandMemory.SideEffect] {
    memory.sideEffects(
      ofSaying: record.preference, in: record.scope, id: record.id, at: services.now(),
      calendar: services.calendar()
    )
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
    await inOrder { [self] in
      guard let store = library.store, !isUsable else { return }
      if store.loadStatus == .eraseFailed {
        await deleteEverything()
      } else {
        _ = try? await store.reload(at: services.now(), calendar: services.calendar()).value
      }
    }
  }

  /// The files, or their folder when they have been moved since.
  func showSetAside() {
    guard let store = library.store else { return }
    let files = store.setAsideFiles
    services.showSetAside(files.isEmpty ? [store.folder] : files)
  }

  func dismissSetAside() { library.hasSeenSetAside = true }

  func toggle(_ id: UUID) { openRow = openRow == id ? nil : id }

  /// An unfinished new memory waits while something else is edited, until Add or Cancel.
  var keepsDraft: Bool { editor != .add && draft != CommandMemoryDraft() }

  func startAdding() {
    guard leaveEditor() else { return }
    editor = .add
  }

  func startEditing(_ id: UUID) {
    guard let record = record(id) else { return report(.init(text: CommandMemoryCopy.missing)) }
    guard leaveEditor() else { return }
    rememberOrder()
    editBase = record
    editedText = record.preference.statement
    editor = .edit(id)
  }

  /// Cancel, and the end of a change. The keyboard goes back to the row, or to its neighbour.
  func closeEditor() {
    let row: UUID? = switch editor {
    case .edit(let id), .use(let id): id
    case .add, nil: lastFocusedRow
    }
    if editor == .add { draft = CommandMemoryDraft() }
    clearEditor()
    focus(row)
  }

  /// Changed text that only saving or cancelling may end.
  private var hasUnfinishedEdit: Bool {
    guard case .edit = editor, let base = editBase else { return false }
    return edited(base) != base.preference
  }

  /// Every way to another editor asks this first. An unfinished edit stays open and gets the
  /// keyboard. Any other editor closes.
  private func leaveEditor() -> Bool {
    if hasUnfinishedEdit, case .edit(let id) = editor {
      report(.init(text: CommandMemoryCopy.finishEdit, isProblem: true))
      focusRequest = FocusRequest(row: id, isCentred: true, isField: true)
      return false
    }
    clearEditor()
    return true
  }

  /// No edited text stays behind, least of all that of a memory that was deleted. A new memory
  /// that is not finished does: only adding or cancelling it ends it.
  private func clearEditor() {
    editor = nil
    editBase = nil
    changedMeanwhile = nil
    editedText = ""
    if notice?.text == CommandMemoryCopy.finishEdit { notice = nil }
  }

  func askToDelete(_ id: UUID) {
    guard let record = record(id) else { return report(.init(text: CommandMemoryCopy.missing)) }
    rememberOrder()
    ask(.delete(record))
  }

  func askToDeleteEverything() { ask(.everything) }

  private func ask(_ question: Confirmation) {
    keepsDamagedFile = library.store?.setAsideFiles.isEmpty == false
    confirmation = question
  }

  func cancelConfirmation() {
    guard !isConfirming else { return }
    closeConfirmation()
  }

  private func closeConfirmation() {
    var row = lastFocusedRow
    if case .delete(let record) = confirmation { row = record.id }
    confirmation = nil
    focus(row)
  }

  func dismissNotice() { notice = nil }

  /// An unfinished edit stays open: the memory shown can be what keeps it from being saved.
  func show(_ id: UUID) {
    guard record(id) != nil else { return report(.init(text: CommandMemoryCopy.missing)) }
    if !hasUnfinishedEdit { clearEditor() }
    notice = nil
    openRow = id
    focusRequest = FocusRequest(row: id, isCentred: true, isField: editor == .edit(id))
  }

  private func rememberOrder() { rowOrder = groups.flatMap(\.records).map(\.id) }

  /// The row, or if it is gone the one after it, or else the one before.
  private func focus(_ id: UUID?) {
    guard let id else { return }
    var row: UUID? = id
    if record(id) == nil {
      let index = rowOrder.firstIndex(of: id) ?? 0
      row = rowOrder.dropFirst(index).first { record($0) != nil }
        ?? rowOrder.prefix(index).last { record($0) != nil }
    }
    focusRequest = row.map { FocusRequest(row: $0) }
  }

  /// A change can move the row that has the keyboard to another group, or undo it away.
  private func followRow() {
    if editor == nil { focus(lastFocusedRow) }
  }

  // MARK: - Changes made elsewhere

  /// Undo, a reload or Command Mode itself can change or remove the memory that an editor or a
  /// question is about. The page calls this when the memories or their status change.
  func reconcile() {
    // An action that is still under way ends with this. While nothing can be read there is
    // nothing to compare with, and what was typed waits for the memories to come back.
    guard !isWorking, isUsable else { return }
    if let openRow, record(openRow) == nil { self.openRow = nil }
    if case .delete(let asked) = confirmation {
      if let now = record(asked.id) {
        if now != asked { confirmation = .delete(now) }
      } else {
        closeConfirmation()
        report(.init(text: CommandMemoryCopy.missing))
      }
    }
    switch editor {
    case .edit(let id):
      if record(id) == nil {
        closeEditor()
        report(.init(text: CommandMemoryCopy.missing))
      } else {
        noteChange(of: id)
      }
    case .use(let id):
      guard let record = record(id) else {
        closeEditor()
        return report(.init(text: CommandMemoryCopy.missing))
      }
      if status(of: record) == .active { closeEditor() }
    case .add, nil: break
    }
  }

  /// True when the memory being edited is no longer the one the person saw. What they typed
  /// stays, and the card shows what the memory is now, so that saving is their choice.
  @discardableResult
  private func noteChange(of id: UUID) -> Bool {
    guard let now = record(id), let base = editBase,
          now.preference != base.preference || now.scope != base.scope
            || now.exceptedApp != base.exceptedApp else { return false }
    let isUntouched = editedText == base.preference.statement
    editBase = now
    if isUntouched {
      editedText = now.preference.statement
      changedMeanwhile = nil
    } else {
      changedMeanwhile = now
    }
    return true
  }

  // MARK: - Changes

  func add() async {
    await inOrder { [self] in
      guard editor == .add, canAdd else { return }
      let (saved, id) = (draft, UUID())
      guard await submit(.say(saved.preference, saved.scope, id: id),
                         done: CommandMemoryCopy.added), draft == saved else { return }
      draft = CommandMemoryDraft()
      // Another editor that was opened meanwhile keeps its text and the keyboard.
      guard editor == .add else { return }
      clearEditor()
      focus(id)
    }
  }

  func saveEdit() async {
    await inOrder { [self] in
      guard case .edit(let id) = editor, !noteChange(of: id), canSave(id),
            let record = record(id) else { return }
      let text = editedText
      let change = CommandMemory.Change.edit(
        id, statement: edited(record).statement, scope: record.scope
      )
      guard await submit(change, done: CommandMemoryCopy.changed),
            editor == .edit(id) else { return }
      // Typed on while it was being saved: the field stays, over the text that is saved now.
      if editedText == text { return closeEditor() }
      editBase = self.record(id)
      changedMeanwhile = nil
    }
  }

  /// Limits a memory to one app or uses it everywhere. The place it already has is no change.
  func use(_ id: UUID, in scope: CommandMemory.Scope) async {
    await inOrder { [self] in
      guard let record = record(id) else {
        return report(missing)
      }
      guard record.scope != scope || record.exceptedApp != nil else { return }
      let change = CommandMemory.Change.edit(
        id, statement: record.preference.statement, scope: scope
      )
      // The row goes to another group, so the keyboard goes there with it.
      if await submit(change, done: CommandMemoryCopy.changed), editor == nil { focus(id) }
    }
  }

  /// "Use now" and "Use again". The store has no edit that only changes a status, so the memory
  /// is said again under its own ID. That keeps its pin and drops its examples until Undo.
  func useAsIs(_ id: UUID) async {
    await inOrder { [self] in
      guard let record = record(id) else {
        return report(missing)
      }
      // A second press, after the first one was saved.
      guard status(of: record) != .active else { return }
      // Also when nothing opens: it would take the keyboard. A form for a new memory can stay.
      guard !hasUnfinishedEdit || leaveEditor() else { return }
      if editor != .use(id), !effects(ofUsing: record).isEmpty {
        guard leaveEditor() else { return }
        rememberOrder()
        editor = .use(id)
        return
      }
      guard await submit(
        .say(record.preference, record.scope, id: id),
        done: CommandMemoryCopy.usedAsIs(hadExamples: !record.evidence.isEmpty)
      ) else { return }
      if editor == .use(id) { closeEditor() } else if editor == nil { focus(id) }
    }
  }

  func togglePin(_ id: UUID) async {
    await inOrder { [self] in
      guard let record = record(id) else {
        return report(missing)
      }
      await submit(.pin(id, !record.pinned), done: nil)
    }
  }

  /// The question stays, disabled, until its deletion is finished or has failed with a notice.
  func confirm() async {
    guard let asked = confirmation, !isConfirming else { return }
    isConfirming = true
    await inOrder { [self] in
      defer { isConfirming = false }
      switch asked {
      case .delete(let shown):
        if let now = record(shown.id), now.preference != shown.preference {
          // Not the text that was agreed to: ask about this one.
          confirmation = .delete(now)
          return
        }
        if await submit(.delete(shown.id), done: CommandMemoryCopy.deleted) {
          if openRow == shown.id { openRow = nil }
          if editor == .edit(shown.id) || editor == .use(shown.id) { clearEditor() }
        }
        closeConfirmation()
      case .everything:
        await deleteEverything()
        confirmation = nil
      }
    }
  }

  func undo() async {
    await inOrder { [self] in
      guard case .undo(let change) = notice?.action, let store = library.store else { return }
      rememberOrder()
      do {
        let result = try await store.undo(change).value
        report(.init(text: result == .undone
          ? CommandMemoryCopy.undone : CommandMemoryCopy.cannotUndo))
        followRow()
      } catch {
        report(failure(error, retrying: .undo(change)))
      }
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

  /// One action after the other, each judged by what is there when its turn comes.
  private func inOrder(_ action: @escaping @MainActor () async -> Void) async {
    let previous = tail
    pending += 1
    let task = Task {
      await previous?.value
      await action()
      pending -= 1
      reconcile()
    }
    tail = task
    await task.value
  }

  /// A failure shows in the store's status, which the page puts at its top.
  private func deleteEverything() async {
    guard let store = library.store else { return }
    openRow = nil
    notice = nil
    draft = CommandMemoryDraft()
    clearEditor()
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
    do {
      let result = try await store.submit(
        change, at: services.now(), calendar: services.calendar()
      ).value
      switch result {
      case .applied(let id):
        notice = nil
        if let done {
          report(.init(text: done, action: change.canBeUndone ? .undo(id) : nil))
        }
        return true
      case .unchanged: report(.init(text: CommandMemoryCopy.nothingChanged))
      case .invalid: report(.init(text: CommandMemoryCopy.invalid, isProblem: true))
      case .full: report(.init(text: CommandMemoryCopy.full, isProblem: true))
      case .missing: report(.init(text: CommandMemoryCopy.missing, isProblem: true))
      case .occupied: report(occupied(change))
      }
    } catch {
      report(failure(error))
    }
    return false
  }

  /// Until a change from elsewhere has been read there is nothing to find.
  private var missing: Notice {
    Notice(
      text: status == .stale ? CommandMemoryCopy.changedElsewhere : CommandMemoryCopy.missing,
      isProblem: true
    )
  }

  /// After a change from elsewhere the store can undo nothing. After any other failure it still
  /// can, so the button stays.
  private func failure(_ error: Error, retrying action: Notice.Action? = nil) -> Notice {
    // The library may have read the file again before the error arrives here.
    if (error as? CocoaError)?.code == .fileWriteFileExists || status == .stale {
      return Notice(text: CommandMemoryCopy.changedElsewhere, isProblem: true)
    }
    return Notice(text: CommandMemoryCopy.saveFailed, action: action, isProblem: true)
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
