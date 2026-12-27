import Foundation

enum CommandTimeLimit {
  /// The result of `work`, or nil when it is not done within `seconds`. The work is cancelled then
  /// and must end by itself, as a request or a read with a deadline of its own does.
  static func run<Result: Sendable>(
    _ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> Result
  ) async throws -> Result? {
    try await withThrowingTaskGroup(of: Result?.self) { group in
      group.addTask { try await work() }
      group.addTask {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        return nil
      }
      defer { group.cancelAll() }
      return try await group.next() ?? nil
    }
  }
}
