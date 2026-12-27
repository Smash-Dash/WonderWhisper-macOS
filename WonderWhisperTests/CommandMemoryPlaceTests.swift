import Foundation
import Testing
@testable import WonderWhisper

/// Which app a spoken instruction is for. A name that is not clear must never end up everywhere.
struct CommandMemoryPlaceTests {
  static let apps = [
    ("Slack", "test.slack"), ("Mail", "com.apple.mail"), ("Messages", "com.apple.MobileSMS"),
    ("Notes", "com.apple.Notes"), ("Numbers", "com.apple.Numbers"), ("Google Chrome", "test.chrome"),
    ("Microsoft Word", "test.word"), ("Visual Studio Code", "test.code"), ("Bear", "test.bear"),
    ("Slack Notes", "test.slacknotes"), ("\u{200E}WhatsApp", "test.whatsapp"),
    ("Adobe Photoshop 2026", "test.photoshop"), ("Twice", "test.one"), ("Twice", "test.two"),
    ("Pages", "com.apple.Pages"), ("Reminders", "com.apple.reminders"),
    ("Calendar", "com.apple.iCal")
  ].map { CommandInstalledApp(name: $0.0, bundleID: $0.1) }

  private static func place(_ said: String, front: String? = "com.apple.mail") -> String? {
    guard let request = CommandMemoryRequest(turns: [said], reading: .instruction, marked: []) else {
      return nil
    }
    let place = CommandMemoryPlace(
      of: request, front: apps.first { $0.bundleID == front }, apps: apps
    )
    if !CommandMemoryPlace.mayNameAnApp(request) { #expect(place == .everywhere) }
    switch place {
    case .everywhere: return "everywhere"
    case .unclear: return "unclear"
    case .app(let app): return app.bundleID
    }
  }

  @Test(arguments: [
    ("In Slack, never use full stops", "test.slack"), ("In Slack never use full stops", "test.slack"),
    ("Never use emojis in slack", "test.slack"), ("Never use emojis on WhatsApp", "test.whatsapp"),
    ("Remember, in Slack always start with Hi", "test.slack"),
    ("Make it shorter, and in Slack, please never use emojis", "test.slack"),
    ("Always use bullet points in the Notes app", "com.apple.Notes"),
    ("Always use bullet points in my notes app", "com.apple.Notes"),
    ("Always use bullet points in Slack Notes", "test.slacknotes"),
    ("Always write links out in Chrome", "test.chrome"), ("In Word, always use headings", "test.word"),
    ("Always write short names in Photoshop", "test.photoshop"),
    ("Always sign off with Sam in Slack", "test.slack"),
    ("In this app, always use emojis", "com.apple.mail"),
    ("Always use emojis in this app", "com.apple.mail"), ("Never use emojis in mail", "com.apple.mail"),
    // What follows is no second app.
    ("In Slack, always use figures for numbers and dates", "test.slack"),
    ("Never use emojis in Slack and always sign off with Sam", "test.slack"),
    ("Always use emojis in Slack, please", "test.slack"),
    ("Always keep it short in Slack, I'm casual", "test.slack"),
    ("Always start with Hi in Slack, or Hey", "test.slack"),
    // Discord is not on this Mac, and could be any word.
    ("Never use emojis in Slack or Discord", "test.slack"),
    ("In Slack, Discord, never use emojis", "test.slack")
  ])
  func aNamedAppOfThisMacIsFound(_ said: String, _ app: String) { #expect(Self.place(said) == app) }

  @Test(arguments: [
    // Not on this Mac, small letters that can mean any message, two apps, two with one name.
    "In Discord, never use full stops", "Never use emojis in the Telegram app",
    "Never use emojis in messages", "Always use bullet points in notes",
    "Never use emojis in Slack and in Messages", "Never use emojis in Twice",
    "Never use emojis in another app", "Always use emojis in Slack. Never use emojis in Mail",
    // A capital letter somewhere in the name.
    "In iMessage, never use full stops", "Never use emojis in iTerm",
    "In 1Password, never use emojis",
    // A second app of this Mac.
    "In Slack and Mail, never use emojis", "Never use emojis in Slack and Mail",
    "In Slack, Mail and Notes, never use emojis", "In Slack and Numbers, never use emojis",
    "Never use emojis in the Slack app and the Mail app",
    "Always use emojis in this app and Slack", "In emails and Slack, never use emojis",
    "In slack and mail, never use emojis"
  ])
  func aNameThatIsNotClearIsNeverEverywhere(_ said: String) {
    #expect(Self.place(said) == "unclear")
  }

  @Test(arguments: [
    "Always sign off with Sam", "Always sign off with Slack", "Always write in French",
    "Always write in British English", "In emails, never use emojis", "Never write on Sundays",
    "Always use figures for numbers", "Always write dates in ISO format",
    "Always say hello in Swiss German", "Never use emojis in any app",
    "Always use short words for customers", "Always write names in full in December",
    // Ordinary words in small letters, whatever follows them.
    "Always use figures for numbers and reminders",
    "Always use digits for numbers and calendar events",
    "Always use bullet points for pages and notes", "Always use figures for numbers, Sam",
    "Never use emojis in emails, I'd rather keep them plain",
    "Always sign off with Thanks in emails, or Cheers"
  ])
  func otherWordsNameNoApp(_ said: String) { #expect(Self.place(said) == "everywhere") }

  @Test func withoutTheAppInFrontThisAppIsNotClear() {
    #expect(Self.place("Always use emojis in this app", front: nil) == "unclear")
    #expect(Self.place("In Slack, never use emojis", front: nil) == "test.slack")
  }

  /// The scope says it already. Anything more about when it holds stays.
  @Test func onlyTheAppItselfIsLeftOutOfTheWords() throws {
    func statement(_ said: String) throws -> String {
      let request = try #require(
        CommandMemoryRequest(turns: [said], reading: .instruction, marked: [])
      )
      return request.statement(for: CommandMemoryPlace(of: request, front: nil, apps: Self.apps))
    }
    #expect(try statement("In Slack, never use emojis") == "Never use emojis")
    #expect(try statement("In Slack channels, never use emojis")
      == "In Slack channels, never use emojis")
    #expect(try statement("When I write to Anna in Slack, never use emojis")
      == "When I write to Anna in Slack, never use emojis")
  }

  /// Reads the names of the apps on the Mac that runs the tests, and nothing else.
  @Test func theAppsOfThisMacAreFound() {
    let names = Dictionary(
      CommandInstalledApp.onThisMac().map { ($0.bundleID, $0.name) }
    ) { first, _ in first }
    #expect(names["com.apple.TextEdit"] != nil && names["com.apple.Terminal"] != nil)
    #expect(names.values.allSatisfy { !$0.hasSuffix(".app") })
  }
}
