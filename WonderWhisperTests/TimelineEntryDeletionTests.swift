import Foundation
import Testing
@testable import WonderWhisper

/// The question before a deletion: it looks through the kept sessions once, and never on the main
/// thread.
@MainActor
struct TimelineEntryDeletionTests {
  private final class Flag { var isSet = false }

  @Test func theSessionsAreLookedThroughOnceAndOffTheMainThread() async throws {
    let fixture = try CommandSessionArchiveTests.Fixture()
    defer { fixture.remove() }
    let history = fixture.history
    let id = UUID()
    let first = try await fixture.keep("One.", id: id)
    try await fixture.keep("Two.", id: id)
    await fixture.wait("the entries") { history.entries.count == 2 }
    let entry = try #require(history.entries.first { $0.id == first })

    fixture.queue.suspend()
    let isAsked = Flag()
    let asking = Task {
      let question = await TimelineEntryDeletion(
        of: entry, in: history, recordsSyncEnabled: false, sessions: fixture.archive
      )
      isAsked.isSet = true
      return question
    }
    try await Task.sleep(for: .milliseconds(150))
    #expect(!isAsked.isSet)
    fixture.queue.resume()
    let question = await asking.value
    #expect(question.copy.message.hasSuffix("its Command Mode session with all drafts."))

    // The answer stays: nothing is read again for the same entry.
    try FileManager.default.removeItem(
      at: fixture.directory.appendingPathComponent("command-sessions")
    )
    #expect(await question.isStillTrue(in: history, recordsSyncEnabled: false))
    #expect(!(await question.isStillTrue(in: history, recordsSyncEnabled: true)))
    var changed = entry
    changed.output = "Other"
    #expect(await history.replace(id: entry.id, with: changed) == .success)
    #expect(!(await question.isStillTrue(in: history, recordsSyncEnabled: false)))
  }

  /// The first entry's sessions are still being looked through when Delete is clicked on another.
  @Test func aLaterClickOnDeleteWins() async throws {
    let fixture = try CommandSessionArchiveTests.Fixture()
    defer { fixture.remove() }
    let history = fixture.history
    let command = try await fixture.keep("One.", id: UUID())
    await fixture.wait("the entry") { !history.entries.isEmpty }
    let earlier = try #require(history.entries.first { $0.id == command })
    var later = earlier
    later.promptID = nil
    later.output = "Later"

    let question = TimelineDeletionQuestion()
    func ask(_ entry: HistoryEntry) -> Task<Void, Never> {
      question.ask {
        await TimelineEntryDeletion(
          of: entry, in: history, recordsSyncEnabled: false, sessions: fixture.archive
        )
      }
    }
    fixture.queue.suspend()
    let first = ask(earlier)
    // Under way, and waiting for the disk.
    try await Task.sleep(for: .milliseconds(150))
    #expect(question.pending == nil)
    await ask(later).value
    #expect(question.pending?.item == later)
    fixture.queue.resume()
    await first.value
    #expect(question.pending?.item == later)
    // Clicked again after the answer: asked as usual.
    question.pending = nil
    await ask(earlier).value
    #expect(question.pending?.item == earlier)
  }

  @Test func aDictationTakesNoSessionAlong() async throws {
    let fixture = try CommandSessionArchiveTests.Fixture()
    defer { fixture.remove() }
    let entry = await fixture.history.append(
      fileURL: nil, appName: nil, bundleID: nil, transcript: "One", output: "One",
      screenContext: nil, screenContextMethod: nil, screenImage: nil, selectedText: nil,
      activeTextField: nil, transcriptionModel: nil, llmModel: nil, transcriptionSeconds: nil,
      llmSeconds: nil, totalSeconds: nil
    )
    await fixture.wait("the entry") { !fixture.history.entries.isEmpty }
    let item = try #require(fixture.history.entries.first { $0.id == entry })
    let question = await TimelineEntryDeletion(
      of: item, in: fixture.history, recordsSyncEnabled: false, sessions: fixture.archive
    )
    #expect(!question.copy.message.contains("Command"))
  }
}
