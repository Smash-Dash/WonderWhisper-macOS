import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import WonderWhisper

@MainActor
struct CommandAppClicksTests {
  private typealias Desk = CommandAppClicksDesk

  private static func desk() -> Desk {
    let desk = Desk()
    desk.start()
    return desk
  }

  /// However the place is selected.
  @Test func returnPastesAfterAClick() {
    let ways: [(String, (Desk) -> Void)] = [
      ("click", { $0.click() }), ("triple click", { $0.click(times: 3) }),
      ("long drag", { desk in
        desk.press()
        desk.pass(5)
        desk.release()
      }),
      ("click, then Command-A or an arrow", { desk in
        desk.click()
        desk.pass(2)
        desk.clicks.receive(.selectingKey)
      })
    ]
    for (name, select) in ways {
      for time in [0.02, 0.3, 20] {
        let desk = Self.desk()
        #expect(!desk.isReturnClaimed)
        select(desk)
        desk.pass(time)
        #expect(desk.pressReturn() && desk.returns == 1, "\(name), \(time) s")
      }
    }
  }

  @Test func returnDoesNothingWhileTheButtonIsHeld() {
    let desk = Self.desk()
    desk.press()
    desk.pass(1)
    #expect(desk.pressReturn() && desk.returns == 0)
    desk.release()
    #expect(desk.pressReturn() && desk.returns == 1)
  }

  /// Each of them ends the claim, soon after the click or late, until the next click.
  @Test func returnIsGivenBackAsSoonAsItCanBeMeantForSomethingElse() {
    let ends: [(String, (Desk) -> Void)] = [
      ("typing", { $0.clicks.receive(.otherKey) }),
      ("a window of WonderWhisper", { $0.ownWindowGetsTheKeyboard() }),
      ("a click or key in one", { $0.clicks.receive(.ownWindow) }),
      ("a dictation", { $0.clicks.release() })
    ]
    for (name, end) in ends {
      for time in [0.05, 20] {
        let desk = Self.desk()
        desk.click()
        desk.pass(time)
        #expect(desk.isReturnClaimed, "\(name)")
        end(desk)
        #expect(!desk.isReturnClaimed, "\(name)")
        desk.clicks.receive(.selectingKey)
        desk.pass(10)
        #expect(!desk.pressReturn() && desk.returns == 0, "\(name)")
        desk.click()
        #expect(desk.pressReturn() && desk.returns == 1, "\(name): a new click")
      }
    }
  }

  /// Also when the Mac slept in between, and no timer ran.
  @Test func theClaimEndsByItselfAfterTheLastSignOfSelecting() {
    let time = CommandAppClicks.claimTime
    let desk = Self.desk()
    desk.click()
    desk.pass(time - 1)
    desk.clicks.receive(.selectingKey)
    desk.pass(time - 1)
    #expect(desk.isReturnClaimed)
    desk.pass(2)
    #expect(!desk.isReturnClaimed)
    let asleep = Self.desk()
    asleep.click()
    asleep.pass(1)
    asleep.sleep(time)
    #expect(asleep.pressReturn() && asleep.returns == 0)
    #expect(!asleep.isReturnClaimed)
  }

  /// The click brings its app to the front, unless it is there already. Any other app there, or
  /// the lock screen, is no answer.
  @Test func anotherAppInFrontGivesReturnBack() {
    for clicked in [1, 2] as [pid_t] {
      for time in [0.1, 20] {
        let desk = Self.desk()
        desk.clicked = clicked
        desk.click()
        desk.pass(0.5)
        if clicked != 1 { desk.comesToTheFront(clicked) }
        desk.pass(time)
        #expect(desk.isReturnClaimed)
        desk.comesToTheFront(3)
        #expect(!desk.isReturnClaimed, "\(clicked), \(time) s")
      }
    }
    // Nobody tells of it: when Return is pressed, or a moment later.
    for isPressed in [true, false] {
      let desk = Self.desk()
      desk.click()
      desk.pass(1)
      desk.front = 3
      if isPressed { #expect(desk.pressReturn()) } else { desk.pass(0.1) }
      #expect(!desk.isReturnClaimed && desk.returns == 0)
    }
  }

  /// Spotlight, a menu bar item or a notification: the paste would go to the app behind it.
  @Test func returnNeverPastesIntoAnAppThatWasNotClicked() {
    for time in [0.02, 0.6, 1.5, 20] {
      let desk = Self.desk()
      desk.clicked = 2
      desk.click()
      desk.pass(time)
      desk.pressReturn()
      #expect(!desk.isReturnClaimed && desk.returns == 0, "\(time) s")
    }
    // A click there also ends the claim from one in the app.
    let desk = Self.desk()
    desk.click()
    desk.pass(2)
    desk.clicked = 2
    desk.click()
    #expect(desk.pressReturn() && desk.returns == 0)
    // Nobody knows what was clicked.
    desk.clicked = 1
    desk.click()
    #expect(desk.isReturnClaimed)
    desk.clicked = nil
    desk.click()
    #expect(!desk.isReturnClaimed)
  }

  /// The app never got that Return.
  @Test func aReturnThatWasTakenCountsWhateverIsTypedNext() {
    let desk = Self.desk()
    desk.click()
    desk.takeReturn()
    desk.clicks.receive(.otherKey)
    #expect(!desk.isReturnClaimed && desk.returns == 0)
    desk.pass(0)
    #expect(desk.returns == 1)
    // A dictation or a window of WonderWhisper does end it.
    desk.click()
    desk.takeReturn()
    desk.clicks.release()
    desk.pass(1)
    #expect(desk.returns == 1)
  }

  /// While a password is typed no key is seen, so nothing would end the claim.
  @Test func returnOfAPasswordIsNeverClaimed() {
    let already = Self.desk()
    already.isSecureInputOn = true
    already.click()
    #expect(!already.isReturnClaimed)
    // A click from an ordinary field into a password field.
    let desk = Self.desk()
    desk.click()
    desk.isSecureInputOn = true
    desk.click()
    #expect(!desk.isReturnClaimed)
    // The field turns it on a moment after the click.
    for time in [0.05, 0.35, 5] {
      let field = Self.desk()
      field.click()
      field.pass(time)
      field.isSecureInputOn = true
      field.pass(CommandAppClicks.lookInterval)
      #expect(!field.isReturnClaimed, "\(time)")
    }
    // Only just: that Return pastes nothing, and the next one is the field's.
    let late = Self.desk()
    late.click()
    late.pass(5)
    late.isSecureInputOn = true
    #expect(late.pressReturn() && late.returns == 0)
    #expect(!late.pressReturn() && late.returns == 0)
  }

  @Test func nothingIsLeftClaimedAtTheEnd() {
    let ends: [(String, (Desk) -> Void)] = [
      ("no longer asked", { $0.clicks.stop() }), ("quit", { $0.quit() }),
      ("let go", { $0.letGo() })
    ]
    for (name, end) in ends {
      let desk = Self.desk()
      desk.click()
      end(desk)
      #expect(!desk.isReturnClaimed, "\(name)")
      desk.pass(10)
      desk.clicks?.receive(.mouseDown(1))
      #expect(!desk.isReturnClaimed && desk.returns == 0, "\(name)")
    }
  }

  @Test func returnThatCannotBeClaimedStaysWithTheApp() {
    let desk = Self.desk()
    desk.canClaimReturn = false
    desk.click()
    desk.pass(10)
    #expect(!desk.pressReturn() && desk.returns == 0)
  }

  @Test func onlyKeysThatSelectCountAsSelecting() throws {
    func event(
      _ code: Int, _ characters: String = "", _ modifiers: NSEvent.ModifierFlags = []
    ) throws -> CommandAppClicks.Event {
      CommandAppClicks.Event(key: try #require(
        CommandPanelEvents.key(code, characters, modifiers, window: 0)
      ))
    }
    #expect(try event(kVK_ANSI_A, "a", .command) == .selectingKey)
    #expect(try event(kVK_ANSI_Q, "a", .command) == .selectingKey, "AZERTY")
    let combinations: [NSEvent.ModifierFlags] = [[], .shift, [.shift, .command], [.shift, .option]]
    for modifiers in combinations {
      for code in [kVK_LeftArrow, kVK_DownArrow, kVK_End] {
        #expect(try event(code, "", modifiers) == .selectingKey)
      }
    }
    #expect(try event(kVK_ANSI_A, "a") == .otherKey)
    #expect(try event(kVK_ANSI_C, "c", .command) == .otherKey)
    #expect(try event(kVK_Tab, "\t") == .otherKey)
    #expect(try event(kVK_Delete) == .otherKey)
  }
}
