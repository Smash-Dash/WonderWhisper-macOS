import Foundation

/// The form of an answer of the model inside the app, never its words or lines: a stray end tag
/// and a bracket missing in the scope. An answer that is wrong in any other way is for
/// `CommandAnswerResolver` to refuse.
enum CommandLocalAnswer {
  static func repaired(_ raw: String) -> String {
    var answer = raw
    for tag in ["DRAFT", "EDIT"] where !answer.contains("<\(tag)") {
      answer = answer.replacingOccurrences(of: "</\(tag)>", with: "")
    }
    // "<SCOPE all</SCOPE>"
    return answer.replacing(#/<SCOPE ?(all|none|b\d[b\d, +-]*)</SCOPE>/#) {
      "<SCOPE>\($0.output.1)</SCOPE>"
    }
  }
}
