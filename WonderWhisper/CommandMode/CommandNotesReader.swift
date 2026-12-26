import Foundation

/// Finds the user's Obsidian notes that go with a turn that asked for them. Uses the same
/// read-only search as the Ask tab of a meeting, with smaller limits.
struct CommandNotesReader: Sendable {
  static let timeLimit: TimeInterval = 1.5

  let vaultPath: String
  var limits = MeetingAskVault.Limits(
    maxFiles: 5_000, maxFileBytes: 500_000, maxTotalBytes: 40_000_000, maxResults: 3,
    excerptCharacters: 1_500
  )

  /// Words of the request itself, which every other note has too.
  private static let asking: Set<String> = [
    "check", "search", "use", "using", "consult", "find", "pull", "read", "look", "according",
    "based", "obsidian", "vault", "insert", "add", "include", "write", "reply", "email", "message",
    "please", "put", "give"
  ]

  /// Empty when nothing matches or it takes too long: the writer then knows there is nothing.
  func read(
    for turn: String, timeLimit: TimeInterval = CommandNotesReader.timeLimit
  ) async -> String {
    let question = MeetingAskVault.terms(in: turn).filter { !Self.asking.contains($0) }
      .joined(separator: " ")
    let excerpts = try? await CommandTimeLimit.run(timeLimit) {
      try MeetingAskVault(rootPath: vaultPath, limits: limits).search(question: question)
    }
    return (excerpts ?? []).map { "\($0.title):\n\($0.excerpt)" }.joined(separator: "\n\n")
  }
}
