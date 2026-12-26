import Foundation
import Testing
@testable import WonderWhisper

/// Also runs unchanged against the app sources from before memory was added.
@MainActor
struct CommandMemoryCompatibilityTests {
  @Test func launchIgnoresMemoryFiles() throws {
    _ = try #require(AppConfig.testScratchApplicationSupport)
    let root = AppStoragePaths.appSupportRoot()
    let fm = FileManager.default
    // The retired four-message store used one messages file per prompt.
    let conversations = root.appendingPathComponent("ConversationHistory/conversations")
    try fm.createDirectory(at: conversations, withIntermediateDirectories: true)
    let legacy = conversations.appendingPathComponent("\(UUID().uuidString)_messages.json")
    let messages = Data("""
      [ { "id": "\(UUID().uuidString)", "role": "user",
          "content": "Legacy fixture", "timestamp": "2025-01-01T00:00:00Z" } ]
      """.utf8)
    try messages.write(to: legacy)
    defer { try? fm.removeItem(at: legacy) }

    let directory = root.appendingPathComponent("CommandMemory")
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: directory) }
    let file = directory.appendingPathComponent("memory.json")
    let data = Data(#"{"version":1,"records":[],"forgotten":[]}"#.utf8)
    try data.write(to: file)
    let pending = directory.appendingPathComponent("pending-interrupted")
    try Data("{".utf8).write(to: pending)

    let vm = DictationViewModel()
    #expect(!vm.isInitializing)
    #expect(try Data(contentsOf: legacy) == messages)
    #expect(try Data(contentsOf: file) == data)
    #expect(try Data(contentsOf: pending) == Data("{".utf8))
  }
}
