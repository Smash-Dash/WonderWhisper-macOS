import ApplicationServices
import Foundation
import Testing
@testable import WonderWhisper

struct CommandWindowTextReaderTests {
  private typealias Element = ScriptedAXElement

  private static func text(_ words: String) -> Element {
    let element = Element(role: kAXStaticTextRole)
    element.set(kAXValueAttribute, words as NSString)
    return element
  }

  private static func group(_ children: [Element], role: String = kAXGroupRole) -> Element {
    Element(role: role).holding(children)
  }

  private static func reader(
    _ limits: CommandWindowTextReader.Limits = .init(), secureInput: Bool = false
  ) -> CommandWindowTextReader {
    CommandWindowTextReader(
      gate: ContextPrivacyGate(isSecureInputOn: { secureInput }), limits: limits
    )
  }

  /// A chat window: a list of other chats, then messages with the reply box below them.
  private static func chat(
    _ messages: [Element], others: [Element] = [], below: [Element] = []
  ) -> (app: Element, field: Element) {
    let field = Element()
    field.setText("my draft", caret: 0)
    let conversation = group([group(messages), group([field])] + below)
    let window = group([group(others), conversation], role: kAXWindowRole)
    let app = Element.app(focusing: field)
    app.holding(window)
    return (app, field)
  }

  @Test func readsTheConversationAboveTheFieldInOrder() {
    let (app, field) = Self.chat([
      Self.group([Self.text("Priya"), Self.text("Can you come at seven?")]),
      Self.group([Self.text("Tom"), Self.text("I can.")])
    ], below: [Self.text("Shift + Return for a new line")])
    let report = Self.reader().read(app, in: Element.ordinaryWindow)
    #expect(report.text
      == "Priya Can you come at seven?\nTom I can.\nShift + Return for a new line")
    // What the user is typing is read elsewhere, by its own switch.
    #expect(!field.askedAttributes.contains(kAXValueAttribute))
  }

  @Test func theNewestOfALongChatIsReadAndTheRestIsNeverAskedFor() {
    let messages = (1...20_000).map { Self.group([Self.text("message number \($0)")]) }
    let (app, _) = Self.chat(messages, others: [Self.text("SIDEBAR")])
    var limits = CommandWindowTextReader.Limits()
    limits.seconds = 60
    let report = Self.reader(limits).read(app, in: Element.ordinaryWindow)
    let text = report.text ?? ""
    #expect(text.count <= limits.characters)
    #expect(text.hasSuffix("message number 20000"))
    #expect(!text.contains("message number 1\n"))
    // Far enough: the list of other chats stays unread.
    #expect(!text.contains("SIDEBAR"))
    #expect(report.elements < 1_000)
    #expect(messages[0].askedAttributes.isEmpty)
  }

  /// A comment box far above the end of a page: the text next to it counts, not the end.
  @Test func aFieldInTheMiddleOfALongPageHasTheTextNextToIt() {
    let field = Element()
    let page = Self.group((1...3_000).map { Self.text("above \($0)") } + [field]
      + (1...3_000).map { Self.text("below \($0)") })
    let app = Element.app(focusing: field)
    app.holding(Self.group([page], role: kAXWindowRole))
    var limits = CommandWindowTextReader.Limits()
    limits.seconds = 60
    let text = Self.reader(limits).read(app, in: Element.ordinaryWindow).text ?? ""
    #expect(text.contains("above 3000"))
    #expect(!text.contains("below 3000"))

    // Without the time to find the field in it, the page is left out.
    var time = 0.0
    var slow = Self.reader()
    slow.now = {
      time += 0.4
      return time
    }
    #expect(slow.read(app, in: Element.ordinaryWindow).text == nil)
  }

  /// Some apps leave the field out of what its parent lists.
  @Test func aParentThatDoesNotListTheFieldIsReadFromItsEnd() {
    let field = Element()
    let window = Self.group(
      [Self.text("first"), Element(role: kAXButtonRole), Self.group([Self.text("last")])],
      role: kAXWindowRole
    )
    field.parentElement = window
    let app = Element.app(focusing: field)
    app.holding(window)
    #expect(Self.reader().read(app, in: Element.ordinaryWindow).text == "first\nlast")
  }

  /// As TextEdit lists it. Alone it would only be a pill that means nothing.
  @Test func theTitleBarOfANativeWindowIsNoWindowText() {
    func read(_ more: [Element]) -> String? {
      let field = Element()
      let window = Self.group(
        [Self.group([field], role: kAXScrollAreaRole), Element(role: kAXButtonRole)] + more
          + [Self.text("\u{2014}"), Self.text("note.txt")], role: kAXWindowRole
      )
      window.set(kAXTitleAttribute, "note.txt" as NSString)
      let app = Element.app(focusing: field)
      app.holding(window)
      return Self.reader().read(app, in: Element.ordinaryWindow).text
    }
    #expect(read([]) == nil)
    #expect(read([Self.group([Self.text("See note.txt"), Self.text("today")])])
      == "See note.txt today")
    // Only the title bar itself: the same words in the content stay.
    #expect(read([Self.group([Self.text("note.txt")])]) == "note.txt")
  }

  @Test func passwordFieldsButtonsAndOtherFieldsAreLeftOut() {
    let secret = Element(role: kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole)
    secret.set(kAXValueAttribute, "CANARY1" as NSString)
    let hidden = Element(role: kAXGroupRole, subrole: kAXSecureTextFieldSubrole)
    hidden.holding(Self.text("CANARY2"))
    let button = Element(role: kAXButtonRole)
    button.set(kAXDescriptionAttribute, "CANARY3" as NSString)
    let search = Element(role: kAXTextFieldRole)
    search.set(kAXValueAttribute, "CANARY4" as NSString)
    let unknown = Element(role: nil)
    unknown.holding(Self.text("CANARY5"))
    let (app, _) = Self.chat([secret, hidden, button, search, unknown, Self.text("Hello")])
    #expect(Self.reader().read(app, in: Element.ordinaryWindow).text == "Hello")
    // Not only dropped: they were never asked for more than what they are.
    #expect(!secret.wasRead && !hidden.wasRead && !unknown.wasRead)
    #expect(!button.wasRead && !search.wasRead)
  }

  /// One that does not say what it is can be a password field too, also when it is around the
  /// field.
  @Test(arguments: [true, false]) func nothingIsReadInAParentThatIsNotKnown(isSecure: Bool) {
    let field = Element()
    let message = Self.text("CANARY")
    let parent = Self.group([message, field])
    parent.attributes[kAXSubroleAttribute] = isSecure
      ? ContextAXAnswer(error: .success, value: kAXSecureTextFieldSubrole as NSString)
      : ContextAXAnswer(error: .cannotComplete, value: nil)
    let app = Element.app(focusing: field)
    app.holding(Self.group([Self.text("CANARY"), parent], role: kAXWindowRole))
    #expect(Self.reader().read(app, in: Element.ordinaryWindow).text == nil)
    #expect(message.askedAttributes.isEmpty && !parent.wasRead)
  }

  /// What an element is takes one request and its text another.
  @Test func noTextIsAskedForOnceTheTimeIsUp() {
    let message = Self.text("CANARY")
    let (app, _) = Self.chat([message])
    var reader = Self.reader()
    reader.now = { message.askedAttributes.isEmpty ? 0 : 10 }
    #expect(reader.read(app, in: Element.ordinaryWindow).text == nil)
    #expect(!message.askedAttributes.isEmpty && !message.wasRead)
  }

  @Test func protectedOrUnknownFocusReadsNothing() {
    let message = Self.text("CANARY")
    let (app, field) = Self.chat([message])
    // A browser that shows only its page while a password field has the focus.
    field.set(kAXRoleAttribute, "AXWebArea" as NSString)
    #expect(Self.reader(secureInput: true).read(app, in: Element.ordinaryWindow).text == nil)
    field.set(kAXSubroleAttribute, kAXSecureTextFieldSubrole as NSString)
    #expect(Self.reader().read(app, in: Element.ordinaryWindow).text == nil)
    field.set(kAXSubroleAttribute, kAXStandardWindowSubrole as NSString)
    // The user went on to another window of the app.
    #expect(Self.reader().read(app, in: Element.ordinaryWindow + 1).text == nil)
    #expect(Self.reader().read(app, in: nil).text == nil)
    app.focus = (.cannotComplete, nil)
    #expect(Self.reader().read(app, in: Element.ordinaryWindow).text == nil)
    app.focus = (.noValue, nil)
    #expect(Self.reader().read(app, in: Element.ordinaryWindow).text == nil)
    #expect(message.askedAttributes.isEmpty)
  }

  @Test func focusThatMovesToAPasswordFieldMeanwhileDropsWhatWasRead() {
    let message = Self.text("CANARY")
    let (app, field) = Self.chat([message])
    message.whileReading = {
      field.set(kAXSubroleAttribute, kAXSecureTextFieldSubrole as NSString)
    }
    let report = Self.reader().read(app, in: Element.ordinaryWindow)
    #expect(report.elements > 0)
    #expect(report.text == nil)
  }

  @Test func itEndsAtItsTimeAndWhenCancelled() {
    let (app, _) = Self.chat((1...500).map { Self.text("line \($0)") })
    var time = 0.0
    var slow = Self.reader()
    slow.now = {
      time += 0.01
      return time
    }
    let report = slow.read(app, in: Element.ordinaryWindow)
    #expect((1..<200).contains(report.elements))
    #expect(report.text?.contains("line 500") == true)
    var cancelled = Self.reader()
    cancelled.isCancelled = { true }
    #expect(cancelled.read(app, in: Element.ordinaryWindow).text == nil)
  }

  @Test func aTextThatDoesNotFitKeepsItsNearestEnd() {
    let long = (1...3_000).map { "w\($0)" }.joined(separator: " ")
    let (app, _) = Self.chat([Self.text(long)])
    let text = Self.reader().read(app, in: Element.ordinaryWindow).text ?? ""
    let limit = CommandWindowTextReader.Limits().characters
    #expect((limit - 10...limit).contains(text.count))
    #expect(text.hasSuffix("w3000"))
  }
}
