import Foundation

/// Has an app describe its windows through Accessibility for as long as one opening of a session
/// needs it, and takes that back afterwards. All of them work through one line, so what one
/// takes back can never undo what the next one has just asked for.
final class CommandExposure: @unchecked Sendable {
  enum Answer {
    /// The app cannot be asked, so there is nothing to wait for.
    case unsupported
    /// The app describes its windows, in a moment. `undo` takes that back; nil when it stays.
    case asked(undo: (@Sendable () -> Void)?)
  }

  /// What the exposures of one run of the app share. Everything in it only on its queue.
  final class Line: @unchecked Sendable {
    static let live = Line()
    fileprivate let queue = DispatchQueue(
      label: "com.wonderwhisper.command.exposure", qos: .userInitiated
    )
    /// Those with something to take back.
    fileprivate var open: [ObjectIdentifier: CommandExposure] = [:]
    fileprivate var isQuitting = false

    /// Returns once every end asked for so far has been carried out.
    func settle() { queue.sync {} }

    /// Leaves no app as a session put it, and has none asked again. Returns once that is done.
    func endAllForQuit() {
      queue.sync {
        isQuitting = true
        open.values.forEach { $0.finish() }
      }
    }
  }

  private let line: Line
  // Both only on the line's queue.
  private var undo: (@Sendable () -> Void)?
  private var isOver = false

  init(line: Line = .live) { self.line = line }

  /// False when there is nothing to wait for: the app cannot be asked, this ended already, or
  /// WonderWhisper is quitting.
  func ask(_ request: () -> Answer) -> Bool {
    line.queue.sync {
      guard !isOver, !line.isQuitting, case .asked(let undo) = request() else { return false }
      if let undo {
        self.undo = undo
        line.open[ObjectIdentifier(self)] = self
      }
      return true
    }
  }

  var hasEnded: Bool { line.queue.sync { isOver } }

  /// Returns once what other sessions asked for has been taken back, so that an app is not read
  /// that is about to tell nothing any more. Not on the main thread: an app may answer slowly.
  func waitForEarlierEnds() { line.settle() }

  func end() { line.queue.async { self.finish() } }

  fileprivate func finish() {
    isOver = true
    undo?()
    undo = nil
    line.open[ObjectIdentifier(self)] = nil
  }
}
