import Foundation
import Observation

/// The list of earlier sessions in the panel: whether it is open, what is in it and which row the
/// keys are on. Nothing is read before the user opens it.
@MainActor
@Observable
final class CommandRecentSessions {
  private(set) var isOpen = false
  /// Nil while the files are being read, which takes a moment the first time.
  private(set) var rows: [CommandSessionSummary]?
  private(set) var selection = 0
  /// One that was just chosen could not be opened, because it is gone from History.
  private(set) var hasFailed = false
  /// Nil where no sessions are kept.
  @ObservationIgnored private let archive: CommandSessionArchive?
  @ObservationIgnored private var reading: Task<Void, Never>?

  init(archive: CommandSessionArchive?) { self.archive = archive }

  var isAvailable: Bool { archive != nil }
  var selected: CommandSessionSummary? {
    guard let rows, rows.indices.contains(selection) else { return nil }
    return rows[selection]
  }

  /// `current` is the session on screen, which the list leaves out.
  func open(without current: UUID) {
    guard let archive else { return }
    isOpen = true
    hasFailed = false
    selection = 0
    reading?.cancel()
    reading = Task {
      let all = await archive.list()
      guard !Task.isCancelled, isOpen else { return }
      rows = all.filter { $0.id != current }
    }
  }

  func close() {
    reading?.cancel()
    isOpen = false
    rows = nil
  }

  func select(_ index: Int) {
    guard let rows, rows.indices.contains(index) else { return }
    selection = index
  }

  func move(by step: Int) { select(selection + step) }

  /// The session to show; nil when it has gone from History meanwhile. The list then stays.
  func load(_ id: UUID) async -> CommandStoredSession? {
    let stored = await archive?.session(id)
    guard isOpen else { return nil }
    if stored == nil {
      rows?.removeAll { $0.id == id }
      selection = min(selection, max(0, (rows?.count ?? 0) - 1))
      hasFailed = true
    }
    return stored
  }
}
