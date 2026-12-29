import Foundation

/// The ways one insertion tried, for its `[Insertion]` log line. It takes no strings, so no text,
/// window title or app name can get into the log.
struct InsertionTrace {
  enum Ending: Equatable {
    case ok, notFound, declined, notTrusted, failed
    /// The number Accessibility or AppleScript gave.
    case error(Int)

    fileprivate var label: String {
      if case .error(let number) = self { return "error\(number)" }
      return "\(self)"
    }
  }

  struct Attempt: Equatable {
    let method: DictationPasteMethod
    let ending: Ending
    let seconds: TimeInterval
  }

  private(set) var attempts: [Attempt] = []

  mutating func add(_ method: DictationPasteMethod, _ ending: Ending, seconds: TimeInterval) {
    attempts.append(Attempt(method: method, ending: ending, seconds: seconds))
  }

  /// `number` counts the insertions since launch. Two insertions of one dictation show as two lines
  /// close together, two ways within one insertion as two tries, and a second copy of the app as
  /// `runningCopies=2`.
  func line(
    number: Int, result: DictationPasteMethod, sinceLast: TimeInterval?, copies: Int
  ) -> String {
    let tries = attempts.map { "\($0.method.rawValue):\($0.ending.label):\(Self.ms($0.seconds))ms" }
    return "[Insertion] number=\(number) result=\(result.rawValue) "
      + "tries=\(tries.isEmpty ? "-" : tries.joined(separator: ",")) "
      + "sinceLastMs=\(sinceLast.map { "\(Self.ms($0))" } ?? "-") runningCopies=\(copies)"
  }

  private static func ms(_ seconds: TimeInterval) -> Int { Int((seconds * 1_000).rounded()) }
}
