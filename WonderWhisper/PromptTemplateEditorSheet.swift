import SwiftUI

/// The texts in the template sheet, before they are saved.
struct PromptTemplateDraft: Identifiable {
  enum Mode {
    case save
    case edit(UUID)
  }

  let id = UUID()
  let mode: Mode
  /// The header in use, offered to a template that holds none.
  let currentHeader: String
  var name: String
  /// Nil until something is typed when the template holds no header.
  var header: String?
  var rules: String
  var footer: String

  var title: String {
    switch mode {
    case .save: return "Save Template"
    case .edit: return "Edit Template"
    }
  }
}

struct PromptTemplateEditorSheet: View {
  enum ControlID {
    static let useCurrentHeader = "template-use-current-header"
    static let save = "template-save"
  }

  static let size = CGSize(width: 680, height: 700)

  @State var draft: PromptTemplateDraft
  let onSave: (PromptTemplateDraft) -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(draft.title)
        .font(.title3.weight(.semibold))

      VStack(alignment: .leading, spacing: 6) {
        label("Name")
        TextField("Template name", text: $draft.name)
          .textFieldStyle(.roundedBorder)
      }

      VStack(alignment: .leading, spacing: 6) {
        HStack {
          label("Header")
          Spacer()
          if draft.header == nil {
            Button("Use Current Header") { draft.header = draft.currentHeader }
              .controlSize(.small)
              .hitTestAnchor(ControlID.useCurrentHeader)
          }
        }
        editor("Header", text: headerText, minHeight: 90, placeholder: headerPlaceholder)
      }

      VStack(alignment: .leading, spacing: 6) {
        label("Prompt body")
        editor("Prompt body", text: $draft.rules, minHeight: 150)
      }

      VStack(alignment: .leading, spacing: 6) {
        label("Footer")
        editor("Footer", text: $draft.footer, minHeight: 90)
      }

      HStack {
        Spacer()
        Button("Cancel") {
          dismiss()
        }
        Button("Save") {
          onSave(draft)
          dismiss()
        }
        .buttonStyle(.primary)
        .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .hitTestAnchor(ControlID.save)
      }
    }
    .padding(24)
    .frame(width: Self.size.width, height: Self.size.height)
  }

  private var headerText: Binding<String> {
    Binding(
      get: { draft.header ?? "" },
      set: { if draft.header != nil || !$0.isEmpty { draft.header = $0 } }
    )
  }

  private var headerPlaceholder: String {
    draft.header == nil
      ? "This template has no header, so choosing it keeps the one in use."
      : "Empty, so the default header is used."
  }

  private func label(_ text: String) -> some View {
    Text(text)
      .font(.callout.weight(.semibold))
      .foregroundStyle(.secondary)
  }

  private func editor(
    _ name: String, text: Binding<String>, minHeight: CGFloat, placeholder: String = ""
  ) -> some View {
    TextEditor(text: text)
      .font(.body)
      .accessibilityLabel(name)
      .frame(minHeight: minHeight)
      .overlay(alignment: .topLeading) {
        if text.wrappedValue.isEmpty {
          Text(placeholder)
            .foregroundStyle(.tertiary)
            .padding(.leading, 5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .padding(8)
      .background(
        RoundedRectangle(cornerRadius: DesignTokens.Radius.card)
          .fill(Color(nsColor: .textBackgroundColor))
      )
      .overlay(
        RoundedRectangle(cornerRadius: DesignTokens.Radius.card)
          .stroke(Color.secondary.opacity(0.2))
      )
  }
}
