import Foundation

/// How long one turn took from the release of the key, on the monotonic clock. Durations only:
/// the line never carries anything the user said or the writer wrote.
struct CommandTurnTimings: Equatable, Sendable {
  let turn: Int
  var keyUp: TimeInterval
  /// The panel left Listening.
  var panel: TimeInterval?
  var transcript: TimeInterval?
  /// The request went to the writer.
  var request: TimeInterval?
  /// The first words of the draft were shown.
  var firstText: TimeInterval?
  var ready: TimeInterval?
  /// Whether the answer was edits to blocks and not a whole text.
  var isEdit = false
  /// Whether the first answer was refused and it was asked for a second time.
  var isSecondTry = false

  func logLine(outcome: String) -> String {
    let fields = [("panelMs", panel), ("transcriptMs", transcript), ("requestMs", request),
                  ("firstTextMs", firstText), ("readyMs", ready)].map { name, time in
      "\(name)=" + (time.map { "\(Int((($0 - keyUp) * 1_000).rounded()))" } ?? "-")
    }
    let form = ready == nil ? "-" : isEdit ? "edits" : "whole"
    return "[CommandTiming] turn=\(turn) outcome=\(outcome) " + fields.joined(separator: " ")
      + " form=\(form) tries=\(isSecondTry ? 2 : 1)"
  }
}
