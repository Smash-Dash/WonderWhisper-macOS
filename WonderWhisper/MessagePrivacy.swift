import Foundation
import os

/// Whether one Beeper message stays on this Mac, its recording and its text. Private clean-up
/// switches it on, at the start or at any moment before the message is finished, and nothing
/// switches it off again. Each message has its own, which is gone with it.
final class MessagePrivacy: Sendable, Equatable {
  private struct State {
    var isPrivate: Bool
    /// Stops the request that is out, and with it whatever it would send next.
    var stopSending: (@Sendable () -> Void)?
  }

  private let state: OSAllocatedUnfairLock<State>

  init(isPrivate: Bool = false) {
    state = OSAllocatedUnfairLock(initialState: State(isPrivate: isPrivate))
  }

  static func == (left: MessagePrivacy, right: MessagePrivacy) -> Bool { left === right }

  var isPrivate: Bool { state.withLock { $0.isPrivate } }

  func makePrivate() {
    let stop = state.withLock { state in
      state.isPrivate = true
      return state.stopSending
    }
    stop?()
  }

  /// Runs `send`, which sends something of the message off this Mac or to a local server. It is
  /// not started when the message is private, and cancelled, retries included, when it becomes so.
  func whileNotPrivate<T: Sendable>(_ send: @escaping @Sendable () async throws -> T) async throws -> T {
    let sending = state.withLock { state -> Task<T, Error>? in
      guard !state.isPrivate else { return nil }
      let task = Task { try await send() }
      state.stopSending = { task.cancel() }
      return task
    }
    guard let sending else { throw CancellationError() }
    defer { state.withLock { $0.stopSending = nil } }
    return try await withTaskCancellationHandler {
      try await sending.value
    } onCancel: {
      sending.cancel()
    }
  }
}
