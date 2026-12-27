import SwiftUI

/// Pop-up over the providers OpenRouter has for `model`, with their prices. "Automatic" comes
/// first and is stored as no choice. A stored choice the list does not have (it is gone, or the
/// list could not be loaded) stays selectable under "Current", so it is never silently dropped.
struct ProviderPickerRow: View {
  let model: String
  @Binding var selection: DictationProviderChoices.Choice?
  var load: OpenRouterProviderCatalog.Loader = OpenRouterProviderCatalog.live

  @State private var providers: [OpenRouterModelProvider] = []
  @State private var state = LoadState.loading
  /// Counts up to load again.
  @State private var attempt = 0

  private enum LoadState { case loading, loaded, failed }
  private struct Request: Equatable {
    let model: String
    let attempt: Int
  }

  var body: some View {
    Picker(selection: tag) {
      Text(Self.automatic).tag("")
      if let selection, !isListed(selection) {
        Section("Current") {
          Text(selection.name).tag(selection.tag)
        }
      }
      if !providers.isEmpty {
        Section("Providers") {
          ForEach(providers) { provider in
            Text("\(provider.title): \(provider.price)").tag(provider.tag)
          }
        }
      }
    } label: {
      SettingsRowLabel(title: "Provider", subtitle: subtitle, info: Self.info)
    } currentValueLabel: {
      // Without the price, whose hint is gone once a provider is chosen.
      Text(selection?.name ?? Self.automatic)
    }
    .pickerStyle(.menu)
    .hitTestAnchor(Self.pickerID)
    .task(id: Request(model: model, attempt: attempt)) { await reload() }

    if state == .failed {
      LabeledContent {
        Button("Try Again") { attempt += 1 }
          .hitTestAnchor(Self.retryID)
      } label: {
        StatusBadge(.error, "Couldn’t load the provider list.")
      }
    } else if isUnavailable {
      StatusBadge(.error, "This provider is unavailable. Choose another provider or Automatic.")
    }
  }

  private var tag: Binding<String> {
    Binding(
      get: { selection?.tag ?? "" },
      set: { tag in
        guard tag != selection?.tag else { return }
        selection = providers.first { $0.tag == tag }.map { .init(tag: $0.tag, name: $0.title) }
      }
    )
  }

  private func isListed(_ choice: DictationProviderChoices.Choice) -> Bool {
    providers.contains { $0.tag == choice.tag }
  }

  /// The model's list is here and the chosen provider is not in it.
  private var isUnavailable: Bool {
    guard state == .loaded, let selection else { return false }
    return !isListed(selection)
  }

  private var subtitle: String? {
    if selection != nil { return isUnavailable ? nil : "Only this provider will clean up your text." }
    return state == .failed ? nil : "Prices per million tokens, input then output."
  }

  private func reload() async {
    state = .loading
    providers = []
    do {
      let loaded = try await load(model)
      guard !Task.isCancelled else { return }
      providers = loaded
      state = .loaded
    } catch {
      // Another model was chosen, or the page closed: that is not a failure.
      if !Task.isCancelled { state = .failed }
    }
  }

  private static let automatic = "Automatic"
  private static let info = "For DeepSeek V4.1 Flash with Auto or Latency, Automatic starts with a "
    + "list of providers ranked by response time. Otherwise, OpenRouter chooses. If you pick a "
    + "provider, we won’t try another. If it fails, we paste the original transcript."

  /// `hitTestAnchor` names of the controls the click tests press.
  static let pickerID = "models.dictation.provider"
  static let retryID = "models.dictation.provider.retry"
}
