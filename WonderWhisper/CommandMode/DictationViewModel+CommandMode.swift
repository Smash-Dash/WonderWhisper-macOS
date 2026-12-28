import AppKit
import Foundation

/// Joins Command Mode sessions to the recording and transcription every dictation uses. Nothing
/// here touches the cleanup or the paste of a dictation.
extension DictationViewModel {
  func makeCommandMode() -> CommandModeController {
    let screen = ScreenContextService()
    let writer = CommandWriter { keyAlias in
      OpenRouterHTTPClient(apiKeyProvider: { KeychainService().getSecret(forKey: keyAlias) })
    }
    let lookup = CommandLookupClient { keyAlias in
      OpenRouterHTTPClient(apiKeyProvider: { KeychainService().getSecret(forKey: keyAlias) })
    }
    let recording: DictationController = controller
    let history = history
    let sessions = CommandSessionArchive(historyDirectory: history.historyDirectory)
    let commandMode = CommandModeController(services: CommandModeServices(
      target: { screen.keyDownTarget(sessionEpoch: 0) },
      place: { CommandPlaceReader.live.place(of: $0) },
      askToExpose: {
        AppAccessibilitySwitch.live($0.processIdentifier).turnOn(bundleID: $0.bundleID)
      },
      probeSelection: { screen.probeSelection(in: $0) },
      selectedText: { screen.selectedText(in: $0) },
      fieldText: { screen.activeTextField(in: $0) },
      text: { screen.text(of: $0, in: $1) },
      holdKeys: { CommandKeyHold.begin() },
      windowText: {
        CommandWindowTextReader().read(
          LiveContextAXElement(processIdentifier: $0.processIdentifier),
          in: $0.window?.windowNumber
        )
      },
      messages: { [weak self] target in
        guard target.bundleID == CommandBeeperReader.bundleID, let beeper = self?.beeper,
              beeper.isEnabled else { return nil }
        return .live(baseURL: beeper.baseURLString)
      },
      notes: {
        guard MeetingAskPreferences.searchNotes(),
              let vault = MeetingObsidianPreferences.vaultRootPath() else { return nil }
        return CommandNotesReader(vaultPath: vault)
      },
      lookUp: { try await lookup.search($0, settings: $1) },
      openPage: { page in
        // Asked with the page's own address, macOS could name another app that claims it.
        guard page.scheme == "https" else { return }
        guard let anyPage = URL(string: "https://"),
              let browser = NSWorkspace.shared.urlForApplication(toOpen: anyPage) else {
          NSWorkspace.shared.open(page)
          return
        }
        NSWorkspace.shared.open(
          [page], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration()
        )
      },
      write: { try await writer.write($0, settings: $1, onText: $2) },
      prepareInsertion: { await recording.prepareCommandDraft(for: $0.bundleID) },
      discardInsertion: { await recording.discardCommandDraft() },
      insert: { await recording.insertCommandDraft($0, target: $1) },
      save: { record in
        Task {
          let entry = await history.append(record)
          if let session = record.session { sessions.save(session, entry: entry) }
        }
      },
      discard: { try? FileManager.default.removeItem(at: $0) },
      copy: { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
      },
      writerSettings: { [weak self] in
        self?.commandLLMSettings ?? CommandLLMSettings.resolve(
          CommandLLMPreferences(), dictationModel: "", dictationTimeout: 0
        )
      },
      preferences: { [weak self] in self?.commandPreferences ?? CommandPreferences() },
      memory: CommandMemoryUse(library: .shared) {
        try await writer.write($0, settings: $1) { _ in }
      },
      sessions: sessions
    ))
    commandMode.cancelRecording = { [weak self] in self?.cancel() }
    return commandMode
  }

  func makeCommandPanel() -> CommandPanelController {
    CommandPanelController(
      commandMode: commandMode,
      shortcut: { [weak self] in
        (self?.simpleCommand.selection ?? .rightOption).keycap
      },
      level: audioLevelPublisher,
      heard: sonioxPreviewTextPublisher
    )
  }

  private var commandPreferences: CommandPreferences {
    CommandPreferences(
      customRules: CommandRules.instructions(in: simpleCommand.rules),
      vocabulary: vocabCustom,
      spellingRules: vocabSpelling,
      readsFieldText: simpleCommand.enableActiveTextField,
      readsScreen: simpleCommand.enableScreenContext,
      looksUpFacts: commandContextPreferences.looksUpFacts,
      excludedApps: commandContextPreferences.excludedApps,
      usesAmericanSpelling: DefaultInstructions.usesAmericanSpelling
    )
  }

  /// Transcribes a Command turn whose recording has stopped and gives it to its session.
  /// `transcribed` runs as soon as the recorder is free for the next recording.
  func finishCommandTurn(
    prompt: PromptConfiguration?, trigger: DictationTriggerTimes,
    onCaptureStopped: @escaping @Sendable () async -> Void, transcribed: () -> Void
  ) async {
    commandMode.recordingStopped(keyUp: trigger.keyEvent ?? trigger.callback)
    let turn = commandMode.currentTurn
    do {
      let result = try await controller.finishTranscriptionOnly(
        activePrompt: prompt, savesFailedRecording: true, trigger: trigger,
        onCaptureStopped: onCaptureStopped
      )
      transcribed()
      // Nil when Escape ended it during the release tail, which has told the session already.
      if let result { await commandMode.receive(result, turn: turn) }
    } catch {
      transcribed()
      let entry = (error as? UntranscribedRecordingError)?.historyEntry
      var isInHistory = false
      if let entry { isInHistory = await history.hasRecording(ofSaved: entry) }
      commandMode.transcriptionFailed(turn: turn, isInHistory: isInHistory)
    }
  }
}

extension DictationConfiguration {
  /// The recording of a Command turn. The session reads the selection and the field itself, once;
  /// later turns read nothing at all, and neither does any turn in an app the user excluded.
  func forCommandTurn(
    _ start: CommandModeController.TurnStart, mayReadContext: Bool = true
  ) -> DictationConfiguration {
    var configuration = self
    configuration.selectedTextEnabled = false
    configuration.activeTextFieldEnabled = false
    configuration.llmEnabled = true
    configuration.isTranscriptionOnly = true
    if start == .next || !mayReadContext {
      configuration.screenContextEnabled = false
      configuration.clipboardContextEnabled = false
    }
    return configuration
  }
}

extension CommandPlaceReader {
  static let live = CommandPlaceReader(
    isRunning: { NSRunningApplication(processIdentifier: $0)?.isTerminated == false },
    frontmost: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
    frontWindow: { ScreenContextWindowKey.front(of: $0) },
    application: { LiveContextAXElement(processIdentifier: $0) }
  )
}

extension HistoryStore {
  @discardableResult
  func append(_ record: CommandHistoryRecord) async -> UUID {
    await append(
      fileURL: record.recording,
      appName: record.target?.appName,
      bundleID: record.target?.bundleID,
      transcript: record.transcript,
      output: record.output,
      screenContext: record.screenTerms,
      screenContextMethod: nil,
      screenImage: nil,
      selectedText: record.selectedText,
      activeTextField: record.fieldText,
      llmSystemMessage: record.messages.first?.text,
      llmUserMessage: record.messages.isEmpty
        ? nil : record.messages.dropFirst().map(\.text).joined(separator: "\n\n"),
      transcriptionModel: record.transcriptionModel,
      llmModel: record.writerModel,
      transcriptionSeconds: record.transcriptionSeconds,
      llmSeconds: record.writerSeconds,
      totalSeconds: nil,
      promptID: SimplePromptKind.command.promptID,
      captureOutcome: record.captureOutcome
    )
  }
}
