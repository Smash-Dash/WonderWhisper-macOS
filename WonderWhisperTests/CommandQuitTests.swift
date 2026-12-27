import Foundation
import Testing
@testable import WonderWhisper

/// Quitting with a session open: no draft is lost, and the panel goes on when the quit is
/// called off.
@MainActor
@Suite(.serialized)
struct CommandQuitTests {
  /// The kept sessions as they are on disk now, without waiting for the queue.
  private static func onDisk(_ fixture: CommandUseFixture) -> [CommandSession] {
    fixture.archive.files.sessions().compactMap { CommandSession(kept: $0.session) }
  }

  @Test func anOpenSessionIsKeptAndGoesOn() async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    let controller = fixture.controller
    await fixture.turn("hi ann", "Hi Ann.", reading: "content")
    await fixture.turn("say thanks", "Hi Ann, thanks.")
    await controller.flushForQuit()
    #expect(Self.onDisk(fixture).map(\.draft) == ["Hi Ann, thanks."])
    #expect(Self.onDisk(fixture).first?.draftCount == 2)
    #expect(controller.isPresented && controller.session?.state == .ready)
    // Called off, and quit again: nothing is kept twice.
    await controller.flushForQuit()
    #expect(fixture.command.saved.count == 1)
    await fixture.turn("shorter", "Thanks, Ann.")
    controller.edit("Thanks.")
    await controller.flushForQuit()
    #expect(Self.onDisk(fixture).map(\.draft) == ["Thanks."])
    #expect(Self.onDisk(fixture).first?.draftCount == 4)
  }

  /// The draft before it and the words are kept; a later start offers to try again.
  @Test func aSessionBeingWrittenKeepsItsWords() async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    await fixture.turn("hi ann", "Hi Ann.", reading: "content")
    fixture.world.holdsWriter = true
    fixture.world.answer("Hi Ann, thanks.", reading: "instruction")
    await fixture.command.say("say thanks")
    await fixture.command.reach(.writing)
    await fixture.controller.flushForQuit()
    let kept = try #require(Self.onDisk(fixture).first)
    #expect(kept.draft == "Hi Ann." && kept.unansweredText == "say thanks" && kept.canRetry)
    fixture.world.holdsWriter = false
    await fixture.command.reach(.ready)
    #expect(fixture.controller.session?.draft == "Hi Ann, thanks.")
  }

  @Test func aSessionBeingSpokenKeepsItsDrafts() async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    let controller = fixture.controller
    _ = controller.beginTurn()
    controller.recordingStarted()
    // Nothing was said yet.
    await controller.flushForQuit()
    #expect(fixture.command.saved.isEmpty && Self.onDisk(fixture).isEmpty)
    #expect(controller.isListening)
    controller.cancelTurn()
    await fixture.turn("hi ann", "Hi Ann.", reading: "content")
    fixture.world.answer("Hi Ann, thanks.", reading: "instruction")
    _ = controller.beginTurn()
    controller.recordingStarted()
    await controller.flushForQuit()
    #expect(Self.onDisk(fixture).map(\.draft) == ["Hi Ann."])
    #expect(controller.isListening)
    controller.recordingStopped(keyUp: DictationClock.now())
    await controller.receive(CommandModeFixture.result("say thanks"), turn: controller.currentTurn)
    await fixture.command.reach(.ready)
    #expect(controller.session?.draft == "Hi Ann, thanks.")
  }

  /// `close()` leaves this one alone. The paste goes on, and makes no second entry.
  @Test(arguments: [false, true])
  func aSessionBeingPastedIsKeptOnce(asSpoken: Bool) async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    if asSpoken {
      fixture.world.failNextAnswer()
      await fixture.command.say("hi ann")
      await fixture.command.reach(.failed(.writing))
    } else {
      await fixture.turn("hi ann", "Hi Ann.", reading: "content")
    }
    let text = asSpoken ? "hi ann" : "Hi Ann."
    fixture.controller.paste()
    #expect(fixture.controller.session?.state == .pasting)
    fixture.controller.saveForQuit()
    #expect(fixture.command.saved.map(\.output) == [text])
    await fixture.command.reach(.pasted(confirmed: true))
    await fixture.controller.flushForQuit()
    #expect(fixture.world.inserted == [text] && fixture.command.saved.count == 1)
    #expect(fixture.archive.files.sessions().map(\.pasted?.text) == [text])
  }

  /// Closed a moment ago: its entry is still on its way, and something else is being written.
  @Test func whatIsStillOnItsWayIsWaitedFor() async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    fixture.command.savingTime = .milliseconds(200)
    fixture.queue.async { Thread.sleep(forTimeInterval: 0.5) }
    await fixture.turn("hi ann", "Hi Ann.", reading: "content")
    fixture.controller.close()
    await fixture.controller.flushForQuit()
    #expect(Self.onDisk(fixture).map(\.draft) == ["Hi Ann."])
  }

  /// The disk is busy with something else, and Command Mode has nothing on its way there.
  @Test func withoutASessionNothingIsWaitedFor() async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    fixture.queue.suspend()
    defer { fixture.queue.resume() }
    let start = ContinuousClock.now
    await fixture.controller.flushForQuit(limit: .seconds(20))
    #expect(ContinuousClock.now - start < .seconds(10))
  }

  @Test func aDiskThatDoesNotAnswerDoesNotStopTheQuit() async throws {
    let fixture = try await CommandUseFixture()
    defer { fixture.remove() }
    await fixture.turn("hi ann", "Hi Ann.", reading: "content")
    fixture.queue.suspend()
    defer { fixture.queue.resume() }
    let start = ContinuousClock.now
    await fixture.controller.flushForQuit(limit: .milliseconds(200))
    #expect(ContinuousClock.now - start < .seconds(5))
  }
}
