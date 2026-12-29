import Foundation

#if canImport(MLXLLM)
import MLX
import MLXLLM
import MLXLMCommon
import MLXNN
import Tokenizers

/// Hugging Face's tokenizer behind the one protocol MLX asks for.
private struct LocalCleanupTokenizer: MLXLMCommon.Tokenizer {
  let base: any Tokenizers.Tokenizer

  func encode(text: String, addSpecialTokens: Bool) -> [Int] {
    base.encode(text: text, addSpecialTokens: addSpecialTokens)
  }
  func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
    base.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
  }
  func convertTokenToId(_ token: String) -> Int? { base.convertTokenToId(token) }
  func convertIdToToken(_ id: Int) -> String? { base.convertIdToToken(id) }
  var bosToken: String? { base.bosToken }
  var eosToken: String? { base.eosToken }
  var unknownToken: String? { base.unknownToken }

  func applyChatTemplate(
    messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
    additionalContext: [String: any Sendable]?
  ) throws -> [Int] {
    throw MLXLMCommon.TokenizerError.missingChatTemplate
  }
}

private struct LocalCleanupTokenizerLoader: MLXLMCommon.TokenizerLoader {
  func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
    LocalCleanupTokenizer(base: try await AutoTokenizer.from(modelFolder: directory))
  }
}

/// A language model loaded with MLX. Not thread-safe: only the shared MLX queue touches it.
final class LocalCleanupMLXEngine: LocalCleanupEngine {
  /// Buffers MLX may keep for the next step. Without a limit it held gigabytes.
  private static let poolBytes = 512 << 20
  /// Words guessed ahead from the dictation and checked in one run of the model.
  private static let ahead = 6
  private static let chunk = 512

  private var context: ModelContext?
  private let stopTokens: Set<Int>
  /// What the model has read, and the tokens that is. The next request keeps the part they share.
  private var cache: [KVCache] = []
  private var readTokens: [Int] = []

  init(context: ModelContext, stopTokens: [String]) {
    self.context = context
    self.stopTokens = context.configuration.eosTokenIds
      .union(stopTokens.compactMap { context.tokenizer.convertTokenToId($0) })
  }

  func read(_ start: String) throws {
    guard let context else { throw LocalCleanupError.notDownloaded }
    try withPool {
      try read(context.tokenizer.encode(text: start, addSpecialTokens: false), with: context)
      eval(cache.flatMap { $0.innerState() })
    }
  }

  func generate(
    _ prompt: LocalCleanupPromptText, shouldStop: (Int) -> Bool
  ) throws -> LocalCleanupOutput {
    guard let context else { throw LocalCleanupError.notDownloaded }
    let started = ContinuousClock.now
    func elapsed() -> Double { Double((ContinuousClock.now - started) / .microseconds(1)) / 1_000 }

    var timings = LocalCleanupTimings()
    let tokens = context.tokenizer.encode(text: prompt.conversation, addSpecialTokens: false)
    guard let last = tokens.last else { throw LocalCleanupError.emptyAnswer }
    timings.promptTokens = tokens.count

    var answer = Answer(guide: copyGuide(for: prompt.dictation))
    let finished = try withPool {
      timings.reusedTokens = try read(Array(tokens.dropLast()), with: context)
      let finished = write(
        &answer, after: last, model: context.model, tokenizer: context.tokenizer,
        maxTokens: prompt.maxTokens, shouldStop: shouldStop,
        onFirst: { timings.firstTokenMilliseconds = elapsed() })
      // A step may still be running: let it end before the next call.
      Stream().synchronize()
      return finished
    }
    (timings.steps, timings.guessed, timings.accepted) = (answer.steps, answer.guessed, answer.accepted)
    timings.outputTokens = answer.tokens.count
    if shouldStop(answer.tokens.count) { throw CancellationError() }
    guard finished else { throw LocalCleanupError.unfinished }
    let text = context.tokenizer.decode(tokenIds: answer.tokens, skipSpecialTokens: true)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    timings.totalMilliseconds = elapsed()
    guard !text.isEmpty else { throw LocalCleanupError.emptyAnswer }
    return LocalCleanupOutput(text: text, timings: timings)
  }

  func unload() {
    cache = []
    readTokens = []
    context = nil
  }

  // MARK: - Reading

  private func withPool<Result>(_ work: () throws -> Result) throws -> Result {
    let previousLimit = MLX.Memory.cacheLimit
    MLX.Memory.cacheLimit = Self.poolBytes
    defer {
      MLX.Memory.cacheLimit = previousLimit
      MLX.Memory.clearCache()
    }
    do {
      return try withError(work)
    } catch {
      // What the model has read is no longer known.
      cache = []
      readTokens = []
      throw error
    }
  }

  /// Makes the model have read exactly `tokens`: goes back to where they part from what it has
  /// read before and reads the rest. Returns how many it knew already.
  @discardableResult
  private func read(_ tokens: [Int], with context: ModelContext) throws -> Int {
    let known = zip(readTokens, tokens).prefix { $0 == $1 }.count
    if cache.isEmpty {
      cache = try context.model.newCache(parameters: nil).map {
        guard let window = $0.maxSize else { return $0 }
        return LocalCleanupWindowCache(window: window)
      }
    } else {
      rewind(to: known)
    }
    // Only the stored keys of these tokens are needed, so MLX skips the layers that follow them.
    for start in stride(from: known, to: tokens.count, by: Self.chunk) {
      let part = Array(tokens[start..<min(start + Self.chunk, tokens.count)])
      _ = context.model(MLXArray(part)[.newAxis], cache: cache)
      asyncEval(cache.flatMap { $0.innerState() })
    }
    readTokens = tokens
    return known
  }

  private func rewind(to count: Int) {
    for layer in cache where layer.offset > count { layer.trim(layer.offset - count) }
  }

  /// The dictation as tokens, without the "um"s an answer never repeats.
  private func copyGuide(for source: String) -> LocalCleanupCopyGuide {
    guard let tokenizer = context?.tokenizer else { return LocalCleanupCopyGuide(source: []) }
    let spoken = source.replacingOccurrences(
      of: #"\b(um+|uh+|erm*)\b[,.]?\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
    return LocalCleanupCopyGuide(source: tokenizer.encode(text: spoken, addSpecialTokens: false).map {
      let text = tokenizer.decode(tokenIds: [$0], skipSpecialTokens: false)
      var piece = LocalCleanupCopyGuide.Piece(token: $0, word: LocalCleanupCopyGuide.word(text))
      if let name = tokenizer.convertIdToToken($0) {
        let bare = name.drop { $0 == "▁" }
        let capital = bare.prefix(1).uppercased() + bare.dropFirst()
        piece.lineStart = tokenizer.convertTokenToId(capital)
        piece.sentenceStart = tokenizer.convertTokenToId(name.prefix(name.count - bare.count) + capital)
      }
      return piece
    })
  }

  // MARK: - Writing

  private struct Answer {
    var guide: LocalCleanupCopyGuide
    var tokens: [Int] = []
    var steps = 0
    var guessed = 0
    var accepted = 0
  }

  /// Greedy decoding that checks several guessed tokens in one run of the model. A guess is kept
  /// only when the model would have written the same token itself. Returns whether the answer
  /// came to its end.
  private func write(
    _ answer: inout Answer, after last: Int, model: any LanguageModel,
    tokenizer: any MLXLMCommon.Tokenizer, maxTokens: Int, shouldStop: (Int) -> Bool,
    onFirst: () -> Void
  ) -> Bool {
    func isDone(after tokens: ArraySlice<Int>) -> Bool {
      if answer.steps == 0 { onFirst() }
      answer.steps += 1
      for token in tokens {
        if stopTokens.contains(token) { return true }
        answer.tokens.append(token)
        answer.guide.follow(
          token: token, text: tokenizer.decode(tokenIds: [token], skipSpecialTokens: false))
      }
      return false
    }

    var newest = last
    /// The token after `newest`, already being worked out while there was nothing to guess.
    var queued: MLXArray?
    var singles = 0
    while answer.tokens.count < maxTokens, !shouldStop(answer.tokens.count) {
      let guess = answer.guide.guess(Self.ahead)
      if queued != nil || guess.isEmpty {
        let current = queued ?? argMax(model(MLXArray([newest])[.newAxis], cache: cache)[0], axis: -1)
        queued = nil
        singles += 1
        // One or two single tokens are mostly a changed word: the next step can guess again.
        if guess.isEmpty, singles > 2 {
          let next = argMax(model(current[.newAxis], cache: cache)[0], axis: -1)
          asyncEval(next)
          queued = next
        }
        newest = current.item(Int.self)
        if isDone(after: [newest]) { return true }
      } else {
        singles = 0
        let logits = model(MLXArray([newest] + guess)[.newAxis], cache: cache)
        let answers = argMax(logits[0], axis: -1).asArray(Int32.self).map(Int.init)
        let right = zip(guess, answers).prefix { $0 == $1 }.count
        answer.guessed += guess.count
        answer.accepted += right
        answer.guide.noteGuess(right: right)
        if isDone(after: answers[...right]) { return true }
        if right < guess.count { cache.forEach { $0.trim(guess.count - right) } }
        newest = answers[right]
      }
    }
    return false
  }
}

struct LocalCleanupMLXLoader: LocalCleanupEngineLoader {
  func load(directory: URL, model: LocalCleanupModel) throws -> LocalCleanupEngine {
    let box = LoadBox()
    let done = DispatchSemaphore(value: 0)
    Task.detached(priority: .userInitiated) {
      do {
        let context = try await LLMModelFactory.shared.load(
          from: directory, using: LocalCleanupTokenizerLoader())
        box.result = .success(context)
      } catch {
        box.result = .failure(error)
      }
      done.signal()
    }
    done.wait()
    guard let result = box.result else { throw LocalCleanupError.notDownloaded }
    return LocalCleanupMLXEngine(context: try result.get(), stopTokens: model.stopTokens)
  }

  func clearCache() { MLX.Memory.clearCache() }

  private final class LoadBox: @unchecked Sendable {
    var result: Result<ModelContext, Error>?
  }
}
#endif
