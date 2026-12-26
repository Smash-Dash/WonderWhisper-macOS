import SwiftUI

/// The clock in the panel's header that opens the list of earlier sessions. Values are those of the
/// Paper artboard "Command Mode · switch drafts, recent sessions".
struct CommandClockButton: View {
  private typealias Colors = DesignTokens.Palette.CommandPanel

  let isOpen: Bool
  let isEnabled: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      CommandClock()
        .stroke(
          !isEnabled ? Colors.disabledSymbol
            : isOpen ? DesignTokens.Palette.primary : Colors.secondaryText,
          style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round)
        )
        .frame(width: 14, height: 14)
        .frame(width: 24, height: 24)
        .background(
          isOpen ? Colors.keycap : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable(false)
    .disabled(!isEnabled)
    .help("\(CommandPanelCopy.showRecent) (⌘Y)")
    .accessibilityLabel(CommandPanelCopy.showRecent)
    .accessibilityHint("Key: Command Y")
    .accessibilityIdentifier(CommandPanelAction.recent.controlID)
    .hitTestAnchor(CommandPanelAction.recent.controlID)
  }
}

/// Drawn for a box of 14 by 14.
private struct CommandClock: Shape {
  func path(in rect: CGRect) -> Path {
    Path { path in
      path.addEllipse(in: CGRect(x: 1.25, y: 1.25, width: 11.5, height: 11.5))
      path.move(to: CGPoint(x: 7, y: 3.8))
      path.addLine(to: CGPoint(x: 7, y: 7.2))
      path.addLine(to: CGPoint(x: 9.2, y: 8.5))
    }
  }
}

/// Earlier sessions, newest first, over the draft. The keys belong to it while it is open:
/// `CommandPanelController` moves the selection and opens the row.
struct CommandRecentList: View {
  private typealias Colors = DesignTokens.Palette.CommandPanel

  /// Below the top of the panel.
  static let top: CGFloat = 42
  private static let rowHeight: CGFloat = 50
  private static let titleHeight: CGFloat = 26

  @Environment(\.colorScheme) private var scheme
  let recent: CommandRecentSessions
  let maximumHeight: CGFloat
  var now = Date()
  let onOpen: (UUID) -> Void

  /// Identifies a row, by its place in the list.
  static func controlID(_ index: Int) -> String { "command.panel.recent.\(index)" }

  /// The whole row as VoiceOver reads it.
  static func label(_ row: CommandSessionSummary) -> String {
    [
      row.firstWords, row.appName, CommandPanelCopy.drafts(row.draftCount),
      CommandPanelCopy.time(row.date, now: Date(), calendar: .current)
    ].compactMap { $0 }.joined(separator: ", ")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(CommandPanelCopy.recent)
        .foregroundStyle(Colors.secondaryText)
        .padding(EdgeInsets(top: 6, leading: 10, bottom: 4, trailing: 10))
        .accessibilityAddTraits(.isHeader)
      if recent.hasFailed { message(CommandPanelCopy.recentGone, Colors.attention) }
      if let rows = recent.rows {
        if rows.isEmpty {
          if !recent.hasFailed { message(CommandPanelCopy.noRecent, Colors.secondaryText) }
        } else {
          list(rows)
        }
      } else {
        // Reading takes a few milliseconds; a word about it would only flash.
        Color.clear.frame(height: Self.rowHeight)
      }
    }
    .font(DesignTokens.Typography.secondary)
    .padding(6)
    .frame(width: 360, alignment: .leading)
    .background {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(Colors.listSurface)
        .shadow(color: .black.opacity(scheme == .dark ? 0.6 : 0.16), radius: 20, y: 16)
    }
    .overlay {
      RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Colors.listBorder)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(CommandPanelCopy.showRecent)
  }

  private func message(_ text: String, _ color: Color) -> some View {
    Text(text)
      .foregroundStyle(color)
      .padding(EdgeInsets(top: 8, leading: 10, bottom: 10, trailing: 10))
  }

  private func list(_ rows: [CommandSessionSummary]) -> some View {
    let height = CGFloat(rows.count) * Self.rowHeight
    // Half a row at the end shows that there are more.
    let room = max(2.5, ((maximumHeight - Self.titleHeight - 12) / Self.rowHeight).rounded() - 0.5)
    return ScrollViewReader { scroll in
      ScrollView {
        VStack(spacing: 0) {
          ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            self.row(row, at: index).id(index)
          }
        }
      }
      .scrollIndicators(.automatic)
      .scrollBounceBehavior(.basedOnSize)
      .frame(height: min(height, min(room, 6.5) * Self.rowHeight))
      .onChange(of: recent.selection) { _, index in scroll.scrollTo(index) }
    }
  }

  private func row(_ row: CommandSessionSummary, at index: Int) -> some View {
    Button { onOpen(row.id) } label: {
      HStack(spacing: 10) {
        AppIconView(bundleID: row.bundleID, size: 16)
        VStack(alignment: .leading, spacing: 0) {
          Text(row.firstWords)
            .font(DesignTokens.Typography.body)
            .foregroundStyle(DesignTokens.Palette.primary)
            .frame(height: 18)
          Text([row.appName, CommandPanelCopy.drafts(row.draftCount)].compactMap { $0 }
            .joined(separator: " · "))
            .foregroundStyle(Colors.secondaryText)
            .frame(height: 16)
        }
        .lineLimit(1)
        Spacer(minLength: 0)
        Text(CommandPanelCopy.time(row.date, now: now, calendar: .current))
          .foregroundStyle(Colors.secondaryText)
          .monospacedDigit()
          .fixedSize()
      }
      .padding(.horizontal, 10)
      .frame(height: Self.rowHeight)
      .background(
        index == recent.selection ? Colors.listSelection : .clear,
        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable(false)
    .onContinuousHover { phase in
      // Only a pointer that moves: the list can open under one that rests there.
      if case .active = phase, NSApp.currentEvent?.type == .mouseMoved { recent.select(index) }
    }
    .accessibilityLabel(Self.label(row))
    .accessibilityAddTraits(index == recent.selection ? .isSelected : [])
    .accessibilityIdentifier(Self.controlID(index))
    .hitTestAnchor(Self.controlID(index))
  }
}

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
