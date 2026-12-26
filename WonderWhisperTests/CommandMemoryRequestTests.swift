import Foundation
import Testing
@testable import WonderWhisper

/// Which words of a turn are saved as a memory at once, and which are only text.
struct CommandMemoryRequestTests {
  private static func request(
    _ turns: String..., reading: CommandReading? = .instruction, marked: [String] = [],
    app: String? = "Slack"
  ) -> CommandMemoryRequest? {
    CommandMemoryRequest(turns: turns, reading: reading, marked: marked, appName: app)
  }

  @Test(arguments: [
    ("Always sign off with Thanks", "Always sign off with Thanks"),
    ("Never use exclamation marks.", "Never use exclamation marks"),
    ("Remember to use British spelling", "Use British spelling"),
    ("Remember that I sign off with Sam.", "I sign off with Sam"),
    ("From now on, keep it to two sentences", "Keep it to two sentences"),
    ("Shorter please, and always start with Hi", "Always start with Hi"),
    ("Make it warmer. Always use my first name. Thanks", "Always use my first name")
  ])
  func aRequestIsSavedInTheUsersOwnWords(_ said: String, _ saved: String) {
    #expect(Self.request(said)?.statement == saved)
  }

  @Test(arguments: [
    "Make it shorter", "Never mind", "Say that we never close", "Remember", "Always",
    "Tell them the door is always open"
  ])
  func otherInstructionsSaveNothing(_ said: String) {
    #expect(Self.request(said) == nil)
  }

  /// The same words as text to write up. Only the reading differs.
  @Test func dictatedWordsAreNeverSaved() {
    let words = "Always lock the back door and never leave the key outside"
    #expect(Self.request(words) != nil)
    #expect(Self.request(words, reading: .content) == nil)
    #expect(Self.request(words, reading: .content, marked: [words]) == nil)
    #expect(Self.request(words, reading: nil, marked: [words]) == nil)
  }

  @Test func aTurnThatIsBothSavesOnlyWhatTheWriterMarked() {
    let turn = "Tell Anna we are always open on Sundays. Always sign off with Sam."
    #expect(Self.request(turn, reading: .mixed) == nil)
    #expect(Self.request(turn, reading: .mixed, marked: ["always sign off with Sam"])?.statement
      == "Always sign off with Sam")
    // Never the writer's words: a mark that is not in the turn saves nothing.
    #expect(Self.request(turn, reading: .mixed, marked: ["always write in French"]) == nil)
  }

  @Test func theMarkEndsWhatIsSaved() {
    #expect(Self.request(
      "Always sign off with Sam and make this one shorter", marked: ["always sign off with Sam"]
    )?.statement == "Always sign off with Sam")
  }

  @Test func itIsForAllAppsUnlessTheWordsNameThisOne() {
    #expect(Self.request("Always use emojis")?.isForApp == false)
    #expect(Self.request("In this app, always use emojis")?.isForApp == false)
    #expect(Self.request("Always use emojis in this app")?.isForApp == true)
    #expect(Self.request("Never use emojis in Slack")?.isForApp == true)
    #expect(Self.request("Never use emojis in Mail")?.isForApp == false)
  }

  @Test func theTopicComesFromTheListAndNotFromAModel() {
    typealias Topic = CommandMemoryTopic
    #expect(Topic.preference("Always sign off with Sam").topic == "sign-off")
    #expect(Topic.preference("Sign off with Thanks", suggested: "spelling").topic == "sign-off")
    #expect(Topic.preference("Call them clients", suggested: "tone").topic == "tone")
    let own = Topic.preference("Call them clients", suggested: "everything")
    #expect(own.topic == Topic.preference("Call them clients").topic && own.topic != "everything")
  }
}
