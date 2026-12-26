import ApplicationServices
import Foundation
import Testing
@testable import WonderWhisper

/// The guard in front of a Command paste, on scripted Accessibility elements: every way the
/// place can have changed pastes nothing.
struct CommandPasteGuardTests {
  /// A scripted app with one window, which a test then changes.
  private final class Desk {
    static let pid: pid_t = 501
    let field = ScriptedAXElement()
    let app: ScriptedAXElement
    var running = true
    var front: pid_t? = Desk.pid
    var window: Int? = ScriptedAXElement.ordinaryWindow
    var listedTitle: String?
    var secureInput = false

    init(text: String = "Hello there", caret: Int = 5, selected: Int = 0) {
      app = .app(focusing: field)
      app.focusedTitle = "general | Slack"
      field.setText(text, caret: caret, selected: selected)
    }

    var place: CommandPlace {
      let secure = secureInput
      return CommandPlaceReader(
        isRunning: { _ in self.running },
        frontmost: { self.front },
        frontWindow: { pid in
          self.window.map {
            ScreenContextWindowKey(
              processIdentifier: pid, windowNumber: $0, title: self.listedTitle, bounds: .zero
            )
          }
        },
        application: { _ in self.app },
        gate: ContextPrivacyGate(isSecureInputOn: { secure })
      ).place(of: Desk.pid)
    }

    /// The verdict once `change` has happened since the session started.
    func mismatch(
      replacing: String? = nil, copied: String? = nil, after change: () -> Void = {}
    ) -> CommandPlaceMismatch? {
      let start = place
      change()
      return CommandPasteGuard.mismatch(
        from: start, to: place, replacing: replacing, copiedSelection: copied
      )
    }
  }

  @Test func unchangedPlaceMayBePastedInto() {
    #expect(Desk().mismatch() == nil)
    #expect(Desk(caret: 0, selected: 5).mismatch(replacing: "Hello") == nil)
  }

  @Test func cursorMovedWithinTheFieldIsStillThePlace() {
    let desk = Desk()
    #expect(desk.mismatch { desk.field.setSelectedRange(location: 2, length: 0) } == nil)
  }

  @Test func quitAppAndOtherAppAreRefused() {
    let quit = Desk()
    #expect(quit.mismatch { quit.running = false } == .appClosed)
    let switched = Desk()
    #expect(switched.mismatch { switched.front = 777 } == .otherApp)
    let nothing = Desk()
    #expect(nothing.mismatch { nothing.front = nil } == .otherApp)
  }

  @Test func otherWindowIsRefused() {
    let desk = Desk()
    #expect(desk.mismatch {
      desk.window = 9
      desk.field.window = 9
    } == .otherWindow)
    let gone = Desk()
    #expect(gone.mismatch { gone.window = nil } == .unknownPlace)
  }

  /// Slack keeps its window and message box when the channel changes; only the title says so.
  @Test func sameFieldUnderAnotherTitleIsRefused() {
    let desk = Desk()
    #expect(desk.mismatch { desk.app.focusedTitle = "random | Slack" } == .otherTitle)
    let listed = Desk()
    listed.listedTitle = "general"
    #expect(listed.mismatch { listed.listedTitle = "random" } == .otherTitle)
    let lost = Desk()
    #expect(lost.mismatch { lost.app.focusedTitle = nil } == .otherTitle)
  }

  @Test func otherFieldInTheSameWindowIsRefused() {
    let desk = Desk()
    #expect(desk.mismatch {
      let other = ScriptedAXElement()
      other.setText("Hello there", caret: 5)
      desk.app.focus = (.success, other)
    } == .otherField)
  }

  @Test func protectedFieldIsAlwaysRefused() {
    let desk = Desk()
    #expect(desk.mismatch {
      desk.app.focus = (.success, ScriptedAXElement(role: "AXTextField", subrole: "AXSecureTextField"))
    } == .secureField)
    let browser = Desk()
    #expect(browser.mismatch {
      browser.app.focus = (.success, ScriptedAXElement(role: "AXGroup"))
      browser.secureInput = true
    } == .secureField)
    // Not even when it had the focus from the start.
    let start = Desk()
    start.app.focus = (.success, ScriptedAXElement(role: "AXSecureTextField"))
    #expect(start.mismatch() == .secureField)
  }

  @Test func changedSelectionIsRefused() {
    let gone = Desk(caret: 0, selected: 5)
    #expect(gone.mismatch(replacing: "Hello") {
      gone.field.setSelectedRange(location: 5, length: 0)
    } == .selectionChanged)
    let other = Desk(caret: 0, selected: 5)
    #expect(other.mismatch(replacing: "Hello") {
      other.field.setSelectedRange(location: 6, length: 5)
    } == .selectionChanged)
    let sameWords = Desk(text: "Hello Hello", caret: 0, selected: 5)
    #expect(sameWords.mismatch(replacing: "Hello") {
      sameWords.field.setSelectedRange(location: 6, length: 5)
    } == .selectionChanged)
    let new = Desk()
    #expect(new.mismatch { new.field.setSelectedRange(location: 0, length: 5) } == .selectionChanged)
  }

  @Test func selectionOnlyACopyCanReadIsComparedWithACopy() {
    let desk = Desk()
    desk.field.attributes[kAXSelectedTextRangeAttribute] = nil
    #expect(desk.mismatch(replacing: "Hello", copied: "Hello") == nil)
    #expect(desk.mismatch(replacing: "Hello", copied: "Other") == .selectionChanged)
    #expect(desk.mismatch(replacing: "Hello") == .selectionChanged)
  }

  @Test func appWithoutAccessibilityNeedsItsWindowAndTitleUnchanged() {
    func silent(title: String? = "Notes") -> Desk {
      let desk = Desk()
      desk.app.focus = (.noValue, nil)
      desk.app.focusedTitle = title
      return desk
    }
    #expect(silent().mismatch() == nil)
    let renamed = silent()
    #expect(renamed.mismatch { renamed.app.focusedTitle = "Other" } == .otherTitle)
    let moved = silent()
    #expect(moved.mismatch { moved.window = 9 } == .otherWindow)
    #expect(silent(title: nil).mismatch() == .unknownPlace)
    #expect(silent(title: "").mismatch() == .unknownPlace)
    let protected = silent()
    #expect(protected.mismatch { protected.secureInput = true } == .secureField)
    let exposed = silent()
    // It tells its field only now. Nobody moved for all we know, so the panel must not say so.
    #expect(exposed.mismatch { exposed.app.focus = (.success, exposed.field) } == .unknownPlace)
  }

  @Test func appThatDoesNotAnswerIsRefused() {
    let hung = Desk()
    #expect(hung.mismatch { hung.app.focus = (.cannotComplete, nil) } == .unknownPlace)
    let elsewhere = Desk()
    #expect(elsewhere.mismatch { elsewhere.field.window = 9 } == .unknownPlace)
    let nameless = Desk()
    nameless.field.window = nil
    #expect(nameless.mismatch() == .unknownPlace)
  }

  @Test func pastedTextIsRecognisedBeforeTheCursor() {
    func isPasted(
      _ text: String, before cursor: Int?, in field: String,
      earlier: ActiveTextFieldContext? = ActiveTextFieldContext(text: "a  there", cursorLocation: 2)
    ) -> Bool {
      CommandPasteGuard.isPasted(
        text, from: earlier, to: ActiveTextFieldContext(text: field, cursorLocation: cursor)
      )
    }
    #expect(isPasted("new\nline", before: 11, in: "a new line there"))
    #expect(isPasted("new line", before: nil, in: "a new\r\nline"))
    #expect(!isPasted("new line", before: 3, in: "a new line"))
    #expect(!isPasted("new line", before: 2, in: "a "))
    #expect(!isPasted(" ", before: 2, in: "a "))
    // An empty field has nothing to tell before the paste.
    #expect(isPasted("new line", before: 8, in: "new line", earlier: nil))
  }

  @Test func pastedTextIsRecognisedInFrontOfWhatWasTypedAfterIt() {
    let earlier = ActiveTextFieldContext(text: "new line, a", cursorLocation: 11)
    func isPasted(_ text: String, before cursor: Int) -> Bool {
      CommandPasteGuard.isPasted(
        "new line", from: earlier, to: ActiveTextFieldContext(text: text, cursorLocation: cursor)
      )
    }
    #expect(isPasted("new line, a new line ok", before: 23))
    // Only typed, and the words were there before.
    #expect(!isPasted("new line, a ok", before: 14))
    // Nobody knows what a field that told nothing held before.
    #expect(!CommandPasteGuard.isPasted(
      "new line", from: nil, to: ActiveTextFieldContext(text: "a new line", cursorLocation: 10)
    ))
  }

  @Test func fieldThatIgnoredThePasteIsNotConfirmed() {
    let field = ActiveTextFieldContext(text: "a new line", cursorLocation: 10)
    #expect(!CommandPasteGuard.isPasted("new line", from: field, to: field))
    #expect(!CommandPasteGuard.isPasted("new line", from: field, to: nil))
    // The same words over themselves only move the cursor.
    let selected = ActiveTextFieldContext(text: "a new line", cursorLocation: 2)
    #expect(CommandPasteGuard.isPasted("new line", from: selected, to: field))
  }

  /// The paste went elsewhere: the field lost the focus and stopped telling its cursor.
  @Test func aCursorThatIsGoneIsNotAPaste() {
    func isPasted(_ text: String, from earlier: String, cursor: Int, to field: String) -> Bool {
      CommandPasteGuard.isPasted(
        text, from: ActiveTextFieldContext(text: earlier, cursorLocation: cursor),
        to: ActiveTextFieldContext(text: field, cursorLocation: nil)
      )
    }
    #expect(!isPasted("world", from: "Hello world", cursor: 5, to: "Hello world"))
    #expect(!isPasted("Done.", from: "Done.", cursor: 5, to: "Done."))
    #expect(!isPasted("world", from: "Hello world", cursor: 5, to: "Hello, world"))
    // It arrived, and the focus went on afterwards.
    #expect(isPasted("new world", from: "Hello world", cursor: 5, to: "Hello new world world"))
  }

  /// A field that tells its cursor only sometimes, or never.
  @Test(arguments: [(nil, nil), (nil, 12), (5, nil)] as [(Int?, Int?)])
  func aCursorThatIsNotToldConfirmsNothing(before: Int?, after: Int?) {
    func isPasted(_ field: String) -> Bool {
      CommandPasteGuard.isPasted(
        "world", from: ActiveTextFieldContext(text: "Hello world", cursorLocation: before),
        to: ActiveTextFieldContext(text: field, cursorLocation: after)
      )
    }
    #expect(!isPasted("Hello, world"))
    #expect(isPasted("Hello, world world"))
  }

  /// Chat and mail apps change their title when something arrives.
  @Test func unreadCountInTheTitleIsNotAnotherPlace() {
    let same: [(String, String)] = [
      ("Inbox", "(3) Inbox"), ("(3) Inbox", "(4) Inbox"), ("(99+) Chats", "(9) Chats"),
      ("Chat", "• Chat"), ("● Chat", "Chat"), ("* general", "general"),
      ("general - Team - Slack", "general - Team - 2 new items - Slack"),
      ("general - Team - 1 new item - Slack", "general - Team - 12 new items - Slack")
    ]
    for (before, after) in same {
      let reported = Desk()
      reported.app.focusedTitle = before
      #expect(reported.mismatch { reported.app.focusedTitle = after } == nil, "\(before), \(after)")
      let listed = Desk()
      listed.listedTitle = before
      #expect(listed.mismatch { listed.listedTitle = after } == nil, "\(before), \(after)")
    }
  }

  @Test func everythingElseInTheTitleIsAnotherPlace() {
    let different: [(String, String)] = [
      ("Report (1)", "Report (2)"), ("Report (1)", "Report"), ("(3) Inbox", "(3) Sent"),
      ("(draft) Plan", "Plan"), ("(3)Inbox", "Inbox"), ("Plan *", "Plan"), ("a • b", "a b"),
      ("general - Team - Slack", "random - Team - 2 new items - Slack"),
      ("Order - 2 new items for you", "Order"), ("2 new items", "3 new items"), ("4 Plan", "Plan")
    ]
    for (before, after) in different {
      let desk = Desk()
      desk.app.focusedTitle = before
      #expect(
        desk.mismatch { desk.app.focusedTitle = after } == .otherTitle, "\(before), \(after)"
      )
    }
  }

  @Test func selectionThatCanNoLongerBeReadIsRefused() {
    let desk = Desk()
    #expect(desk.mismatch {
      desk.field.attributes[kAXSelectedTextRangeAttribute] = nil
      desk.field.attributes[kAXSelectedTextAttribute] = nil
    } == .unknownPlace)
  }
}
