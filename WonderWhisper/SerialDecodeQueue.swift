import Foundation

/// Lets one decode at a time into an engine, in the order they were asked for, whoever asks. A
/// decode whose task is cancelled while it waits leaves the queue and never starts; one that is
/// running keeps its place until it has really ended.
final class SerialDecodeQueue: @unchecked Sendable {
  private let lock = NSLock()
  private var isBusy = false
  private var waiting: [(id: UUID, turn: CheckedContinuation<Bool, Never>)] = []

  /// Decodes waiting for their turn.
  var waitingCount: Int { lock.withLock { waiting.count } }

  func run<Value>(_ decode: () async throws -> Value) async throws -> Value {
    guard await takeTurn() else { throw CancellationError() }
    defer { endTurn() }
    try Task.checkCancellation()
    return try await decode()
  }

  /// False when the task was cancelled first.
  private func takeTurn() async -> Bool {
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { (turn: CheckedContinuation<Bool, Never>) in
        let answer = lock.withLock { () -> Bool? in
          // Checked under the lock: a later cancellation finds this one in the queue.
          if Task.isCancelled { return false }
          guard isBusy else {
            isBusy = true
            return true
          }
          waiting.append((id, turn))
          return nil
        }
        if let answer { turn.resume(returning: answer) }
      }
    } onCancel: {
      let turn = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return nil }
        return waiting.remove(at: index).turn
      }
      turn?.resume(returning: false)
    }
  }

  private func endTurn() {
    let next = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
      guard !waiting.isEmpty else {
        isBusy = false
        return nil
      }
      return waiting.removeFirst().turn
    }
    next?.resume(returning: true)
  }
}
