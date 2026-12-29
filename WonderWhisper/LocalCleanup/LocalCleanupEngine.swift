import Foundation

/// One request to the model: the whole conversation, and the dictation its answer mostly repeats.
struct LocalCleanupPromptText: Equatable, Sendable {
  let conversation: String
  let dictation: String
  let maxTokens: Int
}

struct LocalCleanupTimings: Equatable, Sendable {
  var promptTokens = 0
  /// Tokens of the prompt that were already read for an earlier dictation or at recording start.
  var reusedTokens = 0
  var outputTokens = 0
  var firstTokenMilliseconds = 0.0
  var totalMilliseconds = 0.0
  /// Runs of the model for the answer, tokens guessed ahead and guesses that were right.
  var steps = 0
  var guessed = 0
  var accepted = 0
}

struct LocalCleanupOutput: Equatable, Sendable {
  let text: String
  let timings: LocalCleanupTimings
}

enum LocalCleanupError: LocalizedError, Equatable {
  case notDownloaded
  case unsupported
  case dictationOnly
  case unfinished
  case emptyAnswer
  case timedOut
  case damagedDownload(String)
  case doubtful(LocalCleanupGuard.Finding)

  var errorDescription: String? {
    switch self {
    case .notDownloaded:
      return "The private clean-up model isn't downloaded yet. Download it in Settings → Models."
    case .unsupported: return "This Mac can't run the private clean-up model."
    case .dictationOnly: return "The private clean-up model works for dictation only."
    case .unfinished: return "The private clean-up model did not finish its answer."
    case .emptyAnswer: return "The private clean-up model returned no text."
    case .timedOut: return "The private clean-up model took too long."
    case .damagedDownload(let file):
      return "The downloaded file \(file) is damaged. Download the model again."
    case .doubtful(let finding):
      return "The private clean-up answer looked wrong (\(finding.rawValue))."
    }
  }
}

/// A loaded clean-up model. Every call runs on the shared MLX queue, never on the Swift
/// cooperative pool. Tests substitute fakes.
protocol LocalCleanupEngine: AnyObject {
  /// Reads the start of a conversation ahead of the request that has the rest.
  func read(_ start: String) throws
  /// `shouldStop` is asked before every run of the model, with the number of tokens written.
  func generate(
    _ prompt: LocalCleanupPromptText, shouldStop: (Int) -> Bool
  ) throws -> LocalCleanupOutput
  func unload()
}

protocol LocalCleanupEngineLoader: Sendable {
  func load(directory: URL, model: LocalCleanupModel) throws -> LocalCleanupEngine
  func clearCache()
}
