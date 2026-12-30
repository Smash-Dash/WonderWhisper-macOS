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

      try await recording.start { if change == .whileStarting { $0.simpleSelectedModel = message.chosenLater } }
      if change == .whileRecording { recording.viewModel.simpleSelectedModel = message.chosenLater }
      recording.viewModel.startBeeperRecording()
      if change == .whileTranscribing {
        try await recording.wait { _ in transcript.arrivalCount > 0 }
        recording.viewModel.simpleSelectedModel = message.chosenLater
        transcript.open()
      }
      try await recording.wait { _ in !recording.beeper.texts.isEmpty }

      #expect(recording.beeper.texts == [message.sent])
      let models = server.httpRequests.map {
        ((try? JSONSerialization.jsonObject(with: $0.body)) as? [String: Any])?["model"] as? String
      }
      #expect(models == message.requestedModels)
    }
  }

  /// What may help with a recording that cannot be transcribed is settled at the start too: a
  /// private one goes to no cloud engine and is kept.
  @Test(.timeLimit(.minutes(3)))
  @MainActor func aPrivateBeeperRecordingStaysPrivateWhenTheModelChangesAsItStarts() async throws {
    var script = DictationReplayHarness.Script()
    script.keepsHistory = true
    let recording = try await BeeperRecording(script, model: LocalCleanupModel.gemma.settingID)
    defer { recording.cleanUp() }
    recording.harness.transcriber.setReply(nil)

    try await recording.start { $0.simpleSelectedModel = "local:chosen-later" }
    recording.viewModel.startBeeperRecording()
    try await recording.wait { $0.beeper.connectionSucceeded == false }

    #expect(recording.beeper.texts.isEmpty)
    #expect(recording.harness.history?.entries.map(\.captureOutcome) == [.transcriptionFailed])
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
    viewModel = CommandLLMSettingsTests.viewModel(dictationModel: model) {
      DictationViewModel(beeperClient: client, controller: controller)
    }
    let dictation = viewModel.prompts.prompt(withID: SimplePromptKind.dictation.promptID)
    viewModel.transcriptionProviderCache[viewModel.sessionVoiceModel(for: dictation).model] = harness.transcriber
    viewModel.beeper.responseMonitoringEnabled = false
    viewModel.beeper.clipboardContextEnabled = false
    viewModel.beeper.postProcessingEnabled = true
    viewModel.beeper.chats = [BeeperChatEntry(chatID: "chat1", alias: "Sam")]
    viewModel.beeper.isEnabled = true
  }

  /// Presses the button, runs `meanwhile` as soon as Beeper has taken the recording, and returns
  /// once the recorder runs.
  func start(meanwhile: (DictationViewModel) -> Void) async throws {
    viewModel.startBeeperRecording()
    try await wait { $0.beeper.activeRecordingPromptID != nil }
    meanwhile(viewModel)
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

  func cleanUp() {
    viewModel.beeper.isEnabled = false
    [
      "beeper.enabled", "beeper.chats", "llm.model", SimpleDefaultsKey.selectedModel,
      SimpleDefaultsKey.beeperPostProcessingEnabled, SimpleDefaultsKey.beeperClipboardContextEnabled,
      SimpleDefaultsKey.beeperResponseMonitoringEnabled
    ].forEach { AppConfig.defaults.removeObject(forKey: $0) }
    harness.cleanUp()
  }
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
