import Foundation
import ApplicationServices
import Testing
@testable import WonderWhisper

/// After the target gate passes, focus can still move to another app while the clipboard is
/// read or between paste methods. The paste then stops: nothing reaches the other app, and a
/// clipboard already changed is put back at once.
struct PasteSequenceTests {
  private static let target: pid_t = 4_242
  private static let otherApp: pid_t = 777

  /// A scripted desktop: which app is in front, what each step does, and where pastes landed.
  private final class Desktop {
    var frontmost: pid_t? = PasteSequenceTests.target
    private(set) var log: [String] = []
    /// Apps that received a paste, by process identifier.
    private(set) var pastedInto: [pid_t?] = []

    func note(_ entry: String) { log.append(entry) }
    func paste() { pastedInto.append(frontmost) }

    /// A sequence whose steps fail or succeed as given; `onStep` runs as each one starts, so
    /// a test can move focus right then.
    func sequence(
      target: pid_t? = PasteSequenceTests.target,
      stepResults: [Bool] = [false, false],
      commandVSent: Bool = true,
      duringSnapshot: @escaping () -> Void = {},
      onStep: @escaping (Int) -> Void = { _ in }
    ) -> PasteSequence {
      let steps = stepResults.enumerated().map { index, succeeds in
        PasteSequence.Step(method: index == 0 ? .axMenu : .appleScript) { [unowned self] in
          onStep(index)
          note("step \(index)")
          if succeeds { paste() }
          return succeeds ? .sent : .notSent
        }
      }
      return PasteSequence(
        isOnTarget: { [unowned self] in target == nil || frontmost == target },
        snapshotClipboard: { [unowned self] in
          note("snapshot")
          duringSnapshot()
        },
        writeClipboard: { [unowned self] in note("write") },
        restoreClipboard: { [unowned self] in note("restore") },
        steps: steps,
        commandV: { [unowned self] in
          note("commandV")
          if commandVSent { paste() }
          return commandVSent
        }
      )
    }
  }

  /// After a paste, "Undo Paste" is the first item of the Edit menu with "paste" in its title.
  @Test func pasteIsNotMistakenForUndoingThePasteBefore() {
    let menu: [(title: String, character: String?)] = [
      ("undo paste", "z"), ("redo paste", "z"), ("undo paste", nil), ("redo paste", ""),
      ("cut", "x"), ("copy", "c"), ("paste", "v"), ("paste and match style", "v")
    ]
    let first = menu.first {
      InsertionService.isPasteItem(title: $0.title, commandCharacter: $0.character)
    }
    #expect(first?.title == "paste")
    #expect(InsertionService.isPasteItem(title: "einsetzen", commandCharacter: "v"))
    #expect(InsertionService.isPasteItem(title: "paste", commandCharacter: nil))
    #expect(!InsertionService.isPasteItem(title: "", commandCharacter: nil))
  }

  @Test func focusLeavingBeforeTheClipboardIsReadPastesNothing() {
    let desktop = Desktop()
    // The gate passed; then another app came forward before the paste began.
    desktop.frontmost = Self.otherApp
    let result = desktop.sequence().run()
    #expect(result.method == .targetUnavailable)
    #expect(!result.clipboardWritten)
    #expect(desktop.log.isEmpty)
    #expect(desktop.pastedInto.isEmpty)
  }

  @Test func focusLeavingWhileTheClipboardIsReadLeavesTheClipboardAlone() {
    let desktop = Desktop()
    let result = desktop.sequence(duringSnapshot: { desktop.frontmost = Self.otherApp }).run()
    #expect(result.method == .targetUnavailable)
    #expect(!result.clipboardWritten)
    #expect(desktop.log == ["snapshot"])
    #expect(desktop.pastedInto.isEmpty)
  }

  /// The first method fails and focus moves before the next: no further method runs, no
  /// Command-V is sent, and the user's clipboard is put back.
  @Test func focusLeavingBetweenPasteMethodsStopsTheFallbacks() {
    let desktop = Desktop()
    let result = desktop.sequence(onStep: { index in
      if index == 0 { desktop.frontmost = Self.otherApp }
    }).run()
    #expect(result.method == .targetUnavailable)
    #expect(!result.clipboardWritten)
    #expect(desktop.log == ["snapshot", "write", "step 0", "restore"])
    #expect(desktop.pastedInto.isEmpty)
  }

  @Test func focusLeavingBeforeCommandVSendsNoKeystroke() {
    let desktop = Desktop()
    let result = desktop.sequence(onStep: { index in
      if index == 1 { desktop.frontmost = Self.otherApp }
    }).run()
    #expect(result.method == .targetUnavailable)
    #expect(desktop.log == ["snapshot", "write", "step 0", "step 1", "restore"])
    #expect(!desktop.log.contains("commandV"))
    #expect(desktop.pastedInto.isEmpty)
  }

  @Test func targetThatKeepsFocusIsPastedByTheFirstWorkingMethod() {
    let desktop = Desktop()
    let first = desktop.sequence(stepResults: [true, false]).run()
    #expect(first.method == .axMenu && first.clipboardWritten)
    let second = desktop.sequence(stepResults: [false, true]).run()
    #expect(second.method == .appleScript && second.clipboardWritten)
    let keystroke = desktop.sequence().run()
    #expect(keystroke.method == .cgEvent && keystroke.clipboardWritten)
    let untrusted = desktop.sequence(commandVSent: false).run()
    #expect(untrusted.method == .notTrusted && untrusted.clipboardWritten)
    #expect(desktop.pastedInto == [Self.target, Self.target, Self.target])
    #expect(!desktop.log.contains("restore"))
  }

  /// The app pasted but did not say so. Any further method would paste the text a second time.
  @Test(arguments: [0, 1])
  func aPasteWithoutAnAnswerIsNeverFollowedByAnother(_ silent: Int) {
    let desktop = Desktop()
    var sequence = desktop.sequence()
    sequence.steps[silent].run = {
      desktop.paste()
      return .unconfirmed
    }
    let result = sequence.run()
    #expect(desktop.pastedInto == [Self.target])
    #expect(result.method == .unconfirmed && result.clipboardWritten)
    #expect(!desktop.log.contains("commandV"))
    #expect(!desktop.log.contains("step \(silent + 1)"))
  }

  /// Only an error that rules the paste out lets the next method run, so no text is lost either.
  @Test func onlyACertainFailureCountsAsNotSent() {
    #expect(PasteAttempt(.success) == .sent)
    for error in [AXError.cannotComplete, .failure] {
      #expect(PasteAttempt(error) == .unconfirmed, "\(error.rawValue)")
    }
    for error in [
      AXError.illegalArgument, .invalidUIElement, .attributeUnsupported, .actionUnsupported,
      .notImplemented, .apiDisabled, .noValue
    ] {
      #expect(PasteAttempt(error) == .notSent, "\(error.rawValue)")
    }
  }

  /// Without a target (Paste Last) the paste follows focus, as before.
  @Test func noTargetPastesWhereverFocusIs() {
    let desktop = Desktop()
    desktop.frontmost = Self.otherApp
    let result = desktop.sequence(target: nil, stepResults: [true]).run()
    #expect(result.method == .axMenu)
    #expect(desktop.pastedInto == [Self.otherApp])
  }

  /// The Paste menu item is looked up in the target's own menu bar, never the frontmost app's.
  @Test func pasteMenuIsLookedUpInTheTargetApp() {
    #expect(FrontmostAppMenu.menuBarOwner(target: Self.target, frontmost: Self.otherApp) == Self.target)
    #expect(FrontmostAppMenu.menuBarOwner(target: nil, frontmost: Self.otherApp) == Self.otherApp)
    #expect(FrontmostAppMenu.menuBarOwner(target: nil, frontmost: nil) == nil)
  }
}
