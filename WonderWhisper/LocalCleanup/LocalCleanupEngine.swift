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
