import Foundation

/// The form of an answer of the model inside the app, never its words or lines: a stray end tag, a
/// bracket missing in the scope, and the reading that its short rules do not ask for. An answer
/// that is wrong in any other way is for `CommandAnswerResolver` to refuse.
struct CommandLocalAnswer {
  let hasDraft: Bool

  func repaired(_ raw: String) -> String {
    var answer = raw
    for tag in ["DRAFT", "EDIT"] where !answer.contains("<\(tag)") {
      answer = answer.replacingOccurrences(of: "</\(tag)>", with: "")
    }
    // "<SCOPE all</SCOPE>"
    answer = answer.replacing(#/<SCOPE ?(all|none|b\d[b\d, +-]*)</SCOPE>/#) { "<SCOPE>\($0.output.1)</SCOPE>" }
    guard !answer.contains("<READING>") else { return answer }
    // A mixed turn: words to protect or remember count only when the answer marks them.
    let isText = !hasDraft && !answer.contains("<REMEMBER>") && !answer.contains("<LOCK")
    return "<READING>\(isText ? "content" : "mixed")</READING>\n" + answer
  }
}
