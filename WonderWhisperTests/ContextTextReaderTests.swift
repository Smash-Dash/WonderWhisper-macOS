import ApplicationServices
import Foundation
import Testing
@testable import WonderWhisper

/// The focused field is read as a window around the cursor, never as a whole document unless
/// the app offers nothing else, and the cursor stays where it was in the text.
struct ContextTextReaderTests {
  private static let document = (0..<20_000).map { String(format: "%04d|", $0 % 10_000) }.joined()

  private static func reader(_ element: ScriptedAXElement) -> ContextTextReader {
    ContextTextReader(
      application: ScriptedAXElement.app(focusing: element),
      windowNumber: ScriptedAXElement.ordinaryWindow,
      gate: ContextPrivacyGate(isSecureInputOn: { false })
    )
  }

  private static func before(_ field: ActiveTextFieldContext) -> Substring? {
    guard let cursor = field.cursorLocation else { return nil }
    return field.text[..<String.Index(utf16Offset: cursor, in: field.text)]
  }

  @Test func onlyTheTextAroundTheCursorIsFetched() throws {
    let element = ScriptedAXElement()
    element.setText(Self.document, caret: 50_005)
    let field = try #require(Self.reader(element).activeTextField())

    #expect(element.askedRanges.count == 1)
    #expect(element.askedRanges.first?.location == 48_005)
    #expect(element.askedRanges.first?.length == 3_000)
    #expect(!element.askedAttributes.contains(kAXValueAttribute))
    #expect(field.text.utf16.count == 3_000)
    #expect(Self.before(field)?.hasSuffix("|0000|") == true)
    #expect(field.cursorLocation == 2_000)
    let prompt = PromptBuilder.buildUserMessage(
      transcription: "x", selectedText: nil, activeTextField: field.text,
      activeTextFieldCursor: field.cursorLocation, appName: nil, screenContents: nil,
      customVocabulary: nil
    )
    #expect(prompt.contains("|9999|0000|<CURSOR/>0001|"))
  }

  @Test func theWholeValueIsReadOnlyWhenRangesAreUnsupportedAndCutTheSameWay() throws {
    let bounded = ScriptedAXElement()
    bounded.setText(Self.document, caret: 50_005)
    let whole = ScriptedAXElement()
    whole.setText(Self.document, caret: 50_005, supportsRanges: false)

    let field = try #require(Self.reader(whole).activeTextField())
    #expect(whole.askedRanges.count == 1)
    #expect(whole.askedAttributes.contains(kAXValueAttribute))
    #expect(field == Self.reader(bounded).activeTextField())

    // A hung app is not asked for its whole document next.
    let hung = ScriptedAXElement()
    hung.setText(Self.document, caret: 50_005, supportsRanges: false)
    hung.rangeError = .cannotComplete
    #expect(Self.reader(hung).activeTextField() == nil)
    #expect(!hung.askedAttributes.contains(kAXValueAttribute))
  }

  @Test func theWindowStaysInsideTheDocument() {
    func window(_ caret: Int?, _ count: Int?) -> [Int]? {
      ContextTextReader.window(caret: caret, count: count).map { [$0.location, $0.length] }
    }
    #expect(window(0, 10_000) == [0, 1_000])
    #expect(window(5, 11) == [0, 11])
    #expect(window(10_000, 10_000) == [8_000, 2_000])
    #expect(window(5_000, 10_000) == [3_000, 3_000])
    // Cursor unknown or impossible: the end of the document.
    #expect(window(nil, 10_000) == [7_000, 3_000])
    #expect(window(-1, 10_000) == [7_000, 3_000])
    #expect(window(NSNotFound, 10_000) == [7_000, 3_000])
    #expect(window(10_001, 10_000) == [7_000, 3_000])
    // No count: only the text before the cursor is sure to exist.
    #expect(window(500, nil) == [0, 500])
    #expect(window(nil, nil) == nil)
    #expect(window(NSNotFound, nil) == nil)
  }

  /// Apps report any number as an offset. None of them may overflow, and one that the document
  /// cannot have is no cursor.
  @Test func impossibleOffsetsNeverOverflow() {
    let atTheEnd = CFRange(location: 7_000, length: 3_000)
    let text = String(repeating: "a", count: 10_000)
    for caret in [Int.max, Int.max - 1, Int.min, Int.min + 1, -1, 10_001] {
      let window = ContextTextReader.window(caret: caret, count: 10_000)
      #expect(window?.location == 7_000 && window?.length == 3_000)
      let cut = ActiveTextFieldContext(text: String(text.suffix(3_000)), cursorLocation: nil)
      #expect(ContextTextReader.excerpt(of: text, caret: caret) == cut)
      #expect(
        ContextTextReader.context(cut.text, from: atTheEnd, caret: caret, count: 10_000) == cut
      )
      for supportsRanges in [true, false] {
        let element = ScriptedAXElement()
        element.setText(text, caret: caret, supportsRanges: supportsRanges)
        #expect(Self.reader(element).activeTextField() == cut)
      }
    }
    // The count is just as unreliable.
    for count in [Int.min, -1] {
      #expect(ContextTextReader.window(caret: nil, count: count) == nil)
      #expect(ContextTextReader.window(caret: 0, count: count) == nil)
    }
    let huge = ContextTextReader.window(caret: Int.max - 1, count: Int.max)
    #expect(huge?.location == Int.max - 2_001 && huge?.length == 2_001)
    #expect(ContextTextReader.window(caret: Int.max - 1, count: nil)?.length == 2_000)
    for (count, expected) in [(Int.min, "Hello "), (Int.max, "Hello Tamsin")] {
      let element = ScriptedAXElement()
      element.setText("Hello Tamsin", caret: 6)
      element.set(kAXNumberOfCharactersAttribute, NSNumber(value: count))
      #expect(
        Self.reader(element).activeTextField()
          == ActiveTextFieldContext(text: expected, cursorLocation: 6)
      )
    }
  }

  @Test func impossibleSelectionRangesReadNothing() {
    for (location, length) in [(Int.max, Int.max), (Int.min, Int.max), (0, Int.min), (-1, 5)] {
      let element = ScriptedAXElement()
      element.setText("Hello Tamsin", caret: nil)
      element.setSelectedRange(location: location, length: length)
      #expect(Self.reader(element).selection().text == nil)
    }
  }

  @Test func aShortFieldIsReadWholeWithItsCursor() {
    let element = ScriptedAXElement()
    element.setText("Hello Tamsin", caret: 6)
    #expect(
      Self.reader(element).activeTextField()
        == ActiveTextFieldContext(text: "Hello Tamsin", cursorLocation: 6)
    )
    let unknown = ScriptedAXElement()
    unknown.setText("Hello Tamsin", caret: nil)
    #expect(
      Self.reader(unknown).activeTextField()
        == ActiveTextFieldContext(text: "Hello Tamsin", cursorLocation: nil)
    )
  }

  /// Offsets are UTF-16, and a cut can fall inside an emoji.
  @Test func theCursorSurvivesACutInsideAnEmoji() throws {
    let text = "x" + String(repeating: "😀", count: 4_000)
    for supportsRanges in [true, false] {
      let element = ScriptedAXElement()
      element.setText(text, caret: 4_003, supportsRanges: supportsRanges)
      let field = try #require(Self.reader(element).activeTextField())
      #expect(!field.text.unicodeScalars.contains("\u{FFFD}"))
      let before = try #require(Self.before(field))
      #expect(before.allSatisfy { $0 == "😀" })
      #expect(before.count == 1_000)
    }

    // A window that starts and ends in the middle of one.
    let halves = "\u{FFFD}" + String(repeating: "a", count: 8) + "\u{FFFD}"
    let window = CFRange(location: 4, length: 10)
    #expect(
      ContextTextReader.context(halves, from: window, caret: 9, count: 20)
        == ActiveTextFieldContext(text: "aaaaaaaa", cursorLocation: 4)
    )
  }

  @Test func anAnswerOfAnotherLengthHasNoCursor() {
    let window = CFRange(location: 0, length: 10)
    #expect(
      ContextTextReader.context("short", from: window, caret: 3, count: 10)
        == ActiveTextFieldContext(text: "short", cursorLocation: nil)
    )
  }

  /// Many slow calls cannot add up: the read stops at its deadline.
  @Test func theWholeReadEndsAtItsDeadline() {
    let group = ScriptedAXElement(role: kAXGroupRole)
    let children = (0..<30).map { _ in ScriptedAXElement(role: kAXGroupRole) }
    group.childElements = children
    var time: TimeInterval = 100
    let reader = ContextTextReader(
      application: ScriptedAXElement.app(focusing: group),
      windowNumber: ScriptedAXElement.ordinaryWindow,
      gate: ContextPrivacyGate(isSecureInputOn: { false }),
      now: {
        time += 0.1
        return time
      }
    )
    #expect(reader.activeTextField() == nil)
    #expect(children.filter { !$0.askedAttributes.isEmpty }.count < 8)
  }

  @Test func theSelectionIsReadDirectlyThenByItsRange() {
    let direct = ScriptedAXElement()
    direct.setText("Hello Tamsin", caret: 6, selected: 6)
    direct.set(kAXSelectedTextAttribute, "Tamsin" as NSString)
    #expect(Self.reader(direct).selection().text == "Tamsin")
    #expect(direct.askedRanges.isEmpty)

    let byRange = ScriptedAXElement()
    byRange.setText("Hello Tamsin", caret: 6, selected: 6)
    #expect(Self.reader(byRange).selection().text == "Tamsin")

    let nothing = ScriptedAXElement()
    nothing.setText("Hello Tamsin", caret: 6)
    let answer = Self.reader(nothing).selection()
    #expect(answer.text == nil && !answer.canFallBack)
  }

  @Test func aBatchedReadTellsValuesFromErrors() throws {
    var error = AXError.attributeUnsupported
    let missing = try #require(AXValueCreate(.axError, &error))
    #expect(LiveContextAXElement.answer(fromBatched: missing).error == .attributeUnsupported)
    #expect(LiveContextAXElement.answer(fromBatched: kCFNull).error == .noValue)
    var range = CFRange(location: 4, length: 2)
    let value = try #require(AXValueCreate(.cfRange, &range))
    let answer = LiveContextAXElement.answer(fromBatched: value)
    #expect(answer.error == .success)
    #expect(answer.range?.location == 4 && answer.range?.length == 2)
    let text = LiveContextAXElement.answer(fromBatched: NSAttributedString(string: "styled"))
    #expect(text.text == "styled")
  }
}
