import Foundation
import Testing
@testable import WonderWhisper

/// Also runs unchanged against the app sources from before memory was added.
@MainActor
struct CommandMemoryCompatibilityTests {
  @Test func launchIgnoresMemoryFiles() throws {
    _ = try #require(AppConfig.testScratchApplicationSupport)
    let directory = AppStoragePaths.appSupportRoot().appendingPathComponent("CommandMemory")
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: directory) }
    let file = directory.appendingPathComponent("memory.json")
    let data = Data(#"{"version":1,"records":[],"forgotten":[]}"#.utf8)
    try data.write(to: file)
    let pending = directory.appendingPathComponent("pending-interrupted")
    try Data("{".utf8).write(to: pending)

    let vm = DictationViewModel()
    #expect(!vm.isInitializing)
    #expect(ConversationHistoryStore().loadHistory(for: UUID()).isEmpty)
    #expect(try Data(contentsOf: file) == data)
    #expect(try Data(contentsOf: pending) == Data("{".utf8))
  }
}
