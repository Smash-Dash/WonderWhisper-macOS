import Foundation
import Testing
@testable import WonderWhisper

/// One store for the whole app, opened once and read again by itself when that can help.
@MainActor
struct CommandMemoryLibraryTests {
  typealias Fixture = CommandMemoryFixture

  @Test func theStoreIsMadeOnceForEverybodyAndNotBeforeItIsNeeded() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let root = fixture.root
    var made = 0
    let library = CommandMemoryLibrary(
      makeStore: { made += 1; return await CommandMemoryStore(supportRoot: root) }, pause: {}
    )
    #expect(library.store == nil && made == 0)
    async let one = library.open()
    async let two = library.open()
    let stores = await [one, two]
    #expect(stores[0] === stores[1] && library.store === stores[0])
    #expect(await library.open() === stores[0])
    #expect(made == 1)
  }

  @Test func launchReturnsBeforeTheStoreIsOpened() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let library = fixture.library()
    library.openAfterLaunch(delay: .milliseconds(1))
    #expect(library.store == nil)
    for _ in 0..<200 where library.store == nil { try await Task.sleep(for: .milliseconds(20)) }
    #expect(library.store?.loadStatus == .ready)
  }

  @Test func anUnavailableStoreIsReadAgainOnce() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try Data(#"{"version":2}"#.utf8).write(to: fixture.file)
    let root = fixture.root
    let readable = try JSONEncoder().encode(CommandMemory())
    let file = fixture.file
    let recovers = CommandMemoryLibrary(
      makeStore: { await CommandMemoryStore(supportRoot: root) },
      pause: { try? readable.write(to: file) }
    )
    #expect(await recovers.open().loadStatus == .ready)

    try Data(#"{"version":2}"#.utf8).write(to: fixture.file)
    let stays = fixture.library()
    #expect(await stays.open().loadStatus == .unavailable)
  }
}
