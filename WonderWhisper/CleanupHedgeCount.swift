import Foundation
import OSLog

/// Counts the second requests of dictation cleanups since the app was opened. After each cleanup
/// one line says how many there were: `[LLMHedge] cleanups=40 hedges=2 won=1`.
final class CleanupHedgeCount: @unchecked Sendable {
  static let shared = CleanupHedgeCount()

  private let lock = NSLock()
  private var cleanups = 0
  private var hedges = 0
  private var won = 0

  @discardableResult
  func note(_ report: ChatStreamReport) -> String {
    let line = lock.withLock {
      cleanups += 1
      if report.hedged { hedges += 1 }
      if report.hedgeWon { won += 1 }
      return "[LLMHedge] cleanups=\(cleanups) hedges=\(hedges) won=\(won)"
    }
    os_log("%{public}@", log: OpenRouterHTTPClient.log, type: .default, line)
    return line
  }
}
