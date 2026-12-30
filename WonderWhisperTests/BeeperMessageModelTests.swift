import Foundation
import Testing
@testable import WonderWhisper

/// Whole Beeper messages through the view model, from the button to the send. The model changes on
/// the way, and a server on this Mac answers for every model but the built-in one, so a request to
/// the wrong one is seen. In this suite because the server's address is a shared test default.
extension LocalLLMServerTests {
  enum ModelChange: CaseIterable, Sendable { case whileStarting, whileRecording, whileTranscribing }

  struct Message: Sendable {
    let recordedFor: String
    let chosenLater: String
    let requestedModels: [String]
    let sent: String
  }

  static let messages = [
    // The built-in model is not downloaded here, so its message keeps the raw transcript.
    Message(recordedFor: LocalCleanupModel.gemma.settingID, chosenLater: "local:chosen-later",
            requestedModels: [], sent: "hello world"),
    Message(recordedFor: "local:recorded-for", chosenLater: "local:chosen-later",
            requestedModels: ["recorded-for"], sent: "Clean text."),
    Message(recordedFor: "local:recorded-for", chosenLater: LocalCleanupModel.gemma.settingID,
            requestedModels: [], sent: "hello world")
  ]

  @Test(.timeLimit(.minutes(3)), arguments: messages, ModelChange.allCases)
  @MainActor func aBeeperMessageGoesToNoModelChosenAfterItsStart(
    _ message: Message, _ change: ModelChange
  ) async throws {
    let answer = Data(#"{"choices":[{"index":0,"message":{"role":"assistant","content":"Clean text."}}]}"#.utf8)
    try await withServer([(200, answer)]) { server, _ in
      let transcript = DictationReplayHarness.Gate()
      if change != .whileTranscribing { transcript.open() }
      var script = DictationReplayHarness.Script()
      script.asrGate = transcript
      let recording = try await BeeperRecording(script, model: message.recordedFor)
      defer { recording.cleanUp() }

      try await recording.start { if change == .whileStarting { recording.choose(message.chosenLater) } }
      if change == .whileRecording { recording.choose(message.chosenLater) }
      recording.viewModel.startBeeperRecording()
      if change == .whileTranscribing {
        try await recording.wait { _ in transcript.arrivalCount > 0 }
        recording.choose(message.chosenLater)
        transcript.open()
      }
      try await recording.wait { _ in !recording.beeper.texts.isEmpty }

      #expect(recording.beeper.texts == [message.sent])
      let models = server.httpRequests.map {
        ((try? JSONSerialization.jsonObject(with: $0.body)) as? [String: Any])?["model"] as? String
      }
      #expect(models == message.requestedModels)
      #expect(recording.chosenModel == message.chosenLater)
    }
  }

  /// A recording that cannot be transcribed goes to no cloud engine and is kept when Private
  /// clean-up is chosen as it starts, before the change or after it.
  @Test(.timeLimit(.minutes(3)), arguments: [
    (LocalCleanupModel.gemma.settingID, "local:chosen-later"),
    ("local:recorded-for", LocalCleanupModel.gemma.settingID)
  ])
  @MainActor func aPrivateBeeperRecordingStaysPrivateWhenTheModelChangesAsItStarts(
    recordedFor: String, chosenLater: String
  ) async throws {
    var script = DictationReplayHarness.Script()
    script.keepsHistory = true
    let recording = try await BeeperRecording(script, model: recordedFor)
    defer { recording.cleanUp() }
    recording.harness.transcriber.setReply(nil)

    try await recording.start { recording.choose(chosenLater) }
    recording.viewModel.startBeeperRecording()
    try await recording.wait { $0.beeper.connectionSucceeded == false }

    #expect(recording.beeper.texts.isEmpty)
    #expect(recording.harness.history?.entries.map(\.captureOutcome) == [.transcriptionFailed])
    #expect(recording.chosenModel == chosenLater)
  }
}

/// A view model with Beeper on that records with the stand-ins of `DictationReplayHarness`.
@MainActor
private struct BeeperRecording {
  let harness: DictationReplayHarness
  let viewModel: DictationViewModel
  let beeper = SentMessages()

  init(_ script: DictationReplayHarness.Script, model: String) async throws {
    harness = try await DictationReplayHarness.make(script)
    let (controller, client) = (harness.controller, beeper)
    // Stored only while the view model loads them, within this main-actor turn: other suites run
    // beside this one and share the test defaults.
    let settings: [String: Any] = [
      "beeper.enabled": true,
      "beeper.chats": try JSONEncoder().encode([BeeperChatEntry(chatID: "chat1", alias: "Sam")]),
      SimpleDefaultsKey.beeperPostProcessingEnabled: true,
      SimpleDefaultsKey.beeperClipboardContextEnabled: false,
      SimpleDefaultsKey.beeperResponseMonitoringEnabled: false
    ]
    let previous = settings.keys.map { ($0, AppConfig.defaults.object(forKey: $0)) }
    settings.forEach { AppConfig.defaults.set($0.value, forKey: $0.key) }
    defer { previous.forEach { AppConfig.defaults.set($0.1, forKey: $0.0) } }
    viewModel = CommandLLMSettingsTests.viewModel(dictationModel: model) {
      DictationViewModel(beeperClient: client, controller: controller)
    }
    let dictation = viewModel.prompts.prompt(withID: SimplePromptKind.dictation.promptID)
    viewModel.transcriptionProviderCache[viewModel.sessionVoiceModel(for: dictation).model] = harness.transcriber
  }

  var chosenModel: String {
    let dictation = viewModel.prompts.prompt(withID: SimplePromptKind.dictation.promptID)
    return viewModel.beeperConfiguration(using: dictation).llmSettings.model
  }

  /// What choosing a dictation model in Settings comes to, without storing it.
  func choose(_ model: String) {
    viewModel.withSyncedSettingsBatch { viewModel.llmModel = model }
    viewModel.prompts = viewModel.prompts.map {
      var prompt = $0
      if prompt.id == SimplePromptKind.dictation.promptID { prompt.llmModelOverride = model }
      return prompt
    }
  }

  /// Presses the button, runs `meanwhile` as soon as Beeper has taken the recording, and returns
  /// once the recorder runs.
  func start(meanwhile: () -> Void) async throws {
    viewModel.startBeeperRecording()
    try await wait { $0.beeper.activeRecordingPromptID != nil }
    meanwhile()
    let deadline = Date().addingTimeInterval(60)
    while await harness.controller.currentState() != .recording {
      try #require(Date() < deadline)
      try await Task.sleep(nanoseconds: 2_000_000)
    }
  }

  func wait(until condition: (DictationViewModel) -> Bool) async throws {
    let deadline = Date().addingTimeInterval(60)
    while !condition(viewModel) {
      try #require(Date() < deadline)
      try await Task.sleep(nanoseconds: 2_000_000)
    }
  }

  func cleanUp() { harness.cleanUp() }
}

/// Keeps what would have been sent to Beeper.
private final class SentMessages: BeeperAPIClient {
  private let lock = NSLock()
  private var sent: [String] = []
  var texts: [String] { lock.withLock { sent } }

  init() { super.init(accessTokenProvider: { nil }) }

  override func send(
    text: String, replyToMessageID: String? = nil, settings: BeeperSettings
  ) async throws -> BeeperSendResponse {
    lock.withLock { sent.append(text) }
    return BeeperSendResponse(chatID: settings.normalizedChatID, pendingMessageID: "pending")
  }
}
