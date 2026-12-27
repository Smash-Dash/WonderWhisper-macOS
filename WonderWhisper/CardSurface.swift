import SwiftUI

/// A card for surfaces outside a grouped `Form` (main window, meetings): content padded on the
/// card fill with the card radius and the shared hairline. Settings pages get the same look
/// from `SettingsPage` sections, so they don't use this.
struct CardSurface: ViewModifier {
  var padding: CGFloat = DesignTokens.Spacing.medium

  func body(content: Content) -> some View {
    content
      .padding(padding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        DesignTokens.Palette.cardFill,
        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
      )
      .surfaceOutline(
        RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous),
        DesignTokens.Palette.separator
      )
  }
}

extension View {
  /// The line around a surface that holds controls. Use this and not an overlay with
  /// `strokeBorder`: on macOS 26 such a border takes every click inside it at some heights (a
  /// radius of 10 at 40 and 48 points, for one; any capsule), and the controls under it are dead.
  func surfaceOutline(
    _ shape: some InsettableShape, _ color: Color, lineWidth: CGFloat = 0.5
  ) -> some View {
    overlay { shape.strokeBorder(color, lineWidth: lineWidth).allowsHitTesting(false) }
  }

  /// Wraps the view in a card. See `CardSurface`.
  func cardSurface(padding: CGFloat = DesignTokens.Spacing.medium) -> some View {
    modifier(CardSurface(padding: padding))
  }
}

/// A section title above a card, outside a grouped `Form`: plain text, no rule, no caps.
struct SectionHeader: View {
  let title: String
  private let accessory: AnyView?

  init(_ title: String) {
    self.title = title
    self.accessory = nil
  }

  init<Accessory: View>(_ title: String, @ViewBuilder accessory: () -> Accessory) {
    self.title = title
    self.accessory = AnyView(accessory())
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline) {
      Text(title)
        .font(DesignTokens.Typography.headline)
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: DesignTokens.Spacing.xSmall)
      if let accessory {
        accessory
      }
    }
  }
}

#Preview {
  VStack(alignment: .leading, spacing: DesignTokens.Spacing.xSmall) {
    SectionHeader("Recent") {
      Button("Clear") {}.buttonStyle(.borderless)
    }
    Text("Card content").cardSurface()
  }
  .padding()
  .frame(width: 400)
}
