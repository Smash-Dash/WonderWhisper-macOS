import SwiftUI

/// One memory: its text and one muted line. It opens in place on a card to show the words it was
/// learnt from, and turns into a field while it is edited.
struct CommandMemoryRow: View {
  private typealias Copy = CommandMemoryCopy
  private typealias ControlID = CommandMemoryPage.ControlID

  let model: CommandMemoryPageModel
  let record: CommandMemory.Record
  @FocusState.Binding var focusedRow: UUID?
  /// Up (-1) or down (1) to the next row.
  let onMove: (Int) -> Void

  /// A long history of examples is cut to the newest few.
  private static let exampleLimit = 8

  private var isOpen: Bool { model.openRow == record.id }
  private var status: CommandMemory.Record.Status { model.status(of: record) }

  var body: some View {
    switch model.editor {
    case .edit(record.id):
      CommandMemoryEditCard(model: model, record: record).padding(.vertical, 6)
    case .use(record.id):
      CommandMemoryReplaceCard(model: model, record: record).padding(.vertical, 6)
    default:
      row
    }
  }

  private var row: some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
      HStack(spacing: DesignTokens.Spacing.small) {
        text
        controls
      }
      if isOpen { details }
    }
    .modifier(RowSurface(isOpen: isOpen, isFocused: focusedRow == record.id))
    .contentShape(Rectangle())
    .contextMenu { menuItems }
    .focusable()
    .focused($focusedRow, equals: record.id)
    .focusEffectDisabled()
    .onKeyPress(phases: .down, action: press)
    .accessibilityElement(children: .contain)
  }

  /// Keys for the row that has the focus. Modified keys stay with the app's shortcuts.
  private func press(_ key: KeyPress) -> KeyPress.Result {
    guard model.confirmation == nil,
          key.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
    let isCandidate = status == .candidate
    switch key.key {
    case .upArrow: onMove(-1)
    case .downArrow: onMove(1)
    case .space, .return: model.toggle(record.id)
    case .escape where isOpen: model.toggle(record.id)
    // A Mac keyboard's Delete sends U+007F; `KeyEquivalent.delete` is U+0008.
    case .delete, .deleteForward, "\u{7F}": model.askToDelete(record.id)
    case "e" where !isCandidate: model.startEditing(record.id)
    case "p" where !isCandidate: Task { await model.togglePin(record.id) }
    case "u" where status != .active: Task { await model.useAsIs(record.id) }
    default: return .ignored
    }
    return .handled
  }

  // MARK: - Text

  private var text: some View {
    Button { model.toggle(record.id) } label: {
      VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxSmall) {
        Text(record.preference.statement)
          .font(.system(size: 14))
          .lineSpacing(3)
          .foregroundStyle(DesignTokens.Palette.primary.opacity(status == .active ? 1 : 0.8))
          .lineLimit(isOpen ? nil : 3)
        Text(model.subtitle(of: record))
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .multilineTextAlignment(.leading)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(record.preference.statement)
    .accessibilityValue(
      (record.pinned ? Copy.pinnedPrefix : "") + model.subtitle(of: record)
    )
    .accessibilityHint(isOpen ? Copy.hidesDetails : Copy.showsDetails)
    .hitTestAnchor(ControlID.row(.open, record.id))
  }

  private var details: some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xSmall) {
      hairline.padding(.bottom, DesignTokens.Spacing.xxSmall)
      let examples = record.evidence.suffix(Self.exampleLimit)
      ForEach(examples, id: \.sessionID) { example in
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.small) {
          Text(CommandMemoryCopy.shortDate(example.date, calendar: model.services.calendar()))
            .foregroundStyle(.secondary)
            .frame(width: 48, alignment: .leading)
          if record.scope == .everywhere {
            Text(model.services.appName(example.bundleID))
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .frame(width: 72, alignment: .leading)
          }
          Text(Copy.quoted(example.excerpt))
            .foregroundStyle(DesignTokens.Palette.primary.opacity(0.85))
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
      }
      Group {
        if record.evidence.count > examples.count {
          Text(Copy.earlier(record.evidence.count - examples.count))
        }
        if record.evidence.isEmpty { Text(Copy.noExamples) }
        if let removal = model.removal(of: record) {
          Text(removal).fixedSize(horizontal: false, vertical: true)
        }
        Text(Copy.facts(record.preference))
      }
      .foregroundStyle(.secondary)
    }
    .font(.system(size: 12))
    .textSelection(.enabled)
  }

  private var hairline: some View {
    Rectangle().fill(DesignTokens.Palette.separator).frame(height: 0.5)
  }

  // MARK: - Controls

  private var controls: some View {
    HStack(spacing: 2) {
      if status == .candidate {
        useButton(Copy.useNow)
        Button { model.askToDelete(record.id) } label: {
          Text(Copy.delete)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .padding(.horizontal, DesignTokens.Spacing.xSmall)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(Copy.delete) \(Copy.short(record.preference.statement))")
        .hitTestAnchor(ControlID.row(.delete, record.id))
      } else {
        if status != .active { useButton(Copy.useAgain) }
        pinButton
        menu
      }
    }
    .fixedSize()
  }

  private func useButton(_ title: String) -> some View {
    let hint = Copy.useHint(hasExamples: !record.evidence.isEmpty)
    return Button(title) { Task { await model.useAsIs(record.id) } }
      .buttonStyle(.outline)
      .help("\(hint) (U)")
      .accessibilityLabel("\(title): \(Copy.short(record.preference.statement))")
      .accessibilityHint(hint)
      .hitTestAnchor(ControlID.row(.use, record.id))
      .padding(.trailing, DesignTokens.Spacing.xxSmall)
  }

  private var pinButton: some View {
    let title = record.pinned ? Copy.unpin : Copy.pin
    return Button { Task { await model.togglePin(record.id) } } label: {
      CommandMemoryIcon(record.pinned ? "pin.fill" : "pin", isStrong: record.pinned)
    }
    .buttonStyle(.plain)
    .help("\(title) (P)")
    .accessibilityLabel("\(title) \(Copy.short(record.preference.statement))")
    .hitTestAnchor(ControlID.row(.pin, record.id))
  }

  private var menu: some View {
    Menu { menuItems } label: { CommandMemoryIcon("ellipsis") }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .help(Copy.more(record.preference.statement))
      .accessibilityLabel(Copy.more(record.preference.statement))
      .hitTestAnchor(ControlID.row(.menu, record.id))
  }

  /// The place a memory has now carries the tick, so choosing it changes nothing.
  @ViewBuilder private var menuItems: some View {
    if status == .candidate {
      Button(Copy.useNow) { Task { await model.useAsIs(record.id) } }
    } else {
      Button(Copy.edit) { model.startEditing(record.id) }
      place(Copy.useEverywhere, .everywhere)
      let apps = model.apps(of: record)
      ForEach(apps, id: \.self) { place(Copy.onlyIn(model.services.appName($0)), .app($0)) }
      let others = model.knownApps(except: apps)
      Menu(Copy.onlyInAnother) {
        if others.isEmpty { Text(Copy.noOtherApps) }
        ForEach(others, id: \.self) { place(model.services.appName($0), .app($0)) }
      }
    }
    Divider()
    Button(Copy.deleteMenu, role: .destructive) { model.askToDelete(record.id) }
  }

  private func place(_ title: String, _ scope: CommandMemory.Scope) -> some View {
    Toggle(title, isOn: Binding(
      get: { record.scope == scope && record.exceptedApp == nil },
      set: { _ in Task { await model.use(record.id, in: scope) } }
    ))
  }
}

/// A closed row has a hairline above it; the open one is a card.
private struct RowSurface: ViewModifier {
  let isOpen: Bool
  let isFocused: Bool

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
    content
      .padding(isOpen ? CommandMemoryPage.Layout.cardPadding : 0)
      .padding(.vertical, isOpen ? 0 : DesignTokens.Spacing.small)
      .background(isOpen ? DesignTokens.Palette.cardFill : .clear, in: shape)
      .surfaceOutline(shape, isOpen ? DesignTokens.Palette.separator : .clear)
      .overlay(alignment: .top) {
        if !isOpen { Rectangle().fill(DesignTokens.Palette.separator).frame(height: 0.5) }
      }
      .overlay {
        if isFocused {
          shape.strokeBorder(DesignTokens.Palette.sidebarSymbol, lineWidth: 1.5)
            .padding(.horizontal, isOpen ? 0 : -DesignTokens.Spacing.xSmall)
            .padding(.vertical, isOpen ? 0 : 2)
            .allowsHitTesting(false)
        }
      }
      .padding(.vertical, isOpen ? 6 : 0)
  }
}
