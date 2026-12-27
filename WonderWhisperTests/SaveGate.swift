import Foundation

/// Stands before each save of a `CommandMemoryStore`: holds it, or makes it fail.
@MainActor
final class SaveGate {
  var isClosed = false {
    didSet {
      guard !isClosed else { return }
      waiting.forEach { $0.resume() }
      waiting = []
    }
  }
  var failure: CocoaError.Code?
  private var waiting: [CheckedContinuation<Void, Never>] = []
  var holdsASave: Bool { !waiting.isEmpty }

  func pass() async throws {
    if isClosed { await withCheckedContinuation { waiting.append($0) } }
    if let failure { throw CocoaError(failure) }
  }
}
