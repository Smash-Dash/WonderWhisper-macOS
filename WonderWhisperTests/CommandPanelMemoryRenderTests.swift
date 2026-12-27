import AppKit
import SwiftUI
import Testing
@testable import WonderWhisper

/// Draws the list of earlier sessions and everything the panel says of memory to PNG, like
/// `CommandPanelRenderTests` and with the same opt-in. The words are made up.
@MainActor
struct CommandPanelMemoryRenderTests {
  private static let outputDirectory = ProcessInfo.processInfo.environment["WW_RENDER_DIR"]

  private struct Picture {
    let name: String
    let content: CommandPanelContent
    var recent: CommandRecentSessions?
    var title: String? = "Re: Kitchen refit"
    var maximumHeight: CGFloat = 480
  }

  private static func content(
    _ session: CommandSession, clock: Bool? = true,
    _ change: (inout CommandPanelContent) -> Void = { _ in }
  ) -> CommandPanelContent {
    var content = CommandPanelContent(session: session, liveText: "", shortcut: "Right ⌥")
    content.canShowRecent = clock
    change(&content)
    return content
  }

  private static let samples: [(String, String, String, Int)] = [
    ("Running 10 minutes late, sorry. Order me a flat white?", "Messages", "com.apple.MobileSMS", 2),
    ("Notes from the supplier call: lead time is 3 weeks now", "Notes", "com.apple.Notes", 4),
    ("Hi Priya, thanks for the plan. The second phase looks right", "Mail", "com.apple.mail", 1),
    ("Can we move the walkthrough to Thursday?", "Messages", "com.apple.MobileSMS", 3),
    ("Reminder: the plumber comes back on Tuesday", "Calendar", "com.apple.iCal", 1)
  ]

  /// A list with `count` rows, as it is once its files are read.
  private static func recent(_ count: Int, in root: URL) async throws -> CommandRecentSessions {
    let archive = CommandSessionArchive(
      historyDirectory: root.appendingPathComponent(UUID().uuidString),
      queue: DispatchQueue(label: "render")
    )
    let start = Calendar.current.startOfDay(for: Date())
    for index in 0..<count {
      let sample = samples[index % samples.count]
      var session = try CommandSessionTests.written(sample.0)
      for _ in 1..<sample.3 {
        let ticket = try CommandSessionTests.say("again", in: &session)
        CommandSessionTests.answer(sample.0, ticket: ticket, in: &session)
      }
      let date = index == 0 ? start.addingTimeInterval(60)
        : start.addingTimeInterval(Double(index < 3 ? -3_600 * index : -86_400 * index * 2))
      archive.save(
        CommandStoredSession(
          id: UUID(), date: date, appName: sample.1, bundleID: sample.2, session: session.kept,
          pasted: nil, learntVersions: 0
        ), entry: CommandUseFixture.entry(in: archive)
      )
    }
    let recent = CommandRecentSessions(archive: archive)
    recent.open(without: UUID())
    for _ in 0..<200 where recent.rows == nil { try await Task.sleep(for: .milliseconds(10)) }
    return recent
  }

  private static func pictures(in root: URL) async throws -> [Picture] {
    let states = Dictionary(uniqueKeysWithValues: try CommandPanelRenderTests.states()
      .map { ($0.0, $0.1) })
    func state(_ name: String) throws -> CommandSession { try #require(states[name]) }
    let last = try state("27-draft-last"), short = try state("05-ready")
    let line = try CommandSessionTests.written("Yes, that works for me.")
    let earlier = try #require(CommandSession(kept: last.kept))
    let scrolled = try await recent(14, in: root)
    scrolled.select(9)
    let gone = try await recent(1, in: root)
    _ = await gone.load(UUID())
    let saved = [
      "Use British spelling", "Always sign off with “Sam”", "Start with “Hi” and the first name",
      "Write dates as 14 December, without the year, unless the date is in another year than this "
        + "one and could be mistaken for a date that has already passed"
    ]
    func remembering(
      _ session: CommandSession, open: Bool = false, _ notice: CommandMemoryUse.Notice? = nil
    ) -> CommandPanelContent {
      content(session) {
        $0.memories = .init(statements: saved, isListOpen: open, isRemovable: true)
        if let notice {
          var canUndo = false
          if case .saved = notice { canUndo = true }
          $0.memoryNotice = .init(
            text: CommandPanelCopy.memory(notice), isProblem: notice.isProblem, canUndo: canUndo
          )
        }
      }
    }
    var crowded = try state("36-sources-and-context")
    crowded.add(CommandReference(kind: .earlierDraft, text: "x", turn: 1))
    return [
      Picture(name: "45-clock", content: content(last)),
      Picture(name: "46-recent", content: content(last), recent: try await recent(3, in: root)),
      Picture(name: "47-recent-scrolled", content: content(last), recent: scrolled),
      Picture(name: "48-recent-short-panel", content: content(line),
              recent: try await recent(5, in: root)),
      Picture(name: "49-recent-empty", content: content(line), recent: try await recent(0, in: root)),
      Picture(name: "50-recent-gone", content: content(short), recent: gone),
      Picture(name: "51-clock-while-writing", content: content(try state("04-writing"), clock: false)),
      Picture(name: "52-earlier-session", content: content(earlier), title: nil),
      Picture(name: "53-memories", content: remembering(short)),
      Picture(name: "54-memories-listed", content: remembering(short, open: true)),
      Picture(name: "55-saved-everywhere",
              content: remembering(short, .saved("Always sign off with “Sam”", app: nil))),
      Picture(name: "56-saved-for-app",
              content: remembering(line, .saved("Never use exclamation marks in Mail", app: "Mail"))),
      Picture(name: "57-memory-removed", content: remembering(line, .undone)),
      Picture(name: "58-memory-not-saved", content: remembering(line, .notSaved)),
      Picture(name: "59-memory-full", content: remembering(line, .full)),
      Picture(name: "60-memory-cannot-undo", content: remembering(line, .cannotUndo)),
      Picture(name: "61-memory-unavailable", content: content(line) {
        $0.memoryNotice = .init(text: CommandPanelCopy.memory(.unavailable), isProblem: true)
      }),
      Picture(name: "62-everything", content: remembering(crowded, open: true)),
      Picture(name: "63-memories-long-draft",
              content: remembering(try state("07-ready-long"), open: true, .undone)),
      Picture(name: "64-fifteen-memories", content: content(short) {
        $0.memories = .init(
          statements: (0..<15).map { saved[$0 % saved.count] }, isListOpen: true, isRemovable: true
        )
      }),
      Picture(name: "65-memory-unclear-app", content: remembering(line, .unclearApp)),
      Picture(name: "66-memory-not-undone", content: remembering(line, .notUndone))
    ]
  }

  @Test(.enabled(if: outputDirectory != nil))
  func renderMemoryAndEarlierSessions() async throws {
    let directory = URL(fileURLWithPath: try #require(Self.outputDirectory))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("WWRecent-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Mail.app")
    for scheme in [ColorScheme.dark, .light] {
      var stages: [(String, NSWindow, NSView)] = []
      for picture in try await Self.pictures(in: root) {
        let window = NSWindow(
          contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: 700),
          styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: CommandPanelView(
          content: picture.content, recent: picture.recent, icon: icon, appName: "Mail",
          windowTitle: picture.title, maximumHeight: picture.maximumHeight,
          onAction: { _ in }, onEdit: { _, _ in }, onUnlock: { _ in }
        )
        .padding(40)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(scheme))
        window.contentView = host
        window.orderFrontRegardless()
        window.alphaValue = 0.01
        stages.append((picture.name, window, host))
      }
      try await Task.sleep(for: .seconds(1))
      for (name, window, host) in stages {
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        window.close()
        let suffix = scheme == .dark ? "dark" : "light"
        try rep.representation(using: .png, properties: [:])?
          .write(to: directory.appendingPathComponent("\(name)-\(suffix).png"))
      }
    }
  }
}
