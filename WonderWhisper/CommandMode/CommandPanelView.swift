import Combine
import SwiftUI

/// The Command panel, drawn from one `CommandPanelContent`. Values are those of the Paper page
/// "Command Mode".
struct CommandPanelView: View {
  static let width: CGFloat = 560
  private static let headerHeight: CGFloat = 44
  private static let footerHeight: CGFloat = 52

  private typealias Colors = DesignTokens.Palette.CommandPanel

  let content: CommandPanelContent
  /// The list of earlier sessions, when there is one.
  var recent: CommandRecentSessions?
  let icon: NSImage?
  let appName: String
  let windowTitle: String?
  /// The panel's text scrolls once the whole panel would be taller than this.
  var maximumHeight: CGFloat = 600
  var level: AnyPublisher<Float, Never> = Empty().eraseToAnyPublisher()
  let onAction: (CommandPanelAction) -> Void
  /// The new text, and whether the change was pasted or dropped in.
  let onEdit: (String, Bool) -> Void
  let onUnlock: (String) -> Void
  var onRemoveReference: (CommandReference.Kind) -> Void = { _ in }
  var onOpenSource: (CommandSource) -> Void = { _ in }
  var onOpenRecent: (UUID) -> Void = { _ in }
  @State private var listHeight: CGFloat = 0

  var body: some View {
    VStack(spacing: 0) {
      header
      VStack(alignment: .leading, spacing: 12) {
        if !content.hasNoText {
          CommandDraftEditor(text: content.text, maximumHeight: textHeight, onEdit: onEdit)
        }
        if content.hasPills { pillRow }
        if let memories = content.memories, memories.isListOpen {
          CommandMemoryList(statements: memories.statements)
        }
        if let quote = content.quote { row { quoteRow(quote) } }
        if content.hasNoText {
          notices
        } else if !content.notices.isEmpty {
          row { notices }
        }
        if let notice = content.memoryNotice { row { memoryNotice(notice) } }
      }
      .padding(EdgeInsets(top: 4, leading: 20, bottom: 18, trailing: 20))
      // The list lies over the draft; a short panel makes room for it.
      .frame(
        minHeight: isListOpen ? CommandRecentList.top + listHeight + 12 - Self.headerHeight : nil,
        alignment: .top
      )
      footer
    }
    .frame(width: Self.width)
    .fixedSize(horizontal: false, vertical: true)
    .background(Colors.surface)
    .overlay(alignment: .topTrailing) {
      if isListOpen, let recent {
        ZStack(alignment: .topTrailing) {
          // A click beside the list closes it and does nothing else.
          Color.clear.contentShape(Rectangle()).onTapGesture { recent.close() }
            .accessibilityHidden(true)
          CommandRecentList(
            recent: recent, maximumHeight: maximumHeight - CommandRecentList.top - 12,
            onOpen: onOpenRecent
          )
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
          .padding(EdgeInsets(top: CommandRecentList.top, leading: 0, bottom: 0, trailing: 16))
        }
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.panel, style: .continuous))
    .surfaceOutline(
      RoundedRectangle(cornerRadius: DesignTokens.Radius.panel, style: .continuous),
      Colors.border, lineWidth: 1
    )
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Command Mode")
  }

  private var textHeight: CGFloat {
    // The rows below the text are about this tall each.
    let rows = (content.hasPills ? 36 : 0) + (content.quote == nil ? 0 : 45)
      + CGFloat(content.notices.count) * 50 + (content.memoryNotice == nil ? 0 : 45)
      + (content.memories?.isListOpen == true
        ? min(CGFloat(content.memories?.statements.count ?? 0) * 36, CommandMemoryList.maximumHeight)
          + 12 : 0)
    return max(69, maximumHeight - Self.headerHeight - Self.footerHeight - 22 - rows)
  }

  private var isListOpen: Bool { recent?.isOpen == true }

  private var header: some View {
    HStack(spacing: 8) {
      if let icon {
        Image(nsImage: icon).resizable().frame(width: 16, height: 16).accessibilityHidden(true)
      }
      Text(appName)
        .font(DesignTokens.Typography.body.weight(.medium))
        .foregroundStyle(DesignTokens.Palette.primary)
      if let windowTitle, !windowTitle.isEmpty, windowTitle != appName {
        Text(windowTitle)
          .font(DesignTokens.Typography.body)
          .foregroundStyle(Colors.secondaryText)
      }
      Spacer(minLength: 8)
      if let canShow = content.canShowRecent {
        CommandClockButton(isOpen: isListOpen, isEnabled: canShow || isListOpen) {
          onAction(.recent)
        }
        // 10 beside the first step, which the row's own gap is part of.
        .padding(.trailing, content.badge == nil ? 0 : 2)
        // Over the area that closes the list.
        .zIndex(1)
      }
      if let badge = content.badge {
        if let stepper = content.stepper {
          self.stepper(stepper, badge: badge)
        } else {
          Text(badge)
            .font(DesignTokens.Typography.secondary)
            .foregroundStyle(Colors.secondaryText)
            .fixedSize()
        }
      }
    }
    .lineLimit(1)
    .padding(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 16))
    .frame(height: Self.headerHeight)
  }

  private func stepper(_ stepper: CommandPanelContent.Stepper, badge: String) -> some View {
    HStack(spacing: 2) {
      chevron(
        .undo, title: stepper.previousTitle, badge: badge, isEnabled: stepper.hasPrevious
      )
      Text(badge)
        .font(DesignTokens.Typography.secondary)
        .foregroundStyle(DesignTokens.Palette.primary)
        .monospacedDigit()
        .fixedSize()
        // The controls stay under the pointer while the number changes.
        .frame(minWidth: 84)
      chevron(.redo, title: CommandPanelCopy.nextDraft, badge: badge, isEnabled: stepper.hasNext)
    }
    .fixedSize()
  }

  private func chevron(
    _ action: CommandPanelAction, title: String, badge: String, isEnabled: Bool
  ) -> some View {
    Button { onAction(action) } label: {
      CommandChevron()
        .stroke(
          isEnabled ? DesignTokens.Palette.primary : Colors.disabledSymbol,
          style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
        )
        .frame(width: 8, height: 12)
        .scaleEffect(x: action == .redo ? -1 : 1)
        .frame(width: 24, height: 24)
        .background(
          isEnabled ? Colors.keycap : .clear,
          in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable(false)
    .disabled(!isEnabled)
    .help(title)
    .accessibilityLabel(title)
    .accessibilityValue(badge)
    .accessibilityHint(
      action == .undo ? CommandPanelCopy.previousDraftHint : CommandPanelCopy.nextDraftHint
    )
    .accessibilityIdentifier(action.controlID)
    .hitTestAnchor(action.controlID)
  }

  private func row(@ViewBuilder _ content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Colors.hairline.frame(height: 1)
      content()
    }
  }

  /// One row of small pills, whatever their number: the ones that do not fit scroll into view,
  /// and the row fades out at its end to show that it goes on.
  private var pillRow: some View {
    ViewThatFits(in: .horizontal) {
      pills
      ScrollView(.horizontal) { pills.padding(.trailing, 32) }
        .scrollIndicators(.never)
        .mask {
          HStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
              .frame(width: 32)
          }
        }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .frame(height: 24)
  }

  private var pills: some View {
    HStack(spacing: 8) {
      if let memories = content.memories { memoryPill(memories) }
      ForEach(Array(content.locks.enumerated()), id: \.offset) { index, lock in
        pill(
          CommandPanelCopy.kept(lock.phrase), removes: CommandPanelCopy.unlock(lock.phrase),
          isRemovable: lock.isRemovable, controlID: CommandPanelContent.Lock.controlID(index)
        ) { onUnlock(lock.phrase) }
      }
      if !content.sources.isEmpty { sourcePill }
      ForEach(content.references, id: \.kind) { reference in
        pill(
          CommandPanelCopy.reference(reference.kind),
          removes: CommandPanelCopy.removeReference(reference.kind),
          isRemovable: reference.isRemovable, controlID: reference.kind.controlID
        ) { onRemoveReference(reference.kind) }
      }
    }
  }

  private func pill(
    _ text: String, removes: String, isRemovable: Bool, controlID: String,
    onRemove: @escaping () -> Void
  ) -> some View {
    pill {
      Text(text)
        .lineLimit(1)
        .padding(.leading, 10)
      Button(action: onRemove) {
        Text("×").frame(width: 24, height: 24).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .focusable(false)
      .disabled(!isRemovable)
      .help(removes)
      .accessibilityLabel(removes)
      .accessibilityIdentifier(controlID)
      .hitTestAnchor(controlID)
    }
  }

  /// How many memories the draft was written with. A click lists them.
  private func memoryPill(_ memories: CommandPanelContent.Memories) -> some View {
    let title = memories.isListOpen ? CommandPanelCopy.hideMemories : CommandPanelCopy.showMemories
    return pill {
      Button { onAction(.memories) } label: {
        HStack(spacing: 5) {
          Text(CommandPanelCopy.memories(memories.statements.count)).lineLimit(1)
          CommandChevron()
            .stroke(Colors.secondaryText, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .frame(width: 8, height: 12)
            .rotationEffect(.degrees(memories.isListOpen ? 90 : -90))
            .scaleEffect(0.7)
        }
        .padding(.leading, 10)
        .frame(height: 24)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .focusable(false)
      .help("\(title) (⌘I)")
      .accessibilityLabel(CommandPanelCopy.memories(memories.statements.count))
      .accessibilityHint(title)
      .accessibilityIdentifier(CommandPanelAction.memories.controlID)
      .hitTestAnchor(CommandPanelAction.memories.controlID)
      Button { onAction(.stopMemories) } label: {
        Text("×").frame(width: 24, height: 24).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .focusable(false)
      .disabled(!memories.isRemovable)
      .help("\(CommandPanelCopy.stopMemories) (⇧⌘I)")
      .accessibilityLabel(CommandPanelCopy.stopMemories)
      .accessibilityIdentifier(CommandPanelAction.stopMemories.controlID)
      .hitTestAnchor(CommandPanelAction.stopMemories.controlID)
    }
  }

  private func memoryNotice(_ notice: CommandPanelContent.MemoryNotice) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text(notice.text)
        .font(DesignTokens.Typography.body)
        .foregroundStyle(notice.isProblem ? Colors.attention : Colors.spokenText)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      if notice.canUndo {
        control(
          .undoMemory,
          key: .init(action: .undoMemory, cap: "⌘U", title: CommandPanelCopy.undoMemory)
        )
      }
    }
    .frame(minHeight: 20)
  }

  /// Where a looked-up fact is from. A click opens the page; nothing else does.
  private var sourcePill: some View {
    pill {
      if content.sources.count == 1 {
        source(0, title: CommandPanelCopy.source(content.sources[0])).padding(.horizontal, 10)
      } else {
        Text(CommandPanelCopy.sources).padding(.leading, 10)
        ForEach(content.sources.indices, id: \.self) { index in
          if index > 0 { Text("·").accessibilityHidden(true) }
          source(index, title: content.sources[index].host).padding(.horizontal, 4)
        }
        Spacer().frame(width: 6)
      }
    }
  }

  private func source(_ index: Int, title: String) -> some View {
    let source = content.sources[index]
    return Button { onOpenSource(source) } label: {
      Text(title).lineLimit(1).frame(height: 24).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable(false)
    .help(source.url.absoluteString)
    .accessibilityLabel(title)
    .accessibilityHint(CommandPanelCopy.openSource(source.host))
    .accessibilityIdentifier(CommandPanelContent.sourceControlID(index))
    .hitTestAnchor(CommandPanelContent.sourceControlID(index))
  }

  private func pill(@ViewBuilder _ content: () -> some View) -> some View {
    HStack(spacing: 0, content: content)
    .font(DesignTokens.Typography.secondary)
    .foregroundStyle(Colors.spokenText)
    .frame(height: 24)
    .background(Colors.hairline, in: Capsule())
    .fixedSize()
  }

  private func quoteRow(_ quote: CommandPanelContent.Quote) -> some View {
    HStack(spacing: 12) {
      Text("\u{201C}\(quote.words.replacingOccurrences(of: "\n", with: " "))\u{201D}")
        .font(DesignTokens.Typography.body)
        .foregroundStyle(Colors.secondaryText)
        .lineLimit(1)
        .truncationMode(.tail)
        .accessibilityLabel("You said: \(quote.words)")
      Spacer(minLength: 0)
      if let title = quote.flipTitle {
        control(.flipReading, key: .init(action: .flipReading, cap: "⇥", title: title))
      }
    }
    .frame(minHeight: 20)
  }

  private var notices: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(content.notices, id: \.title) { notice in
        VStack(alignment: .leading, spacing: 2) {
          Text(notice.title)
            .font(DesignTokens.Typography.body.weight(.medium))
            .foregroundStyle(notice.tone == .failure ? Colors.failure : Colors.attention)
          if let detail = notice.detail {
            Text(detail)
              .font(DesignTokens.Typography.body)
              .foregroundStyle(Colors.secondaryText)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
      }
    }
  }

  private var footer: some View {
    HStack(spacing: 14) {
      if content.isListening { CommandWaveform(level: level) }
      if let status = content.status {
        Text(status)
          .font(DesignTokens.Typography.secondary)
          .foregroundStyle(Colors.secondaryText)
        Spacer(minLength: 0)
      }
      ForEach(content.keys, id: \.cap) { key in
        if let action = key.action {
          control(action, key: key)
        } else {
          keyLabel(cap: key.cap, title: key.title).accessibilityElement(children: .combine)
        }
      }
      if content.status == nil { Spacer(minLength: 0) }
      if let button = content.button { primary(button) }
    }
    .padding(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 12))
    .frame(height: Self.footerHeight)
    .overlay(alignment: .top) { Colors.hairline.frame(height: 1).allowsHitTesting(false) }
  }

  private func control(_ action: CommandPanelAction, key: CommandPanelContent.Key) -> some View {
    Button { onAction(action) } label: {
      keyLabel(cap: key.cap, title: key.title).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable(false)
    .help(key.help ?? "")
    .accessibilityLabel(key.title)
    .accessibilityHint((key.help.map { "\($0). " } ?? "") + "Key: \(key.cap)")
    .accessibilityIdentifier(action.controlID)
    .hitTestAnchor(action.controlID)
  }

  private func keyLabel(cap: String, title: String) -> some View {
    HStack(spacing: 6) {
      Text(cap)
        .font(DesignTokens.Typography.secondary.weight(.medium))
        .foregroundStyle(DesignTokens.Palette.primary)
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(Colors.keycap, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
      Text(title)
        .font(DesignTokens.Typography.secondary)
        .foregroundStyle(Colors.secondaryText)
    }
    .fixedSize()
  }

  private func primary(_ button: CommandPanelContent.Button) -> some View {
    Button { onAction(.paste) } label: {
      HStack(spacing: 8) {
        Text(button.title).font(DesignTokens.Typography.body.weight(.semibold))
        Image(systemName: "return")
          .font(DesignTokens.Typography.secondary)
          .foregroundStyle(button.isEnabled ? Colors.buttonSymbol : Colors.disabledText)
      }
      .foregroundStyle(button.isEnabled ? DesignTokens.Palette.onPrimary : Colors.disabledText)
      .padding(.horizontal, 14)
      .frame(height: 30)
      .background(
        button.isEnabled ? DesignTokens.Palette.primary : Colors.keycap,
        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable(false)
    .disabled(!button.isEnabled)
    .fixedSize()
    .accessibilityLabel(button.title)
    .accessibilityHint("Key: Return")
    .accessibilityIdentifier(CommandPanelAction.paste.controlID)
    .hitTestAnchor(CommandPanelAction.paste.controlID)
  }
}

/// Points to the previous draft, drawn for a box of 8 by 12.
private struct CommandChevron: Shape {
  func path(in rect: CGRect) -> Path {
    Path { path in
      path.move(to: CGPoint(x: 6, y: 1.5))
      path.addLine(to: CGPoint(x: 1.75, y: 6))
      path.addLine(to: CGPoint(x: 6, y: 10.5))
    }
  }
}

/// Ten bars that follow the microphone.
private struct CommandWaveform: View {
  let level: AnyPublisher<Float, Never>
  @State private var levels = Array(repeating: Float(0.15), count: 10)

  var body: some View {
    HStack(spacing: 3) {
      ForEach(levels.indices, id: \.self) { index in
        Capsule()
          .fill(DesignTokens.Palette.CommandPanel.failure)
          .frame(width: 3, height: 4 + 16 * CGFloat(min(max(levels[index], 0), 1)))
      }
    }
    .frame(height: 20)
    .onReceive(level) { levels = Array(levels.dropFirst()) + [$0] }
    .accessibilityHidden(true)
  }
}
