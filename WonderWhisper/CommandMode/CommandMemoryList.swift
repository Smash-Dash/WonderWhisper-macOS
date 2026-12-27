import SwiftUI

/// The memories a draft was written with, under the pill that opens them.
struct CommandMemoryList: View {
  /// 15 of them would push the draft out of the panel, so more than about 7 scroll.
  static let maximumHeight: CGFloat = 150

  let statements: [String]

  var body: some View {
    ScrollView { list }
      .scrollBounceBehavior(.basedOnSize)
      .frame(maxHeight: Self.maximumHeight)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var list: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(Array(statements.enumerated()), id: \.offset) { _, statement in
        Text(statement)
          .font(DesignTokens.Typography.body)
          .foregroundStyle(DesignTokens.Palette.CommandPanel.spokenText)
          .lineLimit(2)
          .help(statement)
          .accessibilityLabel(statement)
      }
    }
    .padding(.leading, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
