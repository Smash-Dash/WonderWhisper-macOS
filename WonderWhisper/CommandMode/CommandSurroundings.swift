import Foundation

/// Reads what is around the field while the user is still speaking. The turn takes what is ready
/// when its words have arrived and never waits for the rest.
final class CommandSurroundings: @unchecked Sendable {
  private let lock = NSLock()
  private var reference: CommandReference?
  private var isOver = false
  private(set) var reading: Task<Void, Never>?

  /// `place` is awaited, not read: the selection and the field come first.
  init(
    of target: ContextTarget, in place: @escaping @Sendable () async -> CommandPlace?,
    chat: CommandBeeperReader?,
    windowText: @escaping @Sendable (ContextTarget) -> CommandWindowTextReader.Report
  ) {
    let task = Task.detached(priority: .userInitiated) { [weak self] in
      guard let place = await place(), case .element = place.field, !Task.isCancelled else {
        return
      }
      if let chat {
        switch await chat.read(windowTitle: place.windowTitle) {
        case .messages(let text):
          self?.finish(CommandReference(kind: .messages, text: text))
          return
        case .nothing: return
        case .noClearMatch: break
        }
      }
      guard !Task.isCancelled else { return }
      let report = windowText(target)
      AppLog.dictation.log("\(Self.logLine(report), privacy: .public)")
      if let text = report.text { self?.finish(CommandReference(kind: .windowText, text: text)) }
    }
    lock.withLock { reading = task }
  }

  /// What was read, if it is ready. Ends the reading either way.
  func take() -> CommandReference? {
    cancel()
    return lock.withLock {
      defer { reference = nil }
      return reference
    }
  }

  func cancel() {
    lock.withLock {
      isOver = true
      return reading
    }?.cancel()
  }

  private func finish(_ result: CommandReference) {
    lock.withLock { if !isOver { reference = result } }
  }

  /// Numbers only.
  static func logLine(_ report: CommandWindowTextReader.Report) -> String {
    "[CommandWindowText] chars=\(report.text?.count ?? 0) elements=\(report.elements) "
      + "ms=\(Int((report.seconds * 1_000).rounded()))"
  }
}
