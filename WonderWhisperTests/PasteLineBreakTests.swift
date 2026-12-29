import Foundation
import AppKit
import Testing
@testable import WonderWhisper

/// An automatic paste must keep the line breaks a Copy and Command-V keeps (issue #252). Uses a
/// private pasteboard and a text view that is never shown; the general pasteboard is not touched.
@MainActor
struct PasteLineBreakTests {
  private static let formattedText = """
  Things to **buy**:

  - apples
  - pears

  That is all.
  Really.

  1. open it
  2. close it
  """

  @Test(arguments: [
    "First idea here.\n\nSecond idea here.\n\nThird idea here.",
    "Line one\nLine two\nLine three",
    "Para one\nstill one\n\nPara two",
    "Just one line, 5 * 3 < 2 * 9 & so on."
  ])
  func textWithoutFormattingPastesExactlyLikeCopy(_ text: String) {
    let item = InsertionService.pasteboardItem(for: text, formatted: true)
    #expect(item.string(forType: .string) == text)
    #expect(item.data(forType: .html) == nil)
    #expect(Self.pasted(text, into: "") == text)
    #expect(Self.pasted(text, into: "Before ") == "Before " + text)
    #expect(Self.pasted(text, into: "Before OLD", replacing: "OLD") == "Before " + text)
  }

  @Test(arguments: ["- one", "* one", "• one", "1. one", "a **b** c", "a *b* c", "a _b_ c", "a `b` c"])
  func textWithFormattingStillCarriesHTML(_ text: String) {
    let formatted = InsertionService.pasteboardItem(for: "Intro.\n" + text, formatted: true)
    #expect(formatted.data(forType: .html) != nil)
    let plain = InsertionService.pasteboardItem(for: "Intro.\n" + text, formatted: false)
    #expect(plain.data(forType: .html) == nil)
  }

  @Test func formattedTextKeepsItsBlankLinesInHTML() throws {
    let data = try #require(InsertionService.htmlForPaste(from: Self.formattedText))
    let html = try #require(String(data: data, encoding: .utf8))
    #expect(html.replacingOccurrences(of: #" style="margin:0""#, with: "").contains(
      "<body><p>Things to <strong>buy</strong>:</p><p><br></p>"
        + "<ul><li>apples</li><li>pears</li></ul><p><br></p>"
        + "<p>That is all.<br>Really.</p><p><br></p>"
        + "<ol><li>open it</li><li>close it</li></ol></body>"
    ))
    // Every block has its margin off, and no style sheet, which makes Chrome paste a font size.
    #expect(html.components(separatedBy: #"style="margin:0""#).count - 1 == 7)
    #expect(!html.contains("<style"))
  }

  @Test func formattedTextKeepsItsBlankLinesInATextView() {
    let text = Self.pasted("This is **very** good.\n\nSecond idea.\n\n- apples\n- pears\n\nDone.", into: "")
    #expect(text.hasPrefix("This is very good.\n\nSecond idea.\n\n"))
    #expect(text.contains("pears\n\nDone."))
  }

  @Test func blankLinesAreAsTallAsInAPlainPaste() {
    let formatted = Self.lineTops("One **two**.\n\nThree.\n\n- four\n- five\n\nSix.", formatted: true)
    let plain = Self.lineTops("One **two**.\n\nThree.\n\n- four\n- five\n\nSix.", formatted: false)
    #expect(formatted == plain)
  }

  @Test(arguments: [
    "Steps:\n\n1. open it\n\n2. close it\n\n3. lock it\n\nDone now.",
    "3. third\n4. fourth",
    "1. open it\nWith a note.\n2. close it",
    "1. one\n2. two\n4. four",
    "1. one\r\n\r\n2. two"
  ])
  func brokenUpNumberedItemsPasteExactlyLikeCopy(_ text: String) {
    #expect(InsertionService.pasteboardItem(for: text, formatted: true).data(forType: .html) == nil)
    #expect(Self.pasted(text, into: "") == text)
  }

  @Test func brokenUpNumberedItemsKeepTheirNumbersBesideOtherFormatting() {
    let text = Self.pasted("1. **open** it\n\n2. close it\n- detail\n3. lock it", into: "")
    #expect(text.hasPrefix("1. open it\n\n2. close it\n"))
    #expect(text.contains("•\tdetail"))
    #expect(text.contains("\n3. lock it"))
  }

  @Test(arguments: [
    "1. one\n2. two\n3. three", "1. one\r\n2. two",
    "Morning:\n\n1. wake\n2. eat\n\nEvening:\n\n1. read\n2. sleep"
  ])
  func numberedListsThatCountUpFromOneStayLists(_ text: String) throws {
    let item = InsertionService.pasteboardItem(for: text, formatted: true)
    let html = try #require(item.data(forType: .html).flatMap { String(data: $0, encoding: .utf8) })
    let items = text.components(separatedBy: .newlines).filter { $0.first?.isNumber == true }.count
    #expect(html.components(separatedBy: "<li>").count - 1 == items)
    #expect(html.contains("<ol"))
  }

  private static func textView(
    _ text: String, formatted: Bool, existing: String = "", replacing: String? = nil
  ) -> NSTextView {
    let name = NSPasteboard.Name("com.danekapoor.hermeswhisper.tests.\(UUID().uuidString)")
    let pb = NSPasteboard(name: name)
    defer { pb.releaseGlobally() }
    pb.clearContents()
    pb.writeObjects([InsertionService.pasteboardItem(for: text, formatted: formatted)])
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 600))
    view.isRichText = true
    view.string = existing
    let end = NSRange(location: (existing as NSString).length, length: 0)
    view.setSelectedRange(replacing.map { (existing as NSString).range(of: $0) } ?? end)
    #expect(view.readSelection(from: pb))
    return view
  }

  private static func pasted(_ text: String, into existing: String, replacing: String? = nil) -> String {
    textView(text, formatted: true, existing: existing, replacing: replacing).string
  }

  /// How many line heights each line that has text is below the first one.
  private static func lineTops(_ text: String, formatted: Bool) -> [Int] {
    let view = textView(text, formatted: formatted)
    guard let layout = view.layoutManager, let container = view.textContainer else { return [] }
    layout.ensureLayout(for: container)
    var tops: [CGFloat] = []
    var height: CGFloat = 1
    let glyphs = NSRange(location: 0, length: layout.numberOfGlyphs)
    layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, range, _ in
      let characters = layout.characterRange(forGlyphRange: range, actualGlyphRange: nil)
      let line = (view.string as NSString).substring(with: characters)
      guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
      if tops.isEmpty { height = used.height }
      tops.append(used.minY)
    }
    return tops.map { Int((($0 - (tops.first ?? 0)) / height * 10).rounded()) }
  }
}
