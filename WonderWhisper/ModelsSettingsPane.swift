import SwiftUI

/// Settings → Models: LLM post-processing, the model and request options of Dictation and of
/// Command Mode, favorite models and gateway keys.
struct ModelsSettingsPane: View {
  @Bindable var vm: DictationViewModel
  @State private var showModelBrowser = false
  /// Bumped when an OpenRouter key is saved: Command's default can depend on having one, and the
  /// Keychain is not observed.
  @State private var openRouterKeySaves = 0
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
        Text("No favorites yet.")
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
        "Favorite models",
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
      .help("Remove \(favorite.name) from favorites")
      .accessibilityLabel("Remove \(favorite.name) from favorites")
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
        onSave: {
          vm.saveOpenRouterKey($0)
          openRouterKeySaves += 1
        }
      )
      APIKeyRow(
        title: "Vercel AI Gateway",
        alias: AppConfig.vercelGatewayAPIKeyAlias,
        onSave: vm.saveVercelGatewayKey
      )
    } header: {
      SettingsSectionTitle(
        "LLM gateways",
        info: "Each favorite routes through the gateway it was added from, so you can mix both "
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
        favoriteModels: vm.favoriteOpenRouterModels
      )
      .hitTestAnchor(ControlID.dictationModel)
      routingPicker(
        $vm.openrouterRouting, subtitle: "Auto picks the fastest provider for each dictation."
      )
      .hitTestAnchor(ControlID.dictationRouting)
      reasoningPicker(
        $vm.openrouterReasoning, levels: OpenRouterReasoningMode.allCases,
        info: vm.openrouterReasoning.detail
      )
      .hitTestAnchor(ControlID.dictationReasoning)
    } header: {
      SettingsSectionTitle(
        "Dictation",
        info: "The model that cleans up what you dictate. Routing priority and reasoning apply to "
          + "OpenRouter models only."
      )
    }
  }

  private var commandSection: some View {
    _ = openRouterKeySaves
    let resolved = vm.commandLLMSettings
    return Section {
      ModelPickerRow(
        title: "Model",
        selection: Binding(
          get: { vm.commandLLMPreferences.model ?? "" },
          set: { vm.commandLLMPreferences.model = $0.isEmpty ? nil : $0 }
        ),
        favoriteModels: vm.favoriteOpenRouterModels,
        automaticTitle: automaticCommandTitle
      )
      .hitTestAnchor(ControlID.commandModel)
      routingPicker(
        Binding(get: { resolved.routing }, set: { vm.commandLLMPreferences.routing = $0 }),
        subtitle: "Auto lets OpenRouter choose the provider."
      )
      .hitTestAnchor(ControlID.commandRouting)
      reasoningPicker(
        Binding(get: { resolved.reasoning }, set: { vm.commandLLMPreferences.reasoning = $0 }),
        levels: CommandLLMSettings.reasoningLevels(for: resolved.model),
        info: "How much the model thinks before it writes. Kimi K3.2 Flash always thinks, so it "
          + "offers Low and Medium only."
      )
      .hitTestAnchor(ControlID.commandReasoning)
      NumberStepperRow(
        title: "Timeout",
        subtitle: "The longest wait for the model to respond.",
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

  /// What "nothing chosen" means now: the default, or dictation's model when the default cannot be
  /// reached (`CommandLLMSettings.resolve`).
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
