import SwiftUI

/// Settings → Models: LLM post-processing, the model and request options of Dictation and of
/// Command Mode, favourite models and gateway keys.
struct ModelsSettingsPane: View {
  @Bindable var vm: DictationViewModel
  /// Where the providers of the dictation model come from. Tests and renders pass their own.
  var loadProviders: OpenRouterProviderCatalog.Loader = OpenRouterProviderCatalog.live
  @AppStorage(RecordSyncService.enabledKey, store: AppConfig.defaults) private var syncsHistory = false
  @State private var showModelBrowser = false
  @State private var localURL = AppConfig.defaults.string(forKey: LocalLLMServer.baseURLKey)
    ?? LocalLLMServer.defaultBaseURL
  @State private var localModels: [String] = []
  @State private var localError: String?
  @State private var isFindingLocalModels = false

  var body: some View {
    SettingsPage {
      Section {
        SettingsToggleRow(
          "Clean up transcripts with an LLM",
          subtitle: "Off inserts the raw transcript.",
          isOn: $vm.simpleLLMEnabled
        )
      } header: {
        Text("Post-processing")
      }

      dictationSection
      commandSection
      favoritesSection
      gatewaysSection
      localServerSection
    }
    .sheet(isPresented: $showModelBrowser) {
      OpenRouterModelBrowserView(vm: vm)
    }
  }

  private var favoritesSection: some View {
    Section {
      if vm.favoriteOpenRouterModels.isEmpty {
        Text("No favourites yet.")
          .foregroundStyle(.secondary)
      } else {
        ForEach(vm.favoriteOpenRouterModels) { favorite in
          favoriteRow(favorite)
        }
      }
      HStack {
        Spacer()
        Button("Browse Models…") { showModelBrowser = true }
      }
    } header: {
      SettingsSectionTitle(
        "Favourite models",
        info: "These appear in the model menus for Dictation, Command and meetings."
      )
    }
  }

  private func favoriteRow(_ favorite: FavoriteOpenRouterModel) -> some View {
    LabeledContent {
      Button {
        vm.removeFavoriteOpenRouterModel(id: favorite.id)
      } label: {
        Image(systemName: "minus.circle")
      }
      .buttonStyle(.borderless)
      .help("Remove \(favorite.name) from favourites")
      .accessibilityLabel("Remove \(favorite.name) from favourites")
    } label: {
      Text(favorite.name)
      Text(favorite.id)
        .monospaced()
    }
  }

  private var gatewaysSection: some View {
    Section {
      APIKeyRow(
        title: "OpenRouter",
        alias: AppConfig.openrouterAPIKeyAlias,
        prompt: "sk-or-…",
        onSave: vm.saveOpenRouterKey
      )
      APIKeyRow(
        title: "Vercel AI Gateway",
        alias: AppConfig.vercelGatewayAPIKeyAlias,
        onSave: vm.saveVercelGatewayKey
      )
    } header: {
      SettingsSectionTitle(
        "LLM gateways",
        info: "Each favourite routes through the gateway it was added from, so you can mix both "
          + "catalogs. Save a key for every gateway you use."
      )
    }
  }

  private var localServerSection: some View {
    Section {
      SettingsRow("Server URL") {
        HStack(spacing: DesignTokens.Spacing.xSmall) {
          TextField("Server URL", text: $localURL, prompt: Text(LocalLLMServer.defaultBaseURL))
            .labelsHidden()
            .monospaced()
            .frame(width: 240)
            .onSubmit { Task { await findLocalModels() } }
            .onChange(of: localURL) {
              localModels = []
              localError = nil
            }
          Menu {
            ForEach(LocalLLMServer.suggestions, id: \.url) { suggestion in
              Button(suggestion.name) {
                localURL = suggestion.url
                Task { await findLocalModels() }
              }
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }
          .menuStyle(.borderlessButton)
          .fixedSize()
          .accessibilityLabel("Server presets")
        }
      }
      if let localError {
        StatusBadge(.error, localError)
      }
      ForEach(localModels, id: \.self) { model in
        let id = LocalLLMServer.modelPrefix + model
        SettingsRow(model) {
          if vm.favoriteOpenRouterModels.contains(where: { $0.id == id }) {
            StatusBadge(.ok, "Added")
          } else {
            Button("Add") { vm.addFavoriteOpenRouterModel(id: id, name: model) }
              .accessibilityLabel("Add \(model)")
          }
        }
      }
    } header: {
      SettingsSectionTitle(
        "Local server",
        info: "Use a model running on this Mac in Ollama or LM Studio. No key is needed. Plain "
          + "http works only for this Mac (localhost); any other host needs https. If the "
          + "server is not running, the raw transcript is inserted."
      ) {
        Button("Find Models") { Task { await findLocalModels() } }
          .disabled(isFindingLocalModels)
      }
    }
  }

  /// Saves the URL once it is valid, then lists the server's models. Runs only on request.
  private func findLocalModels() async {
    guard let base = LocalLLMServer.validatedBase(localURL) else {
      localError = "Use http only with localhost, 127.0.0.1 or ::1; other hosts need https."
      return
    }
    AppConfig.defaults.set(base.absoluteString, forKey: LocalLLMServer.baseURLKey)
    isFindingLocalModels = true
    defer { isFindingLocalModels = false }
    let result: Result<[String], Error>
    do { result = .success(try await LocalLLMServer.fetchModels(base: base)) } catch {
      result = .failure(error)
    }
    // A slower answer for a URL the user has since changed is dropped.
    guard LocalLLMServer.validatedBase(localURL) == base else { return }
    switch result {
    case .success(let models):
      localModels = models
      localError = models.isEmpty ? "The server has no models yet." : nil
    case .failure(let error):
      localModels = []
      localError = error.localizedDescription
    }
  }

  private var dictationSection: some View {
    Section {
      ModelPickerRow(
        title: "Model",
        selection: $vm.simpleSelectedModel,
        favoriteModels: vm.favoriteOpenRouterModels,
        builtInModel: vm.localCleanup.isOffered ? vm.localCleanup.model : nil
      )
      .hitTestAnchor(ControlID.dictationModel)
      LocalCleanupStatusRow(center: vm.localCleanup)
      if usesBuiltInModel { notes(for: .dictation) }
      if usesOpenRouterForDictation {
        ProviderPickerRow(
          model: vm.simpleSelectedModel,
          selection: $vm.dictationProviders[vm.simpleSelectedModel],
          load: loadProviders
        )
      }
      if !usesBuiltInModel {
        dictationRequestOptions
      }
    } header: {
      SettingsSectionTitle(
        "Dictation",
        info: "The model that cleans up what you dictate. Routing priority and reasoning apply to "
          + "OpenRouter models only."
      )
    }
  }

  private func notes(for use: LocalCleanupNotes.Use) -> some View {
    LocalCleanupNotes(
      center: vm.localCleanup, use: use, cloudSpeechModel: cloudSpeechModel,
      syncsHistory: syncsHistory)
  }

  private var usesBuiltInModel: Bool { LocalCleanupModel.isBuiltIn(vm.simpleSelectedModel) }

  /// The speech model's name when it is a cloud one: private clean-up keeps only the text here.
  private var cloudSpeechModel: String? {
    let choice = vm.transcriptionChoice
    return choice.localModel == nil ? choice.displayName : nil
  }

  @ViewBuilder private var dictationRequestOptions: some View {
    routingPicker(
      $vm.openrouterRouting,
      subtitle: hasChosenProvider
        ? "Set Provider to Automatic to use this setting."
        : "Auto favours speed for each dictation."
    )
    .disabled(hasChosenProvider)
    .hitTestAnchor(ControlID.dictationRouting)
    reasoningPicker(
      $vm.openrouterReasoning, levels: OpenRouterReasoningMode.allCases,
      info: vm.openrouterReasoning.detail
    )
    .hitTestAnchor(ControlID.dictationReasoning)
  }

  /// Only OpenRouter offers a choice of providers.
  private var usesOpenRouterForDictation: Bool {
    AppConfig.llmRoute(for: vm.simpleSelectedModel).keyAlias == AppConfig.openrouterAPIKeyAlias
  }

  private var hasChosenProvider: Bool {
    usesOpenRouterForDictation && vm.dictationProviders[vm.simpleSelectedModel] != nil
  }

  private var commandSection: some View {
    let resolved = vm.commandLLMSettings
    return Section {
      ModelPickerRow(
        title: "Model",
        selection: Binding(
          get: { vm.commandLLMPreferences.model ?? "" },
          set: { vm.commandLLMPreferences.model = $0.isEmpty ? nil : $0 }
        ),
        favoriteModels: vm.favoriteOpenRouterModels,
        automaticTitle: automaticCommandTitle,
        builtInModel: vm.localCleanup.isOffered ? vm.localCleanup.model : nil
      )
      .hitTestAnchor(ControlID.commandModel)
      if resolved.gateway == .thisMac {
        notes(for: .command)
      } else {
        commandRequestOptions(resolved)
      }
      NumberStepperRow(
        title: "Timeout",
        subtitle: "How long to wait for the response to start or continue.",
        value: Binding(
          get: { resolved.timeout }, set: { vm.commandLLMPreferences.timeout = $0 }
        ),
        range: CommandLLMSettings.timeoutRange,
        step: 5,
        unit: "s"
      )
      .hitTestAnchor(ControlID.commandTimeout)
    } header: {
      SettingsSectionTitle(
        "Command",
        info: "The model Command Mode uses. Changes here never affect dictation. Routing priority "
          + "and reasoning apply to OpenRouter models only."
      )
    }
  }

  @ViewBuilder private func commandRequestOptions(_ resolved: CommandLLMSettings) -> some View {
    routingPicker(
      Binding(
        get: { vm.commandLLMPreferences.routing ?? "auto" },
        set: { vm.commandLLMPreferences.routing = $0 }
      ),
      subtitle: "Auto favours speed for each command."
    )
    .hitTestAnchor(ControlID.commandRouting)
    reasoningPicker(
      Binding(get: { resolved.reasoning }, set: { vm.commandLLMPreferences.reasoning = $0 }),
      levels: CommandLLMSettings.reasoningLevels(for: resolved.model),
      info: "How much reasoning the model uses. For GPT-6.2 Sol and Kimi K3.2 Flash, choose Low "
        + "or Medium."
    )
    .hitTestAnchor(ControlID.commandReasoning)
  }

  /// What "nothing chosen" means now: the default, or dictation's model when that is not on
  /// OpenRouter (`CommandLLMSettings.resolve`).
  private var automaticCommandTitle: String {
    var unchosen = vm.commandLLMPreferences
    unchosen.model = nil
    return vm.resolvedCommandLLM(unchosen).followsDictation
      ? "Same as Dictation"
      : "Default (\(CommandLLMSettings.defaultModelName))"
  }

  private func routingPicker(_ selection: Binding<String>, subtitle: String) -> some View {
    Picker(selection: selection) {
      Text("Auto").tag("auto")
      Text("Latency").tag("latency")
      Text("Throughput").tag("throughput")
    } label: {
      Text("Routing priority")
      Text(subtitle)
    }
    .pickerStyle(.segmented)
  }

  private func reasoningPicker(
    _ selection: Binding<OpenRouterReasoningMode>, levels: [OpenRouterReasoningMode], info: String
  ) -> some View {
    Picker(selection: selection) {
      ForEach(levels, id: \.self) { mode in
        Text(mode.displayName).tag(mode)
      }
    } label: {
      SettingsRowLabel(title: "Reasoning", info: info)
    }
  }

  /// `hitTestAnchor` names of the controls the click tests press.
  enum ControlID {
    static let dictationModel = "models.dictation.model"
    static let dictationRouting = "models.dictation.routing"
    static let dictationReasoning = "models.dictation.reasoning"
    static let commandModel = "models.command.model"
    static let commandRouting = "models.command.routing"
    static let commandReasoning = "models.command.reasoning"
    static let commandTimeout = "models.command.timeout"
  }
}
