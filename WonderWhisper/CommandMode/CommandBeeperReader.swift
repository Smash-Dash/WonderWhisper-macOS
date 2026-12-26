import Foundation

/// Reads the latest messages of the chat a draft is for, from Beeper Desktop on this Mac. Beeper
/// does not say which chat is open, so its window title has to name exactly one chat. With any
/// doubt nothing is read: another person's messages must never inform a reply.
struct CommandBeeperReader: Sendable {
  static let bundleID = "com.automattic.beeper.desktop"
  /// The longest it may take; Beeper runs on this Mac.
  static let timeLimit: TimeInterval = 1
  static let messageLimit = 20
  static let characterLimit = 4_000

  /// What came of it. Only without a clear match may something else be read in its place.
  enum Outcome: Equatable, Sendable {
    case messages(String)
    case noClearMatch
    /// The chat is known, but it could not be read in time or holds no text.
    case nothing
  }

  var chats: @Sendable (_ title: String) async throws -> (chats: [BeeperChatSummary], hasMore: Bool)
  var messages: @Sendable (_ chatID: String) async throws -> [BeeperMessage]

  func read(
    windowTitle: String?, timeLimit: TimeInterval = CommandBeeperReader.timeLimit
  ) async -> Outcome {
    guard let title = Self.chatTitle(of: windowTitle) else { return .noClearMatch }
    let started = DictationClock.now()
    let found = try? await CommandTimeLimit.run(timeLimit) { try await chats(title) }
    guard let found, let chat = Self.match(title, in: found) else { return .noClearMatch }
    let left = timeLimit - (DictationClock.now() - started)
    guard left > 0, let messages = try? await CommandTimeLimit.run(left, {
      try await messages(chat.id)
    }), let text = Self.text(of: messages) else { return .nothing }
    return .messages(text)
  }

  /// The chat a window title names; nil for Beeper's own name alone.
  static func chatTitle(of windowTitle: String?) -> String? {
    guard let title = CommandPlace.withoutUnread(windowTitle) else { return nil }
    let name = title
      .replacing(#/\s+[-–—|·]\s+Beeper(?:\s+Desktop)?\s*$/#.ignoresCase(), with: "")
      .replacing(#/^\s*Beeper(?:\s+Desktop)?\s+[-–—|·]\s+/#.ignoresCase(), with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty || ["beeper", "beeper desktop"].contains(name.lowercased()) ? nil : name
  }

  /// The one chat with exactly this title. Two of them, or more results than were sent, are doubt.
  static func match(
    _ title: String, in found: (chats: [BeeperChatSummary], hasMore: Bool)
  ) -> BeeperChatSummary? {
    let same = found.chats.filter { plain($0.title) == plain(title) }
    return same.count == 1 && !found.hasMore ? same[0] : nil
  }

  /// The newest messages that fit, oldest first, one line each.
  static func text(of messages: [BeeperMessage]) -> String? {
    let readable = messages.enumerated().filter { _, message in
      message.isDeleted != true && message.isHidden != true && !message.displayText.isEmpty
    }.sorted {
      let (one, other) = ($0.element.timestamp ?? .distantPast, $1.element.timestamp ?? .distantPast)
      return one == other ? $0.offset < $1.offset : one < other
    }
    var lines: [String] = []
    var room = characterLimit
    for (_, message) in readable.suffix(messageLimit).reversed() {
      let sender = message.isSender == true ? "Me" : oneLine(message.displaySender)
      let line = "\(sender): \(oneLine(message.displayText))"
      guard line.count < room else {
        // The newest message is worth its beginning, however long it is.
        if lines.isEmpty { lines.append(String(line.prefix(room))) }
        break
      }
      lines.append(line)
      room -= line.count + 1
    }
    return lines.isEmpty ? nil : lines.reversed().joined(separator: "\n")
  }

  private static func oneLine(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  private static func plain(_ title: String) -> String { oneLine(title).lowercased() }
}

extension CommandBeeperReader {
  /// Beeper Desktop with the address and access token of the Beeper settings.
  static func live(baseURL: String) -> CommandBeeperReader {
    @Sendable func client() -> BeeperAPIClient {
      BeeperAPIClient(accessTokenProvider: {
        KeychainService().getSecret(forKey: AppConfig.beeperAccessTokenAlias)
      })
    }
    @Sendable func settings(_ chatID: String = "") -> BeeperSettings {
      BeeperSettings(baseURLString: baseURL, chatID: chatID, timeout: timeLimit)
    }
    return CommandBeeperReader(
      chats: { try await client().searchChats(title: $0, settings: settings()) },
      messages: { try await client().listMessages(settings: settings($0)).items }
    )
  }
}
