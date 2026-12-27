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
      Text("Automatic (fastest)").tag("")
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
    }
    .pickerStyle(.menu)
    .hitTestAnchor(Self.pickerID)
    .task(id: Request(model: model, attempt: attempt)) { await reload() }

    if state == .failed {
      LabeledContent {
        Button("Try Again") { attempt += 1 }
          .hitTestAnchor(Self.retryID)
      } label: {
        StatusBadge(.error, "Could not load the providers.")
      }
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

  private var subtitle: String {
    guard let selection else { return "Prices are for 1 million tokens, in / out." }
    if state == .loaded, !isListed(selection) {
      return "Not available for this model now. Choose another."
    }
    return "Dictations go only to this provider."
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

  private static let info = "Automatic uses a provider that answers quickly and moves to another "
    + "when it cannot answer. If you choose a provider, your dictations go only there. When it "
    + "cannot answer, the raw transcript is pasted."

  /// `hitTestAnchor` names of the controls the click tests press.
  static let pickerID = "models.dictation.provider"
  static let retryID = "models.dictation.provider.retry"
}
