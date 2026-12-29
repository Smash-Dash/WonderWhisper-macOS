import AppKit
import Foundation

/// The user's own clipboard while a paste has its text on it. A paste that starts before the
/// last one gave the clipboard back must return what the user had, not the last dictation.
final class BorrowedClipboard: @unchecked Sendable {
  private struct Loan {
    let snapshot: PasteboardSnapshot
    let text: String
    let changeCount: Int

    /// Whether `pb` still has the pasted text. Clipboard managers can raise the count without
    /// changing what is on it.
    func isStillOn(_ pb: NSPasteboard) -> Bool {
      pb.changeCount == changeCount || pb.string(forType: .string) == text
    }
  }

  private let lock = NSLock()
  private var loan: Loan?
  private var number = 0

  /// The clipboard to give back after the next paste: the user's, if the last paste still has it.
  func original(on pb: NSPasteboard = .general) -> PasteboardSnapshot? {
    lock.withLock { loan.flatMap { $0.isStillOn(pb) ? $0.snapshot : nil } }
  }

  /// Notes that `text` replaced `snapshot` on `pb`. Returns the number to give it back with.
  func borrow(_ snapshot: PasteboardSnapshot, for text: String, on pb: NSPasteboard = .general) -> Int {
    lock.withLock {
      loan = Loan(snapshot: snapshot, text: text, changeCount: pb.changeCount)
      number += 1
      return number
    }
  }

  /// Puts the user's clipboard back. Does nothing when a later paste has borrowed it since, or
  /// when the user copied something else.
  func giveBack(_ borrowed: Int, to pb: NSPasteboard = .general) {
    lock.withLock {
      guard borrowed == number, let loan else { return }
      self.loan = nil
      if loan.isStillOn(pb) { loan.snapshot.restore(to: pb) }
    }
  }
}
