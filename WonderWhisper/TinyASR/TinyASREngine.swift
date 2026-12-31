import Foundation

/// A loaded pack. Its calls compute on the calling thread for as long as they take, so they
/// belong on a queue of their own (`TinyASRWork`), never on the main thread or an actor.
protocol TinyASREngine: Sendable {
  func makeSession(language: String, bias: TinyASRBias) throws -> any TinyASRLiveSession
  /// The words of finished audio. Asks `isCancelled` between pieces. `isGreedy` leaves out the
  /// beam search, and the bias with it.
  func words(
    in samples: [Float], language: String, bias: TinyASRBias, isGreedy: Bool,
    isCancelled: () -> Bool
  ) throws -> [TinyASRWord]
}

/// One live recognition. Used by one thread at a time.
protocol TinyASRLiveSession: AnyObject {
  /// Takes effect with the next pass over the sentence that is still open.
  func setBias(_ bias: TinyASRBias)
  func push(_ samples: [Float]) throws -> [TinyASREvent]
  /// The last events. The session takes no more audio.
  func finish() throws -> [TinyASREvent]
}
