import SwiftUI

/// Popup picker over the user's favorite LLMs, showing friendly names. A current selection
/// that is not a favorite (for example a raw model ID from an older version) stays selectable
/// under "Current" so the picker never silently changes it.
/// `automaticTitle` adds a first choice for "nothing chosen", stored as an empty selection.
struct ModelPickerRow: View {
  let title: String
  @Binding var selection: String
  let favoriteModels: [FavoriteOpenRouterModel]
  var automaticTitle: String?
  /// The model inside the app, where it can be chosen.
  var builtInModel: LocalCleanupModel?

  var body: some View {
    Picker(selection: $selection) {
      if let automaticTitle {
        Text(automaticTitle).tag("")
      }
      if !selectionIsFavorite, !selectionIsBuiltIn, automaticTitle == nil || !selection.isEmpty {
        Section("Current") {
          Text(selection).tag(selection)
        }
      }
      if let builtInModel {
        Section("On this Mac") {
          Text("Private (\(builtInModel.name))").tag(builtInModel.settingID)
        }
      }
      if !favoriteModels.isEmpty {
        Section("Favourite models") {
          ForEach(favoriteModels) { model in
            Text(model.name).tag(model.id)
          }
        }
      }
    } label: {
      Text(title)
      if favoriteModels.isEmpty {
        Text("Add favourite models in Settings → Models.")
      }
    }
    .pickerStyle(.menu)
  }

  private var selectionIsBuiltIn: Bool { builtInModel?.settingID == selection }

  private var selectionIsFavorite: Bool {
    favoriteModels.contains {
      $0.id.caseInsensitiveCompare(selection) == .orderedSame
    }
  }
}
