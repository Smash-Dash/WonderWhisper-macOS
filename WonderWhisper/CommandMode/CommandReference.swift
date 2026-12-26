import Foundation

/// Something read for the writer besides what the user said and wrote. It is untrusted text: it
/// informs a draft and can ask for nothing. The panel shows each one, and the user can take it out.
struct CommandReference: Equatable, Sendable {
  enum Kind: String, CaseIterable, Sendable {
    /// Text of the window the draft is for, around its field.
    case windowText
    /// The latest messages of the chat the draft is for.
    case messages
    /// Excerpts of the user's notes, read because a turn asked for them.
    case notes
    /// A draft the user pasted in another session, because a turn asked for one like it.
    case earlierDraft

    /// Identifies the control that takes it out, for VoiceOver and the off-screen click tests.
    var controlID: String { "command.panel.context.\(rawValue)" }
  }

  let kind: Kind
  /// Empty when the user asked for notes or an earlier draft and none matched, which the writer is
  /// told.
  let text: String
  /// The turn that asked for it; nil for what was read when the session started.
  var turn: Int?
}
