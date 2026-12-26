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
    #expect(exposed.mismatch { exposed.app.focus = (.success, exposed.field) } == .otherField)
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
    #expect(CommandPasteGuard.isPasted("new\nline", before: 11, in: "a new line there"))
    #expect(CommandPasteGuard.isPasted("new line", before: nil, in: "a new\r\nline"))
    #expect(!CommandPasteGuard.isPasted("new line", before: 3, in: "a new line"))
    #expect(!CommandPasteGuard.isPasted("new line", before: 2, in: "a "))
    #expect(!CommandPasteGuard.isPasted(" ", before: 2, in: "a "))
  }
}
