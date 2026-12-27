import Foundation

/// What the `[Timing]` line says about work that ran beside another stage. Numbers and fixed
/// words only.
struct DictationOverlapTimings: Sendable, Equatable {
  enum Use: String, Sendable {
    case used
    case redone
  }

  enum Reason: String, Sendable {
    /// It was not quiet soon enough after the release, so nothing was started early.
    case noQuiet
    /// The recording does not prove how quiet its room is, so nothing was started early.
    case noRoom
    /// The tail held more than quiet after the early transcript was taken.
    case sound
    /// The audio after it was not provably whole.
    case unproven
    /// The final cleanup request was not the one sent early.
    case request
    /// The segments could not be used (`segmentFallback` says why).
    case segments
  }

  /// Segments cut while the user was talking.
  var segments: Int?
  var segmentFallback: DictationSegmentSession.Failure?
  var text: Use?
  var llm: Use?
  var reason: Reason?
  /// The stop reaching the controller to the early transcript being started.
  var start: TimeInterval?
  /// The early transcript, from being started to its text.
  var asr: TimeInterval?
  /// The early cleanup request, start to finish. `llm` on the line is only what was waited for.
  var llmRequest: TimeInterval?
}
