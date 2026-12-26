import Foundation

/// What the writer may know about the place the draft is for. Read once, when the session starts.
struct CommandContext: Equatable, Sendable {
  var appName: String?
  var fieldText: String?
  var fieldCursor: Int?
  var screenTerms: String?
  var clipboardText: String?
  var vocabulary: String?
}
