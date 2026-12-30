import AppKit
import Foundation
import SwiftUI
import Testing
@testable import WonderWhisper

/// Settings › Models' Dictation and Command sections, and Compare Models for a command, used the
/// way a person does but off screen. Each control is found by its `hitTestAnchor` and gets a
/// synthetic mouse-down and mouse-up sent to the hosting window (never the system event stream).
/// A click on a pop-up makes SwiftUI build its menu and ask AppKit to show it; `MenuCatcher` takes
/// it there and chooses the item, so no menu appears. The window is borderless, transparent, far
/// off every display and never key, and the app never activates.
@MainActor
@Suite(.serialized)
struct ModelsSettingsClickTests {
  private typealias ID = ModelsSettingsPane.ControlID

  @Test func everyCommandControlChangesCommandOnly() async throws {
    let defaults = AppConfig.defaults
    defer { CommandLLMPreferences.Key.all.forEach { defaults.removeObject(forKey: $0) } }
    let vm = CommandLLMSettingsTests.viewModel()
    let favorite = try #require(vm.favoriteOpenRouterModels.first)
    let dictation = DictationChoices(vm)
    let stage = Stage(ModelsSettingsPane(vm: vm))
    defer { stage.close() }
    await stage.settle()

    // Model: the default is offered by name and can be returned to.
    #expect(try await stage.selected(ID.commandModel) == "Default (GPT-6.2 Sol)")
    // It always reasons, so only the levels it takes are offered.
    #expect(try await stage.choices(ID.commandReasoning) == ["Low", "Medium"])
    try await stage.choose(favorite.name, in: ID.commandModel)
    #expect(vm.commandLLMPreferences.model == favorite.id)
    #expect(vm.commandLLMSettings.model == favorite.id)
    #expect(try await stage.choices(ID.commandReasoning) == OpenRouterReasoningMode.allCases.map(\.displayName))

    try await stage.choose("Off", in: ID.commandReasoning)
    #expect(vm.commandLLMSettings.reasoning == .off)

    for (index, routing) in ["auto", "latency", "throughput"].enumerated().reversed() {
      try await stage.clickSegment(index, in: ID.commandRouting)
      #expect(vm.commandLLMPreferences.routing == routing)
      #expect(vm.commandLLMSettings.routing == (routing == "auto" ? "latency" : routing))
    }

    try await stage.clickStepper(up: true, in: ID.commandTimeout)
    #expect(vm.commandLLMSettings.timeout == 15)
    try await stage.clickStepper(up: false, in: ID.commandTimeout)
    try await stage.clickStepper(up: false, in: ID.commandTimeout)
    #expect(vm.commandLLMSettings.timeout == 5)

    try await stage.choose("Default (GPT-6.2 Sol)", in: ID.commandModel)
    #expect(vm.commandLLMPreferences.model == nil)
    #expect(vm.commandLLMSettings.model == CommandLLMSettings.defaultModel)
    #expect(vm.commandLLMSettings.reasoning == .low, "Off is not sent to a model that always reasons")

    #expect(DictationChoices(vm) == dictation)
    #expect(!stage.window.isKeyWindow && !NSApp.isActive)
  }

  @Test func everyDictationControlChangesDictationOnly() async throws {
    let vm = CommandLLMSettingsTests.viewModel()
    let original = DictationChoices(vm)
    let command = vm.commandLLMSettings
    let favorite = try #require(vm.favoriteOpenRouterModels.last)
    let stage = Stage(ModelsSettingsPane(vm: vm))
    defer { stage.close() }
    await stage.settle()

    try await stage.choose(favorite.name, in: ID.dictationModel)
    #expect(vm.simpleSelectedModel == favorite.id)
    #expect(try await stage.choices(ID.dictationReasoning) == OpenRouterReasoningMode.allCases.map(\.displayName))
    try await stage.choose("Low", in: ID.dictationReasoning)
    #expect(vm.openrouterReasoning == .low)
    for (index, routing) in ["auto", "latency", "throughput"].enumerated().reversed() {
      try await stage.clickSegment(index, in: ID.dictationRouting)
      #expect(vm.openrouterRouting == routing)
    }
    #expect(vm.commandLLMSettings == command)
    #expect(!stage.window.isKeyWindow && !NSApp.isActive)

    vm.simpleSelectedModel = original.model
    vm.openrouterReasoning = original.reasoning
    vm.openrouterRouting = original.routing
    await stage.settle()
  }

  /// The model inside the app: chosen from the menu, and its download, stop and delete.
  @Test func theBuiltInModelIsChosenForDictationAndDownloaded() async throws {
    let vm = CommandLLMSettingsTests.viewModel()
    let original = vm.simpleSelectedModel
    let command = vm.commandLLMSettings
    let store = LocalCleanupStore(
      model: .gemma,
      root: FileManager.default.temporaryDirectory
        .appendingPathComponent("ModelsSettingsClickTests-\(UUID().uuidString)", isDirectory: true),
      fetch: { _, _, progress in
        progress(0.25)
        try await Task.sleep(for: .seconds(600))
      }, capacity: { _ in nil })
    defer { try? store.delete() }
    vm.localCleanup = LocalCleanupCenter(
      store: store, runtime: LocalCleanupFixture.runtime(FakeCleanupEngine()), support: .supported)
    let stage = Stage(ModelsSettingsPane(vm: vm))
    defer { stage.close() }
    await stage.settle()

    try await stage.choose("Private (Gemma 4 E4B)", in: ID.dictationModel)
    #expect(vm.simpleSelectedModel == LocalCleanupModel.gemma.settingID)
    #expect(try await stage.selected(ID.dictationModel) == "Private (Gemma 4 E4B)")
    // It has no providers, routing or reasoning; Command Mode keeps its own.
    #expect(!stage.has(ProviderPickerRow.pickerID))
    #expect(!stage.has(ID.dictationRouting) && !stage.has(ID.dictationReasoning))
    #expect(stage.has(ID.commandRouting))
    #expect(vm.commandLLMSettings == command)

    typealias Row = LocalCleanupStatusRow.ControlID
    #expect(!stage.has(Row.delete))
    await stage.click(try stage.centre(of: Row.download))
    await stage.settle()
    #expect(vm.localCleanup.status == .downloading(progress: 0.25))
    #expect(!stage.has(Row.download))
    await stage.click(try stage.centre(of: Row.stop))
    await stage.settle()
    #expect(vm.localCleanup.status == .paused)
    #expect(stage.has(Row.download) && stage.has(Row.delete), "resume or delete what is there")

    vm.simpleSelectedModel = original
    await stage.settle()
    #expect(stage.has(ID.dictationRouting) && stage.has(ID.dictationReasoning))
    #expect(!stage.window.isKeyWindow && !NSApp.isActive)
  }

  /// Command Mode takes the model inside the app, a favourite or its default, whatever dictation has.
  @Test func theBuiltInModelIsChosenForCommandAlone() async throws {
    defer { CommandLLMPreferences.Key.all.forEach { AppConfig.defaults.removeObject(forKey: $0) } }
    let vm = CommandLLMSettingsTests.viewModel()
    vm.localCleanup = LocalCleanupCenter(
      runtime: LocalCleanupFixture.runtime(FakeCleanupEngine()), support: .supported)
    let dictation = DictationChoices(vm)
    let stage = Stage(ModelsSettingsPane(vm: vm))
    defer { stage.close() }
    await stage.settle()

    try await stage.choose("Private (Gemma 4 E4B)", in: ID.commandModel)
    #expect(vm.commandLLMSettings.gateway == .thisMac)
    #expect(try await stage.selected(ID.commandModel) == "Private (Gemma 4 E4B)")
    #expect(!stage.has(ID.commandRouting) && !stage.has(ID.commandReasoning))
    #expect(stage.has(ID.commandTimeout) && stage.has(ID.dictationRouting))
    #expect(DictationChoices(vm) == dictation && !vm.usesLocalCleanup)

    try await stage.choose("Default (GPT-6.2 Sol)", in: ID.commandModel)
    #expect(vm.commandLLMSettings.gateway == .openRouter)
    #expect(stage.has(ID.commandRouting) && stage.has(ID.commandReasoning))
    #expect(!stage.window.isKeyWindow && !NSApp.isActive)
  }

  /// A Mac with too little memory is told so and offered neither the model nor a download.
  @Test func aSmallMacIsNotOfferedTheBuiltInModel() async throws {
    let vm = CommandLLMSettingsTests.viewModel()
    vm.localCleanup = LocalCleanupCenter(support: .needsMemory)
    let stage = Stage(ModelsSettingsPane(vm: vm))
    defer { stage.close() }
    await stage.settle()
    #expect(try await !stage.choices(ID.dictationModel).contains("Private (Gemma 4 E4B)"))
    #expect(try await !stage.choices(ID.commandModel).contains("Private (Gemma 4 E4B)"))
    #expect(!stage.has(LocalCleanupStatusRow.ControlID.download))
  }

  /// The providers of the dictation model: chosen, given up, kept per model, and loaded again
  /// after a failure.
  @Test func theProviderRowChoosesWhereDictationsGo() async throws {
    defer { AppConfig.defaults.removeObject(forKey: DictationProviderChoices.defaultsKey) }
    let vm = CommandLLMSettingsTests.viewModel()
    let model = vm.simpleSelectedModel
    let command = vm.commandLLMSettings
    let loads = Loads()
    let stage = Stage(ModelsSettingsPane(vm: vm, loadProviders: { try loads.next($0) }))
    defer { stage.close() }
    await stage.settle()

    // The first load fails: only Automatic is offered, and Try Again loads the list.
    #expect(try await stage.choices(ProviderPickerRow.pickerID) == ["Automatic"])
    await stage.click(try stage.centre(of: ProviderPickerRow.retryID))
    await stage.settle()
    #expect(loads.models == [model, model])
    #expect(!stage.has(ProviderPickerRow.retryID))

    #expect(try await stage.selected(ProviderPickerRow.pickerID) == "Automatic")
    #expect(try await stage.choices(ProviderPickerRow.pickerID)
      == ["Automatic", "Alpha (fast): $0.60 / $2.40", "Beta: $0.050 / $0.30"])
    // The control for the click further down: this one works.
    try await stage.clickSegment(1, in: ID.dictationRouting)
    #expect(vm.openrouterRouting == "latency")
    let thirdSegment = try stage.centre(ofSegment: 2, in: ID.dictationRouting)

    try await stage.choose("Beta: $0.050 / $0.30", in: ProviderPickerRow.pickerID)
    #expect(vm.dictationProviders[model] == .init(tag: "beta", name: "Beta"))
    #expect(try await stage.selected(ProviderPickerRow.pickerID) == "Beta: $0.050 / $0.30")
    // The routing priority has nothing to decide now, and a click on it changes nothing.
    await stage.click(thirdSegment)
    #expect(vm.openrouterRouting == "latency")

    // Another model has its own choice, and a local one has no providers.
    vm.simpleSelectedModel = "vendor/other"
    await stage.settle()
    #expect(loads.models.last == "vendor/other")
    #expect(try await stage.selected(ProviderPickerRow.pickerID) == "Automatic")
    vm.simpleSelectedModel = "local:test-model"
    await stage.settle()
    #expect(!stage.has(ProviderPickerRow.pickerID))
    vm.simpleSelectedModel = model
    await stage.settle()

    try await stage.choose("Automatic", in: ProviderPickerRow.pickerID)
    #expect(vm.dictationProviders[model] == nil)
    await stage.click(thirdSegment)
    #expect(vm.openrouterRouting == "throughput", "usable again with Automatic")
    vm.openrouterRouting = "auto"
    #expect(vm.commandLLMSettings == command)
    #expect(!stage.window.isKeyWindow && !NSApp.isActive)
  }

  /// A chosen provider that the model no longer has stays selected until the user changes it.
  @Test func aProviderThatIsGoneStaysSelected() async throws {
    defer { AppConfig.defaults.removeObject(forKey: DictationProviderChoices.defaultsKey) }
    let vm = CommandLLMSettingsTests.viewModel()
    let model = vm.simpleSelectedModel
    vm.dictationProviders[model] = .init(tag: "gone/fast", name: "Gone (fast)")
    let loads = Loads(failures: 0)
    let stage = Stage(ModelsSettingsPane(vm: vm, loadProviders: { try loads.next($0) }))
    defer { stage.close() }
    await stage.settle()

    #expect(try await stage.selected(ProviderPickerRow.pickerID) == "Gone (fast)")
    #expect(vm.dictationProviders[model]?.tag == "gone/fast")
    try await stage.choose("Alpha (fast): $0.60 / $2.40", in: ProviderPickerRow.pickerID)
    #expect(vm.dictationProviders[model]?.tag == "alpha/fast")
    #expect(try await stage.choices(ProviderPickerRow.pickerID).count == 3, "Gone is offered no more")
  }

  /// A scripted provider list that fails first.
  private final class Loads: @unchecked Sendable {
    private let lock = NSLock()
    private var failures: Int
    private var asked: [String] = []
    var models: [String] { lock.withLock { asked } }

    init(failures: Int = 1) { self.failures = failures }

    func next(_ model: String) throws -> [OpenRouterModelProvider] {
      try lock.withLock {
        asked.append(model)
        if failures > 0 {
          failures -= 1
          throw URLError(.notConnectedToInternet)
        }
        return [
          .init(tag: "alpha/fast", name: "Alpha", inputPrice: 0.6, outputPrice: 2.4),
          .init(tag: "beta", name: "Beta", inputPrice: 0.05, outputPrice: 0.3)
        ]
      }
    }
  }

  /// With a local dictation model, the unchosen model says what it follows.
  @Test func theUnchosenModelSaysWhenItFollowsDictation() async throws {
    let vm = CommandLLMSettingsTests.viewModel(dictationModel: "local:test-model")
    let stage = Stage(ModelsSettingsPane(vm: vm))
    defer { stage.close() }
    await stage.settle()
    #expect(try await stage.selected(ID.commandModel) == "Same as Dictation")
    #expect(vm.commandLLMSettings.model == "local:test-model")
  }

  private struct DictationChoices: Equatable {
    let model: String
    let reasoning: OpenRouterReasoningMode
    let routing: String
    let timeout: Double

    @MainActor init(_ vm: DictationViewModel) {
      model = vm.simpleSelectedModel
      reasoning = vm.openrouterReasoning
      routing = vm.openrouterRouting
      timeout = vm.transcriptionTimeoutSeconds
    }
  }
}

/// Command's lookup switch and its list of excluded apps, clicked the same way. The app chooser is
/// scripted: an open panel would come up on a display.
@MainActor
@Suite(.serialized)
struct CommandContextSettingsClickTests {
  @Observable
  final class Model {
    var preferences = CommandContextPreferences()
  }

  private struct Page: View {
    @Bindable var model: Model
    let chooseApp: () -> String?
    var body: some View {
      SettingsPage {
        CommandContextSettings(preferences: $model.preferences, chooseApp: chooseApp)
      }
    }
  }

  @Test func theSwitchAndTheAppListWorkByClick() async throws {
    let model = Model()
    var chosen: [String?] = ["com.apple.Notes", nil, "com.apple.notes", "com.example.bank"]
    let stage = Stage(Page(model: model) { chosen.removeFirst() })
    defer { stage.close() }
    await stage.settle()

    let toggle = try stage.control(NSSwitch.self, in: CommandContextSettings.lookupID)
    let centre = toggle.convert(NSPoint(x: toggle.bounds.midX, y: toggle.bounds.midY), to: nil)
    await stage.click(centre)
    #expect(!model.preferences.looksUpFacts)
    await stage.click(centre)
    #expect(model.preferences.looksUpFacts)

    // Chosen, given up, chosen twice, and another one.
    for expected in [1, 1, 1, 2] {
      await stage.click(try stage.centre(of: CommandContextSettings.addID))
      #expect(model.preferences.excludedApps.count == expected)
    }
    #expect(model.preferences.excludedApps == ["com.apple.Notes", "com.example.bank"])
    await stage.click(try stage.centre(of: CommandContextSettings.removeID("com.apple.Notes")))
    #expect(model.preferences.excludedApps == ["com.example.bank"])
    #expect(!stage.window.isKeyWindow && !NSApp.isActive)
  }

  @Test func appsAreShownByNameWhenThisMacHasThem() {
    #expect(CommandContextSettings.name(of: "com.apple.finder") == "Finder")
    #expect(CommandContextSettings.name(of: "com.example.bank") == "com.example.bank")
  }
}

/// The text boxes of the Dictation and Command pages and their restore button.
@MainActor
@Suite(.serialized)
struct CommandInstructionsClickTests {
  @Test func restoreDefaultPutsTheDefaultInTheBox() async throws {
    let vm = CommandLLMSettingsTests.viewModel()
    let before = vm.simpleCommand, dictation = vm.simpleDictation
    defer { vm.updateSimpleRules(kind: .command, text: before.rules) }
    let stage = Stage(SimplePromptEditorView(vm: vm, kind: .command))
    defer { stage.close() }

    for text in ["- Made-up rule", ""] {
      vm.updateSimpleRules(kind: .command, text: text)
      await stage.settle()
      #expect(stage.texts == [text])
      await stage.click(try stage.centre(of: SimplePromptEditorView.restoreInstructionsID))
      #expect(vm.simpleCommand.rules == DefaultInstructions.text())
      #expect(stage.texts == [DefaultInstructions.text()])
    }
    #expect(vm.simpleDictation == dictation)
    #expect(stage.segmentedControls == 0, "There are no prompt parts to switch between")
    #expect(!stage.window.isKeyWindow && !NSApp.isActive)
  }

  /// It opens on the rules, which start with the same text.
  @Test func restoreDefaultRulesPutsTheSameTextInTheDictationBox() async throws {
    let vm = CommandLLMSettingsTests.viewModel()
    let before = vm.simpleDictation, command = vm.simpleCommand
    defer { vm.updateSimpleRules(kind: .dictation, text: before.rules) }
    let stage = Stage(SimplePromptEditorView(vm: vm, kind: .dictation))
    defer { stage.close() }

    for text in ["- Made-up rule", ""] {
      vm.updateSimpleRules(kind: .dictation, text: text)
      await stage.settle()
      #expect(stage.texts == [text])
      await stage.click(try stage.centre(of: SimplePromptEditorView.restorePromptPartID))
      #expect(vm.simpleDictation.rules == DefaultInstructions.text())
      #expect(stage.texts == [DefaultInstructions.text()])
    }
    #expect(vm.simpleDictation.header == before.header && vm.simpleDictation.footer == before.footer)
    #expect(vm.simpleCommand == command)
    #expect(stage.segmentedControls == 1, "Header, Rules and Footer")
    #expect(!stage.has(SimplePromptEditorView.restoreInstructionsID))
    #expect(!stage.window.isKeyWindow && !NSApp.isActive)
  }
}

/// The sheet that saves and edits a dictation template (issue #265).
@MainActor
@Suite(.serialized)
struct PromptTemplateSheetClickTests {
  private typealias ID = PromptTemplateEditorSheet.ControlID

  @MainActor
  private final class Saved {
    var drafts: [PromptTemplateDraft] = []
  }

  private func open(header: String?, _ saved: Saved) async -> Stage {
    let draft = PromptTemplateDraft(
      mode: .edit(UUID()), currentHeader: "Header in use", name: "Letters", header: header,
      rules: "- Made-up rule", footer: "Made-up footer"
    )
    let stage = Stage(PromptTemplateEditorSheet(draft: draft) { saved.drafts.append($0) })
    await stage.settle()
    return stage
  }

  /// Emptied is not the same as having none. Save closes the sheet, so each has its own.
  @Test(arguments: ["Typed header", ""])
  func whatIsTypedInTheHeaderIsSaved(typed: String) async throws {
    let saved = Saved()
    let stage = await open(header: "Made-up header", saved)
    defer { stage.close() }
    #expect(!stage.has(ID.useCurrentHeader))

    try await stage.replace("Made-up header", with: typed)
    await stage.click(try stage.centre(of: ID.save))
    #expect(saved.drafts.map(\.header) == [typed])
    #expect(saved.drafts.first?.rules == "- Made-up rule")
    #expect(saved.drafts.first?.footer == "Made-up footer")
    #expect(!stage.window.isKeyWindow && !NSApp.isActive)
  }

  @Test func aTemplateWithoutAHeaderGetsOneOnlyWhenAsked() async throws {
    let saved = Saved()
    let untouched = await open(header: nil, saved)
    defer { untouched.close() }
    await untouched.click(try untouched.centre(of: ID.save))
    #expect(saved.drafts.count == 1 && saved.drafts[0].header == nil)

    let stage = await open(header: nil, saved)
    defer { stage.close() }
    await stage.click(try stage.centre(of: ID.useCurrentHeader))
    #expect(stage.texts.contains("Header in use"))
    #expect(!stage.has(ID.useCurrentHeader))
    await stage.click(try stage.centre(of: ID.save))
    #expect(saved.drafts.last?.header == "Header in use")
    #expect(!stage.window.isKeyWindow && !NSApp.isActive)
  }
}

/// In the local server suite because the server's address is a shared test default.
extension LocalLLMServerTests {
  /// A saved entry run again while the other kind is selected gets its own kind's instructions
  /// and model, as the server received them.
  @Test(arguments: SimplePromptKind.allCases)
  @MainActor func reprocessSendsTheEntrysOwnPromptAndModel(kind: SimplePromptKind) async throws {
    let reply = Data(#"{"choices":[{"index":0,"message":{"role":"assistant","content":"Done."}}]}"#.utf8)
    try await withServer([(200, reply)]) { server, _ in
      let other: SimplePromptKind = kind == .command ? .dictation : .command
      let vm = CommandLLMSettingsTests.viewModel(
        dictationModel: "local:dictation-model",
        command: CommandLLMPreferences(model: "local:command-model"),
        page: other == .command ? .command : .dictation
      )
      let systems = try SimplePromptKind.allCases.map {
        try #require(vm.prompts.prompt(withID: $0.promptID)?.systemPrompt)
      }
      try #require(Set(systems).count == 2)
      try #require(vm.selectedPromptID == other.promptID)

      await vm.reprocessHistoryEntry(CommandLLMSettingsTests.entry(kind, transcript: "write to the bank"))

      #expect(server.httpRequests.count == 1)
      let body = try #require(server.httpRequests.first?.body)
      let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
      #expect(json["model"] as? String == "\(kind.rawValue)-model")
      let messages = try #require(json["messages"] as? [[String: Any]])
      let own = vm.prompts.prompt(withID: kind.promptID)?.systemPrompt
      #expect(messages.first?["content"] as? String == own)
    }
  }

  /// Compare Models opened from a command: Command Mode's model is offered and picked though it
  /// is not a favourite, and Compare sends it the Command prompt.
  @Test @MainActor func compareRunsACommandWithTheCommandPromptAndModel() async throws {
    let reply = Data(#"{"choices":[{"index":0,"message":{"role":"assistant","content":"Done."}}]}"#.utf8)
    try await withServer([(200, reply)]) { server, _ in
      let vm = CommandLLMSettingsTests.viewModel(
        command: CommandLLMPreferences(model: "local:command-model")
      )
      let entry = CommandLLMSettingsTests.entry(.command, transcript: "write to the bank")
      let stage = Stage(ModelComparisonView(vm: vm, source: .constant(ModelComparisonSource(entry: entry))))
      defer { stage.close() }
      await stage.settle()

      await stage.click(try stage.centre(of: ModelComparisonView.compareControlID))
      for _ in 0..<100 where server.httpRequests.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
      #expect(server.httpRequests.count == 1)
      let body = try #require(server.httpRequests.first?.body)
      let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
      #expect(json["model"] as? String == "command-model")
      let messages = try #require(json["messages"] as? [[String: Any]])
      let system = vm.prompts.prompt(withID: SimplePromptKind.command.promptID)?.systemPrompt
      #expect(system != nil && messages.first?["content"] as? String == system)
      #expect((messages.last?["content"] as? String)?.contains("write to the bank") == true)
      #expect(!stage.window.isKeyWindow && !NSApp.isActive)
      await stage.settle()
    }
  }
}

// MARK: - Stage

/// A borderless, transparent window far off every display that is never made key: the Settings
/// page's width, and tall enough that the grouped form lays out every row.
@MainActor
private final class Stage {
  let window: NSWindow
  private let host: NSView

  init(_ view: some View) {
    let size = CGSize(
      width: DesignTokens.Width.settingsWindow - DesignTokens.Width.settingsSidebar, height: 2_400
    )
    window = NSWindow(
      contentRect: NSRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
      styleMask: [.borderless], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    window.orderFrontRegardless()
  }

  func close() {
    window.orderOut(nil)
    window.close()
  }

  func settle(seconds: Double = 0.4) async {
    host.layoutSubtreeIfNeeded()
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    host.layoutSubtreeIfNeeded()
  }

  // MARK: Finding controls

  private func views<T: NSView>(_ type: T.Type) -> [T] {
    var found: [T] = []
    func walk(_ view: NSView) {
      if let match = view as? T, !view.isHiddenOrHasHiddenAncestor { found.append(match) }
      view.subviews.forEach(walk)
    }
    walk(host)
    return found
  }

  private func frame(_ view: NSView) -> CGRect { view.convert(view.bounds, to: nil) }

  private func anchorFrame(_ id: String) throws -> CGRect {
    let anchor = views(HitTestAnchor.AnchorView.self).first { $0.accessibilityIdentifier() == id }
    return frame(try #require(anchor, "No control \(id)"))
  }

  /// What the text boxes hold.
  var texts: [String] { views(NSTextView.self).map(\.string) }

  /// Types over everything in the text box that holds `text`.
  func replace(_ text: String, with typed: String) async throws {
    let box = try #require(views(NSTextView.self).first { $0.string == text }, "No box with \(text)")
    box.insertText(typed, replacementRange: NSRange(location: 0, length: (text as NSString).length))
    await settle()
  }

  var segmentedControls: Int { views(NSSegmentedControl.self).count }

  func has(_ id: String) -> Bool {
    views(HitTestAnchor.AnchorView.self).contains { $0.accessibilityIdentifier() == id }
  }

  func centre(ofSegment index: Int, in id: String) throws -> CGPoint {
    let control = try control(NSSegmentedControl.self, in: id)
    let width = frame(control).width / CGFloat(control.segmentCount)
    return CGPoint(x: frame(control).minX + width * (CGFloat(index) + 0.5), y: frame(control).midY)
  }

  func centre(of id: String) throws -> CGPoint {
    let frame = try anchorFrame(id)
    return CGPoint(x: frame.midX, y: frame.midY)
  }

  /// The AppKit control on the row marked `id`, which a click at its centre must reach.
  func control<T: NSControl>(_ type: T.Type, in id: String) throws -> T {
    let row = try anchorFrame(id)
    let control = try #require(
      views(type).first { row.insetBy(dx: -2, dy: -2).contains(CGPoint(x: row.midX, y: frame($0).midY)) },
      "No \(type) in \(id)"
    )
    let centre = CGPoint(x: frame(control).midX, y: frame(control).midY)
    let root = window.contentView?.superview ?? host
    let hit = root.hitTest(root.convert(centre, from: nil))
    #expect(hit === control || hit?.isDescendant(of: control) == true,
            "\(id): the hit test reached \(hit.map { String(describing: Swift.type(of: $0)) } ?? "nil")")
    return control
  }

  // MARK: Using them

  /// Clicks the pop-up on the row marked `id` and hands `use` the menu it asks AppKit to show.
  private func openMenu<T>(_ id: String, _ use: @escaping (NSMenu) throws -> T) async throws -> T {
    let row = try anchorFrame(id)
    // The pop-up ends at the row's trailing edge.
    let point = CGPoint(x: row.maxX - 24, y: row.midY)
    let result = try await MenuCatcher.menu(after: { await click(point) }, use)
    await settle()
    return try #require(result, "A click on \(id) opened no menu")
  }

  /// The choices a pop-up offers, without section titles.
  func choices(_ id: String) async throws -> [String] {
    try await openMenu(id) { menu in
      menu.items.filter { !$0.isSeparatorItem && $0.action != nil }.map(\.title)
    }
  }

  /// The choice with the tick.
  func selected(_ id: String) async throws -> String? {
    try await openMenu(id) { menu in menu.items.first { $0.state == .on }?.title }
  }

  func choose(_ title: String, in id: String) async throws {
    try await openMenu(id) { menu in
      let index = try #require(
        menu.items.firstIndex { $0.title == title && $0.action != nil }, "\(id) has no \(title)"
      )
      #expect(menu.items[index].isEnabled)
      menu.performActionForItem(at: index)
    }
  }

  func clickSegment(_ index: Int, in id: String) async throws {
    await click(try centre(ofSegment: index, in: id))
  }

  func clickStepper(up: Bool, in id: String) async throws {
    let frame = frame(try control(NSStepper.self, in: id))
    await click(CGPoint(x: frame.midX, y: frame.midY + (up ? 1 : -1) * frame.height / 4))
  }

  /// AppKit controls track the mouse in a loop of their own inside the mouse-down, so the
  /// mouse-up is queued in this app first; SwiftUI buttons take it from the queue afterwards.
  func click(_ point: CGPoint) async {
    await SyntheticClickGate.run {
      func event(_ type: NSEvent.EventType) -> NSEvent? {
        NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
        )
      }
      guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
      NSApp.postEvent(up, atStart: false)
      SyntheticClickGate.send(down, to: window)
      await settle()
    }
  }
}
