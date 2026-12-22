import Foundation
import Testing
@testable import WonderWhisper

/// Reading the answer out of its `<OUTPUT>` wrapper when a model gets the wrapper wrong, and
/// refusing a one-piece answer the provider gave up on.
struct OutputTagExtractionTests {
  private func extract(_ response: String) -> String {
    OpenRouterLLMProvider.extractFormattedText(from: response, dictationInput: nil)
  }

  /// A closing tag before the opening one used to build a reversed range and crash the app.
  @Test func reversedTagsNeverTrap() {
    #expect(extract("</OUTPUT>hello<OUTPUT>") == "hello")
    #expect(extract("</output>hello<output>") == "hello")
    #expect(extract("</FORMATTED_TEXT>hello<FORMATTED_TEXT>") == "hello")
    #expect(extract("</OUTPUT><OUTPUT>") == "")
  }

  @Test func aStrayClosingTagBeforeTheAnswerIsSkipped() {
    #expect(extract("</OUTPUT>noise<OUTPUT>real answer</OUTPUT>") == "real answer")
    #expect(extract("</FORMATTED_TEXT>x<FORMATTED_TEXT>real answer</FORMATTED_TEXT>") == "real answer")
  }

  @Test func anUnclosedWrapperIsNotPasted() {
    #expect(extract("<OUTPUT>hello there") == "hello there")
    #expect(extract("\n<OUTPUT>\nhello there\n") == "hello there")
    #expect(extract("hello there</OUTPUT>") == "hello there")
  }

  @Test func completeAndUntaggedAnswersAreReadAsBefore() {
    #expect(extract("<OUTPUT> one </OUTPUT> trailing") == "one")
    #expect(extract("<OUTPUT>one</OUTPUT><OUTPUT>two</OUTPUT>") == "one")
    #expect(extract("  no tags \n") == "  no tags \n")
    // A tag the user talks about is part of the text.
    #expect(extract("Write the <OUTPUT> tag first.") == "Write the <OUTPUT> tag first.")
  }

  // MARK: - finish_reason

  private func body(_ choice: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["choices": [choice]])
  }

  @Test func anAnswerThatEndedInAnErrorIsNeverUsed() throws {
    let failed: [[String: Any]] = [
      ["index": 0, "message": ["role": "assistant", "content": "half an ans"], "finish_reason": "error"],
      // Neither of these fits the typed response, so the lenient path reads them.
      ["message": ["content": "half an ans"], "finish_reason": "error"],
      ["index": 0, "message": ["role": "assistant", "content": NSNull()], "finish_reason": "error"]
    ]
    for choice in failed {
      let data = try body(choice)
      let error = #expect(throws: ProviderError.self) {
        try OpenRouterLLMProvider.decodeContent(from: data)
      }
      guard case .http(let status, _)? = error else {
        Issue.record("expected an HTTP error, got \(String(describing: error))")
        continue
      }
      #expect(status == 502)
    }
  }

  @Test func otherFinishReasonsAreAnswers() throws {
    for reason in ["stop", "length"] {
      let data = try body([
        "index": 0, "message": ["role": "assistant", "content": "<OUTPUT>Done.</OUTPUT>"],
        "finish_reason": reason
      ])
      #expect(try OpenRouterLLMProvider.decodeContent(from: data) == "Done.")
    }
  }
}
