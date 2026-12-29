import Foundation
import os
import Testing
@testable import WonderWhisper

/// A session started with the model inside the app stays with it, also when another one is chosen
/// in Settings before it is over. The writer, the search and the learning step are the real ones;
/// every request they make is stopped and counted before it leaves the process.
@MainActor
@Suite(.serialized)
struct CommandPrivateSessionTests {
  /// Refuses every request and keeps what it held.
  final class Wire: URLProtocol {
    private static let bodies = OSAllocatedUnfairLock(initialState: [String]())
    static var sent: [String] { bodies.withLock { $0 } }

    static func client() -> OpenRouterHTTPClient {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [Wire.self]
      return OpenRouterHTTPClient(
        apiKeyProvider: { "placeholder-key" }, session: URLSession(configuration: configuration))
    }

    static func reset() { bodies.withLock { $0 = [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      var data = request.httpBody ?? Data()
      if let stream = request.httpBodyStream {
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
          let read = stream.read(&buffer, maxLength: buffer.count)
          guard read > 0 else { break }
          data.append(buffer, count: read)
        }
      }
      let body = String(decoding: data, as: UTF8.self)
      Self.bodies.withLock { $0.append(body) }
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
  }

  static let onThisMac = CommandLLMSettings.resolve(
    CommandLLMPreferences(model: LocalCleanupModel.gemma.settingID, timeout: 120),
    dictationModel: "", dictationTimeout: 10)
  static let cloud = CommandWriterTests.settings()

  /// `answers` are what the model inside the app says, one after the other.
  private static func fixture(
    isPrivate: Bool = true, memories: [CommandMemory.Record] = [], answers: [String]
  ) async throws -> CommandUseFixture {
    Wire.reset()
    let left = OSAllocatedUnfairLock(initialState: answers)
    let engine = FakeCleanupEngine { _, _ in
      guard let next = left.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else {
        throw LocalCleanupError.emptyAnswer
      }
      return next
    }
    let writer = CommandWriter(
      client: { _ in Wire.client() }, runtime: LocalCleanupFixture.runtime(engine))
    let fixture = try await CommandUseFixture(memories) { messages, settings in
      try await writer.write(messages, settings: settings) { _ in }
    }
    fixture.command.writer = writer
    let lookup = CommandLookupClient { _ in Wire.client() }
    fixture.command.lookupClient = { try await lookup.search($0, settings: $1) }
    fixture.command.writerSettings = isPrivate ? onThisMac : cloud
    return fixture
  }

  /// Long enough for a request that nothing waits for.
  private static func settle() async throws { try await Task.sleep(for: .milliseconds(400)) }

  // MARK: - Writing

  /// The choice changes while the words are still being transcribed. The other arm shows that the
  /// selection and the memory would be seen here if they were sent.
  @Test(arguments: [true, false])
  func aTurnKeepsTheModelItWasStartedWith(isPrivate: Bool) async throws {
    let fixture = try await Self.fixture(
      isPrivate: isPrivate, memories: [CommandUseFixture.said("Words in memory are a secret")],
      answers: ["<SCOPE>b1</SCOPE>\n<EDIT block=\"b1\">Amber vault</EDIT>"])
    defer { fixture.remove() }
    let controller = fixture.controller
    fixture.world.field.setText("Citrine vault", caret: 0, selected: 13)
    #expect(controller.beginTurn() == .first)
    controller.recordingStarted()
    controller.recordingStopped(keyUp: DictationClock.now())
    fixture.command.writerSettings = Self.cloud
    await controller.receive(
      CommandModeFixture.result("replace Citrine with Amber"), turn: controller.currentTurn)
    if isPrivate {
      await fixture.command.reach(.ready)
      #expect(controller.session?.draft == "Amber vault")
      #expect(Wire.sent.isEmpty)
    } else {
      await fixture.command.wait("the request") { !Wire.sent.isEmpty }
      #expect(Wire.sent[0].contains("Citrine vault") && Wire.sent[0].contains("are a secret"))
    }
  }

  /// Another turn, "Try again" and the second request after a refused answer.
  @Test func everythingLaterInTheSessionStaysToo() async throws {
    let fixture = try await Self.fixture(answers: [
      "<DRAFT>\nHi Rose.\n</DRAFT>",
      // Refused, and asked for again.
      "<SCOPE>b1</SCOPE>\n<EDIT block=\"b9\">Hi</EDIT>", "<SCOPE>b1</SCOPE>\n<EDIT block=\"b9\">Hi</EDIT>",
      "<SCOPE>b1</SCOPE>\n<EDIT block=\"b1\">Hi Rosa.</EDIT>"
    ])
    defer { fixture.remove() }
    await fixture.command.say("hi rose")
    await fixture.command.reach(.ready)
    fixture.command.writerSettings = Self.cloud
    await fixture.command.say("her name is Rosa")
    await fixture.command.reach(.failed(.writing))
    #expect(!fixture.controller.canSearch)
    #expect(fixture.controller.writerSettings.gateway == .thisMac)
    fixture.controller.retry()
    await fixture.command.reach(.ready)
    #expect(fixture.controller.session?.draft == "Hi Rosa.")
    #expect(Wire.sent.isEmpty)
    // A new session is the way to the other model.
    fixture.controller.close()
    await fixture.command.say("hi ben")
    await fixture.command.wait("the request") { !Wire.sent.isEmpty }
    #expect(!Wire.sent[0].contains("Rosa") && !Wire.sent[0].contains("rose"))
  }

  @Test func aChoiceForThisMacCountsAtOnce() async throws {
    let fixture = try await Self.fixture(
      isPrivate: false, answers: ["<DRAFT>\nHi Rose.\n</DRAFT>"])
    defer { fixture.remove() }
    #expect(fixture.controller.beginTurn() == .first)
    fixture.controller.recordingStarted()
    fixture.controller.recordingStopped(keyUp: DictationClock.now())
    fixture.command.writerSettings = Self.onThisMac
    await fixture.controller.receive(
      CommandModeFixture.result("hi rose"), turn: fixture.controller.currentTurn)
    await fixture.command.reach(.ready)
    #expect(Wire.sent.isEmpty)
  }

  // MARK: - Looking up and learning

  @Test func aGapIsNotLookedUpAfterTheChoiceChanged() async throws {
    let fixture = try await Self.fixture(answers: [
      "<READING>mixed</READING>\n<DRAFT>We meet at [look up: address of Orchard Cineleisure].</DRAFT>"
    ])
    defer { fixture.remove() }
    fixture.world.holdsWriter = true
    await fixture.command.say("Hi Tom we meet at seven. Insert the address of Orchard Cineleisure")
    fixture.command.writerSettings = Self.cloud
    fixture.world.holdsWriter = false
    await fixture.command.reach(.ready)
    #expect(fixture.controller.session?.draft?.contains("[look up:") == true)
    #expect(!fixture.controller.offersLookup)
    fixture.controller.retry()
    try await Self.settle()
    #expect(Wire.sent.isEmpty && fixture.world.searches.isEmpty)
  }

  /// What is learnt goes with later requests, so a private session teaches nothing at all.
  @Test(arguments: [true, false])
  func nothingIsLearntFromAPrivateDraft(switches: Bool) async throws {
    let fixture = try await Self.fixture(answers: ["<DRAFT>\nHi Rose.\n</DRAFT>", "<NONE/>"])
    defer { fixture.remove() }
    await fixture.command.say("hi rose")
    await fixture.command.reach(.ready)
    fixture.controller.edit("Hi Rose. Cheers, Arlette")
    if switches { fixture.command.writerSettings = Self.cloud }
    await fixture.paste()
    try await Self.settle()
    #expect(fixture.world.inserted == ["Hi Rose. Cheers, Arlette"])
    #expect(Wire.sent.isEmpty)
    #expect(await fixture.onDisk().isEmpty)
  }

  // MARK: - Afterwards

  @Test func aReopenedSessionStaysToo() async throws {
    let fixture = try await Self.fixture(answers: [
      "<DRAFT>\nHi Rose.\n</DRAFT>", "<SCOPE>b1</SCOPE>\n<EDIT block=\"b1\">Hi Rosa.</EDIT>",
      "<DRAFT>\nHi Ben.\n</DRAFT>", "<SCOPE>b1</SCOPE>\n<EDIT block=\"b1\">Hello Rosa.</EDIT>"
    ])
    defer { fixture.remove() }
    await fixture.command.say("hi rose")
    await fixture.command.reach(.ready)
    fixture.controller.close()
    fixture.command.writerSettings = Self.cloud
    await fixture.command.reopen()
    await fixture.command.say("her name is Rosa")
    await fixture.command.reach(.ready)
    #expect(fixture.controller.session?.draft == "Hi Rosa." && Wire.sent.isEmpty)
    fixture.controller.close()

    // From the list, where only what is on disk is left of it.
    fixture.command.writerSettings = Self.onThisMac
    await fixture.command.say("hi ben")
    await fixture.command.reach(.ready)
    fixture.command.writerSettings = Self.cloud
    try await CommandRecentSessionsTests.open(fixture)
    #expect(fixture.controller.session?.draft == "Hi Rosa.")
    await fixture.command.say("say hello")
    await fixture.command.reach(.ready)
    #expect(fixture.controller.session?.draft == "Hello Rosa.")
    fixture.controller.edit("Hello Rosa. Cheers, Arlette")
    await fixture.paste()
    try await Self.settle()
    #expect(Wire.sent.isEmpty)
  }

  /// "Like my last one" takes a draft out of its session into another.
  @Test(arguments: [true, false])
  func aPrivateDraftGoesIntoNoCloudRequest(isPrivate: Bool) async throws {
    let fixture = try await Self.fixture(answers: [
      "<DRAFT>\nCanary for Rose.\n</DRAFT>", "<DRAFT>\nCanary for Ben.\n</DRAFT>"
    ])
    defer { fixture.remove() }
    await fixture.command.say("canary for rose")
    await fixture.command.reach(.ready)
    await fixture.paste()
    fixture.controller.close()
    // It is not in the field any more either, which every model may read.
    fixture.world.field.setText("", caret: 0)
    fixture.command.writerSettings = isPrivate ? Self.onThisMac : Self.cloud
    await fixture.command.say("write one to Ben like the one I sent today")
    if isPrivate {
      await fixture.command.reach(.ready)
      #expect(fixture.controller.session?.references.map(\.text) == ["Canary for Rose."])
      #expect(Wire.sent.isEmpty)
    } else {
      await fixture.command.wait("the request") { !Wire.sent.isEmpty }
      #expect(Wire.sent[0].contains("could not be found") && !Wire.sent[0].contains("Canary"))
    }
  }

  /// A file from before there was this model says nothing about it.
  @Test func anOlderSessionIsNotPrivate() throws {
    let stored = CommandStoredSession(
      id: UUID(), date: Date(), appName: nil, bundleID: nil, session: CommandSession().kept,
      pasted: nil, learntVersions: 0)
    let data = try JSONEncoder().encode(stored)
    #expect(!String(decoding: data, as: UTF8.self).contains("isPrivate"))
    #expect(try JSONDecoder().decode(CommandStoredSession.self, from: data).isPrivate == nil)
  }

  /// The recording of a later turn is as private as the first one, and its model reads ahead.
  @Test func theRecordingOfALaterTurnStaysToo() {
    let vm = CommandLLMSettingsTests.viewModel()
    defer { CommandLLMPreferences.Key.all.forEach { AppConfig.defaults.removeObject(forKey: $0) } }
    let prompt = vm.prompts.prompt(withID: SimplePromptKind.command.promptID)
    #expect(!vm.makeConfiguration(using: prompt).keepsRecordingOnMac)
    let configuration = vm.makeConfiguration(
      using: prompt, commandModel: vm.commandLLMSettings.onThisMac.model)
    #expect(configuration.keepsRecordingOnMac && configuration.localCommandStart != nil)
    #expect(LocalCleanupModel.isBuiltIn(configuration.llmSettings.model))
  }
}
