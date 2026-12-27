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

  /// However the place is selected, and however long ago.
  @Test func returnPastesAtAnyTimeAfterAClick() {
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
      for time in [0.02, 0.3, 600] {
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
      for time in [0.05, 60] {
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

  /// The click itself brings its app to the front. Any other way there is no answer.
  @Test func anotherAppInFrontGivesReturnBack() {
    let desk = Self.desk()
    desk.click()
    desk.pass(0.2)
    desk.appComesToTheFront()
    #expect(desk.isReturnClaimed)
    desk.pass(1)
    desk.appComesToTheFront()
    #expect(!desk.isReturnClaimed)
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
    for time in [0.05, 0.15, 0.35] {
      let field = Self.desk()
      field.click()
      field.pass(time)
      field.isSecureInputOn = true
      field.pass(CommandAppClicks.lookInterval)
      #expect(!field.isReturnClaimed, "\(time)")
    }
    // Later still: that Return pastes nothing, and the next one is the field's.
    let late = Self.desk()
    late.click()
    late.pass(60)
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
      desk.clicks?.receive(.mouseDown)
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
