import ApplicationServices
import Foundation
import os
import Testing
@testable import WonderWhisper

/// Which apps are asked to describe their windows, how, and that it is taken back.
struct CommandExposureTests {
  /// An app that records what was set on it.
  private final class App: Sendable {
    let isOn = OSAllocatedUnfairLock<Bool?>(initialState: false)
    let calls = OSAllocatedUnfairLock<[Bool]>(initialState: [])
    let isVoiceOverOn = OSAllocatedUnfairLock(initialState: false)
    let knowsManual: Bool
    let answer: AXError
    let obeys: Bool

    init(
      knowsManual: Bool = false, isOn: Bool? = false, answer: AXError = .success,
      obeys: Bool = true
    ) {
      self.obeys = obeys
      self.knowsManual = knowsManual
      self.answer = answer
      self.isOn.withLock { $0 = isOn }
    }

    func turnOn(_ bundleID: String?) -> CommandExposure.Answer {
      AppAccessibilitySwitch(
        setManual: { self.knowsManual ? .success : .attributeUnsupported },
        enhanced: { self.isOn.withLock { $0 } },
        setEnhanced: { flag in
          self.calls.withLock { $0.append(flag) }
          if self.obeys { self.isOn.withLock { $0 = flag } }
          return self.answer
        },
        isVoiceOverOn: { self.isVoiceOverOn.withLock { $0 } }
      ).turnOn(bundleID: bundleID)
    }
    var set: [Bool] { calls.withLock { $0 } }
  }

  private let line = CommandExposure.Line()

  /// Chrome does it and answers that it is not implemented.
  @Test(arguments: [AXError.notImplemented, .success, .cannotComplete])
  func chromeIsAskedOnceAndPutBack(answer: AXError) {
    let app = App(answer: answer)
    let exposure = CommandExposure(line: line)
    #expect(exposure.ask { app.turnOn("com.google.Chrome") })
    #expect(app.set == [true])
    exposure.end()
    exposure.end()
    line.settle()
    #expect(app.set == [true, false])
  }

  @Test func whatSomebodyElseTurnedOnIsNeverTurnedOff() {
    let app = App(isOn: true)
    let exposure = CommandExposure(line: line)
    #expect(exposure.ask { app.turnOn("com.google.Chrome") })
    exposure.end()
    line.settle()
    #expect(app.set.isEmpty)
  }

  @Test func voiceOverStartedMeanwhileKeepsIt() {
    let app = App()
    let exposure = CommandExposure(line: line)
    #expect(exposure.ask { app.turnOn("com.microsoft.edgemac") })
    app.isVoiceOverOn.withLock { $0 = true }
    exposure.end()
    line.settle()
    #expect(app.set == [true])
  }

  @Test func otherAppsAreNotTreatedLikeAScreenReader() {
    for bundleID in ["com.example.editor", "com.google.Chrome.app.abc", nil] {
      let app = App()
      #expect(!CommandExposure(line: line).ask { app.turnOn(bundleID) })
      #expect(app.set.isEmpty)
    }
    let electron = App(knowsManual: true)
    let exposure = CommandExposure(line: line)
    #expect(exposure.ask { electron.turnOn("com.google.Chrome") })
    exposure.end()
    line.settle()
    #expect(electron.set.isEmpty)
    // A browser that refuses is not waited for.
    let refusing = App(answer: .attributeUnsupported, obeys: false)
    #expect(!CommandExposure(line: line).ask { refusing.turnOn("com.google.Chrome") })
    // One that does not even say whether it is on is left alone.
    let mute = App(isOn: nil)
    #expect(!CommandExposure(line: line).ask { mute.turnOn("com.google.Chrome") })
    #expect(mute.set.isEmpty)
  }

  @Test func aRequestThatComesAfterTheEndIsNotMade() {
    let app = App()
    let exposure = CommandExposure(line: line)
    exposure.end()
    #expect(!exposure.ask { app.turnOn("com.google.Chrome") })
    #expect(app.set.isEmpty)
  }

  @Test func nothingIsAskedOnceTheAppQuits() {
    let app = App()
    let open = CommandExposure(line: line)
    #expect(open.ask { app.turnOn("com.google.Chrome") })
    line.endAllForQuit()
    #expect(app.set == [true, false])
    // Its session was still reading the place.
    #expect(!CommandExposure(line: line).ask { app.turnOn("com.google.Chrome") })
    #expect(app.set == [true, false])
  }

  @Test func theNextSessionIsNotUndoneByTheOneBefore() {
    let app = App()
    let first = CommandExposure(line: line)
    let second = CommandExposure(line: line)
    #expect(first.ask { app.turnOn("com.google.Chrome") })
    first.end()
    #expect(second.ask { app.turnOn("com.google.Chrome") })
    line.settle()
    #expect(app.set == [true, false, true])
    second.end()
  }
}
