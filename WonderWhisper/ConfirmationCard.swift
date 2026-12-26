import SwiftUI

/// A question over a page, for a deletion that cannot be undone. Drawn in the page rather than as
/// a system alert, as in the Paper design. Escape cancels and Command-Delete confirms; Return does
/// nothing, so it cannot delete by accident.
struct ConfirmationCard: View {
  static let cancelID = "confirmation.cancel"
  static let confirmID = "confirmation.confirm"

  let title: String
  let message: String
  let confirmTitle: String
  /// Confirmed and not finished: the question stays, and neither button does anything.
  var isWorking = false
  let onCancel: () -> Void
  let onConfirm: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xSmall) {
      Text(title)
        .font(.system(size: 14, weight: .semibold))
        .accessibilityAddTraits(.isHeader)
      Text(message)
        .font(.system(size: 13))
        .lineSpacing(3)
        .foregroundStyle(.secondary)
      HStack(spacing: DesignTokens.Spacing.xSmall) {
        Spacer(minLength: 0)
        Button(CommandMemoryCopy.cancel, action: onCancel)
          .buttonStyle(.outline)
          .keyboardShortcut(.cancelAction)
          .help("Cancel (Esc)")
          .hitTestAnchor(Self.cancelID)
        Button(confirmTitle, action: onConfirm)
          .buttonStyle(.destructive)
          // What a Mac keyboard's Delete sends; `KeyEquivalent.delete` is U+0008 and never matches.
          .keyboardShortcut("\u{7F}", modifiers: .command)
          .help("\(confirmTitle) (⌘⌫)")
          .hitTestAnchor(Self.confirmID)
      }
      .disabled(isWorking)
      .padding(.top, DesignTokens.Spacing.xSmall)
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(20)
    .frame(maxWidth: 380)
    .background {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(DesignTokens.Palette.raisedFill)
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
    }
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(DesignTokens.Palette.outline, lineWidth: 0.5)
    )
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.isModal)
  }
}
