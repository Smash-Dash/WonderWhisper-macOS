import Foundation
import Testing
@testable import WonderWhisper

struct LiveSystemAccessTests {
  @Test func onlyAnOrdinaryLaunchMayUseLiveSystemAccess() {
    let app = ["/Applications/WonderWhisper.app/Contents/MacOS/WonderWhisper"]
    #expect(LiveSystemAccess.isAllowed(runsHeadless: false, arguments: app))
    #expect(LiveSystemAccess.isAllowed(
      runsHeadless: false, arguments: app + [AccessibilityTrust.noPromptArgument]
    ))
    #expect(!LiveSystemAccess.isAllowed(runsHeadless: true, arguments: app))
    for argument in ["--qwen-self-test", "--cleanup-self-test"] {
      #expect(!LiveSystemAccess.isAllowed(runsHeadless: false, arguments: app + [argument, "x"]))
    }
  }

  @Test func theTestHostMayNotSendOrListen() {
    #expect(!LiveSystemAccess.isAllowed)
    #expect(!AccessibilityTrust.canPostSyntheticEvents())
  }

  /// Refused before the clipboard, the app in front or any menu is touched.
  @Test func theTestHostPastesNothing() {
    #expect(InsertionService().insert("The invented parcel is here.") == .qaGuard)
  }

  /// A new call to one of these must come with the check.
  @Test func everyFileThatUsesLiveSystemAccessAsksFirst() throws {
    let calls = [
      "CGEvent.tapCreate(", "RegisterEventHotKey(", "addGlobalMonitorForEvents(", ".post(tap:",
      "postToPid(", "kAXPressAction", ".executeAndReturnError(", "AVAudioEngine()",
      "AVAudioRecorder(url:"
    ]
    let sources = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("WonderWhisper", isDirectory: true)
    let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    var users = 0
    for case let file as URL in files where file.pathExtension == "swift" {
      let text = try String(contentsOf: file, encoding: .utf8)
      guard calls.contains(where: text.contains) else { continue }
      users += 1
      #expect(
        text.contains("LiveSystemAccess.") || text.contains("canPostSyntheticEvents()"),
        "\(file.lastPathComponent)"
      )
    }
    #expect(users >= 10)
  }
}
