import Foundation

/// Has an app describe its windows through Accessibility for as long as one opening of a session
/// needs it, and takes that back afterwards. All of them work through one queue, so what one
/// takes back can never undo what the next one has just asked for.
final class CommandExposure: @unchecked Sendable {
  enum Answer {
    /// The app cannot be asked, so there is nothing to wait for.
    case unsupported
    /// The app describes its windows, in a moment. `undo` takes that back; nil when it stays.
    case asked(undo: (@Sendable () -> Void)?)
  }

  private static let queue = DispatchQueue(
    label: "com.wonderwhisper.command.exposure", qos: .userInitiated
  )
  // All only on the queue.
  private var undo: (@Sendable () -> Void)?
  private var isOver = false
  /// Those with something to take back.
  private static var open: [ObjectIdentifier: CommandExposure] = [:]

  /// False when there is nothing to wait for: the app cannot be asked, or this ended already.
  func ask(_ request: () -> Answer) -> Bool {
    Self.queue.sync {
      guard !isOver, case .asked(let undo) = request() else { return false }
      if let undo {
        self.undo = undo
        Self.open[ObjectIdentifier(self)] = self
      }
      return true
    }
  }

  var hasEnded: Bool { Self.queue.sync { isOver } }

  func end() { Self.queue.async { self.finish() } }

  /// Leaves no app as a session put it. Returns once that is done.
  static func endAllForQuit() {
    queue.sync { open.values.forEach { $0.finish() } }
  }

  private func finish() {
    isOver = true
    undo?()
    undo = nil
    Self.open[ObjectIdentifier(self)] = nil
  }
}
