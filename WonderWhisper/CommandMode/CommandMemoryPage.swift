import SwiftUI

/// The Memory page: what Command Mode remembers, by where it is used, with the words each memory
/// was learnt from. Layout from the Paper page "Command Mode", artboards "Memory page" and
/// "Memory page, empty and menus".
struct CommandMemoryPage: View {
  private typealias Copy = CommandMemoryCopy

  @State private var model: CommandMemoryPageModel
  @FocusState private var focusedRow: UUID?
  @State private var focusing: Task<Void, Never>?

  init(model: CommandMemoryPageModel? = nil) {
    _model = State(initialValue: model ?? CommandMemoryPageModel())
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: Layout.sectionGap) {
          header
          if model.status != nil {
            banner
            // While the store can't be used its banner says so, and nothing under it could be
            // saved. What was typed comes back with the memories.
            if model.isUsable {
              if model.editor == .add { CommandMemoryAddForm(model: model) }
              content(proxy)
            }
          } else {
            ProgressView()
              .controlSize(.small)
              .frame(maxWidth: .infinity)
          }
        }
        .frame(maxWidth: TimelinePage.Layout.column)
        .padding(.horizontal, DesignTokens.Spacing.large)
        .padding(.top, Layout.top)
        .padding(.bottom, model.notice == nil ? DesignTokens.Spacing.xLarge : Layout.noticeRoom)
        .frame(maxWidth: .infinity)
      }
      .onChange(of: model.focusRequest) { _, request in
        guard let request else { return }
        if request.isField {
          // The field takes the keyboard itself.
          focusing?.cancel()
        } else {
          focus(request.row, proxy)
        }
        if request.isCentred { centre(request.row, proxy) }
      }
    }
    .disabled(model.confirmation != nil)
    .accessibilityHidden(model.confirmation != nil)
    .overlay(alignment: .bottom) { noticeBar }
    .overlay { confirmation }
    .background(DesignTokens.Palette.windowBackground)
    .task { await model.open() }
    .onChange(of: focusedRow) { _, row in
      if let row { model.lastFocusedRow = row }
    }
    .onChange(of: model.confirmation) { _, confirmation in
      // The keys belong to the question, not to the row behind it.
      if confirmation != nil {
        focusing?.cancel()
        focusedRow = nil
      }
    }
    .onChange(of: model.editor) { _, editor in
      // The keyboard belongs to its text field now.
      if editor != nil { focusing?.cancel() }
    }
    .onDisappear { focusing?.cancel() }
    .onChange(of: model.memory) { model.reconcile() }
    // An outdated store is empty. If the file it reads again is empty too, only this changes.
    .onChange(of: model.status) { model.reconcile() }
    .onChange(of: model.notice) { _, notice in
      if let notice { AccessibilityNotification.Announcement(notice.text).post() }
    }
  }

  // MARK: - Header

  private var header: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: DesignTokens.Spacing.xSmall) {
        Text(Copy.title)
          .font(.system(size: 28, weight: .bold))
          .tracking(-0.56)
          .accessibilityAddTraits(.isHeader)
        Spacer(minLength: DesignTokens.Spacing.small)
        Button(model.keepsDraft ? Copy.continueAdding : Copy.add) { model.startAdding() }
          .buttonStyle(.outline)
          .disabled(!model.isUsable || model.editor == .add)
          .help(model.keepsDraft ? Copy.continueHelp : Copy.addHelp)
          .accessibilityLabel(model.keepsDraft ? Copy.continueAdding : Copy.addHelp)
          .hitTestAnchor(ControlID.add)
        pageMenu
      }
      explanation(Copy.subtitle)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 0) {
          // Even lines beside the switch.
          learning.frame(width: 330, alignment: .leading)
          Spacer(minLength: DesignTokens.Spacing.large)
          learnSwitch
        }
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
          learning
          learnSwitch
        }
      }
    }
  }

  private var learning: some View {
    explanation(model.learns ? Copy.learningOn : Copy.learningOff)
  }

  private func explanation(_ text: String) -> some View {
    Text(text)
      .font(.system(size: 12))
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var learnSwitch: some View {
    HStack(spacing: DesignTokens.Spacing.xxSmall) {
      InfoButton(Copy.learningTopic, message: Copy.learningInfo)
        .hitTestAnchor(ControlID.info)
      Toggle(Copy.learn, isOn: $model.learns)
        .toggleStyle(.switch)
        .controlSize(.small)
        .hitTestAnchor(ControlID.learn)
    }
    .fixedSize()
  }

  private var pageMenu: some View {
    Menu {
      Button(Copy.export) { Task { await model.export() } }
        .disabled(!model.isUsable || model.memory.records.isEmpty)
      Divider()
      // Available with nothing on the page too: deleted memories are remembered as such, and a
      // damaged file may still be there.
      Button(Copy.deleteEverythingMenu, role: .destructive) { model.askToDeleteEverything() }
        .disabled(model.status == nil)
    } label: {
      CommandMemoryIcon("ellipsis")
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(Copy.pageMenu)
    .accessibilityLabel(Copy.pageMenu)
    .hitTestAnchor(ControlID.pageMenu)
  }

  // MARK: - Store status

  @ViewBuilder private var banner: some View {
    switch model.status {
    case .setAside where model.showsSetAside:
      statusCard(Copy.setAside) {
        Button(Copy.showInFinder) { model.showSetAside() }
          .hitTestAnchor(ControlID.showInFinder)
        Button(Copy.ok) { model.dismissSetAside() }
          .hitTestAnchor(ControlID.statusOK)
      }
    case .unavailable:
      statusCard(Copy.unavailable) { tryAgain }
    case .stale:
      statusCard(Copy.stale) { tryAgain }
    case .eraseFailed:
      statusCard(Copy.eraseFailed) { tryAgain }
    case .ready, .setAside, nil:
      EmptyView()
    }
  }

  private var tryAgain: some View {
    Button(Copy.tryAgain) { Task { await model.tryAgain() } }
      .disabled(model.isWorking)
      .hitTestAnchor(ControlID.tryAgain)
  }

  private func statusCard(
    _ text: String, @ViewBuilder actions: () -> some View
  ) -> some View {
    HStack(spacing: DesignTokens.Spacing.small) {
      Image(systemName: StatusBadge.Kind.warning.symbol)
        .foregroundStyle(DesignTokens.Palette.warning)
        .accessibilityHidden(true)
      Text(text)
        .font(.system(size: 13))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: DesignTokens.Spacing.xSmall, content: actions)
        .buttonStyle(.outline)
        .fixedSize()
    }
    .cardSurface(padding: Layout.cardPadding)
  }

  // MARK: - Memories

  @ViewBuilder private func content(_ proxy: ScrollViewProxy) -> some View {
    let groups = model.groups
    if groups.isEmpty {
      if model.editor != .add { emptyState }
    } else {
      ForEach(groups) { group in
        VStack(alignment: .leading, spacing: 0) {
          groupTitle(group.id)
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(group.records) { record in
              CommandMemoryRow(
                model: model, record: record, focusedRow: $focusedRow,
                onMove: { move(from: record.id, by: $0, in: groups, proxy) }
              )
              .id(record.id)
            }
          }
        }
      }
    }
  }

  private func groupTitle(_ kind: CommandMemoryGroup.Kind) -> some View {
    HStack(spacing: DesignTokens.Spacing.xSmall) {
      switch kind {
      case .everywhere:
        Text(Copy.everywhere)
      case .app(let id):
        AppIconView(bundleID: id, size: 16)
        Text(model.services.appName(id)).lineLimit(1)
      case .learning:
        Text(Copy.stillLearning)
      }
    }
    .font(.system(size: 13, weight: .semibold))
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
    .padding(.bottom, 10)
  }

  private var emptyState: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(Copy.emptyTitle)
        .font(.system(size: 20, weight: .semibold))
        .accessibilityAddTraits(.isHeader)
      Text(Copy.emptyMessage(learns: model.learns))
        .font(.system(size: 14))
        .lineSpacing(3)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, 18)
  }

  /// The arrow keys go through all rows, over the headings.
  private func move(
    from id: UUID, by step: Int, in groups: [CommandMemoryGroup], _ proxy: ScrollViewProxy
  ) {
    let rows = groups.flatMap(\.records).map(\.id)
    guard let index = rows.firstIndex(of: id), rows.indices.contains(index + step) else { return }
    focus(rows[index + step], proxy)
  }

  /// In a long list a row far away can't be found until its group is loaded, so the page goes to
  /// the group first.
  private func centre(_ row: UUID, _ proxy: ScrollViewProxy) {
    if let group = model.groups.first(where: { $0.records.contains { $0.id == row } }) {
      proxy.scrollTo(group.id)
    }
    Task {
      try? await Task.sleep(for: .milliseconds(20))
      proxy.scrollTo(row, anchor: .center)
    }
  }

  /// A row that was an editor a moment ago, is under a question or is out of sight can't take the
  /// focus yet, and until SwiftUI notices the request reads as granted. So this asks again until
  /// the focus has held for a few turns.
  private func focus(_ row: UUID, _ proxy: ScrollViewProxy) {
    proxy.scrollTo(row)
    focusedRow = row
    focusing?.cancel()
    focusing = Task {
      var turnsHeld = 0
      for _ in 0..<15 where turnsHeld < 3 {
        try? await Task.sleep(for: .milliseconds(20))
        guard !Task.isCancelled else { return }
        if focusedRow == row {
          turnsHeld += 1
        } else {
          turnsHeld = 0
          focusedRow = row
        }
      }
    }
  }

  // MARK: - Notice

  @ViewBuilder private var noticeBar: some View {
    if let notice = model.notice {
      HStack(spacing: DesignTokens.Spacing.small) {
        if notice.isProblem {
          Image(systemName: StatusBadge.Kind.warning.symbol)
            .foregroundStyle(DesignTokens.Palette.warning)
            .accessibilityHidden(true)
        }
        Text(notice.text)
          .font(.system(size: 13))
          .fixedSize(horizontal: false, vertical: true)
        switch notice.action {
        case .undo:
          Button(Copy.undo) { Task { await model.undo() } }
            .buttonStyle(.outline)
            // While text is being edited, ⌘Z belongs to that text.
            .keyboardShortcut(model.editor == nil ? .init("z", modifiers: .command) : nil)
            .help("\(Copy.undo) (⌘Z)")
            .hitTestAnchor(ControlID.undo)
        case .show(let id):
          Button(Copy.show) { model.show(id) }
            .buttonStyle(.outline)
            .hitTestAnchor(ControlID.show)
        case nil:
          EmptyView()
        }
        Button { model.dismissNotice() } label: { CommandMemoryIcon("xmark", size: 11) }
          .buttonStyle(.plain)
          .help(Copy.dismiss)
          .accessibilityLabel(Copy.dismiss)
          .hitTestAnchor(ControlID.dismiss)
      }
      .padding(.leading, 14)
      .padding(.trailing, 6)
      .padding(.vertical, 6)
      .background {
        RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
          .fill(DesignTokens.Palette.raisedFill)
          .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
      }
      .surfaceOutline(
        RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous),
        DesignTokens.Palette.outline
      )
      .frame(maxWidth: 560)
      .padding(DesignTokens.Spacing.medium)
      .disabled(model.confirmation != nil)
    }
  }

  // MARK: - Confirmation

  @ViewBuilder private var confirmation: some View {
    if let confirmation = model.confirmation {
      ZStack {
        Color.black.opacity(0.35)
          .contentShape(Rectangle())
          .accessibilityHidden(true)
        switch confirmation {
        case .delete(let record):
          card(
            Copy.deleteTitle,
            Copy.deleteMessage(
              record.preference.statement, keepsDamagedFile: model.keepsDamagedFile
            ),
            Copy.delete
          )
        case .everything:
          card(
            Copy.deleteEverythingTitle,
            Copy.deleteEverythingMessage(keepsDamagedFile: model.keepsDamagedFile),
            Copy.deleteEverything
          )
        }
      }
    }
  }

  private func card(_ title: String, _ message: String, _ action: String) -> some View {
    ConfirmationCard(
      title: title, message: message, confirmTitle: action, isWorking: model.isConfirming,
      onCancel: { model.cancelConfirmation() },
      onConfirm: { Task { await model.confirm() } }
    )
    .padding(DesignTokens.Spacing.large)
  }

  enum Layout {
    /// Paper: 22 under the header, 26 between groups, 14 inside a card.
    static let top: CGFloat = 22
    static let sectionGap: CGFloat = 26
    static let cardPadding: CGFloat = 14
    /// Keeps the last row clear of the notice.
    static let noticeRoom: CGFloat = 96
  }

  /// Names for the off-screen click tests.
  enum ControlID {
    static let add = "memory.add"
    static let pageMenu = "memory.menu"
    static let learn = "memory.learn"
    static let info = "memory.info"
    static let tryAgain = "memory.tryAgain"
    static let showInFinder = "memory.showInFinder"
    static let statusOK = "memory.statusOK"
    static let undo = "memory.undo"
    static let show = "memory.show"
    static let dismiss = "memory.dismiss"
    static let statement = "memory.add.statement"
    static let kind = "memory.add.kind"
    static let topic = "memory.add.topic"
    static let topicInfo = "memory.add.topicInfo"
    static let knownTopics = "memory.add.knownTopics"
    static let place = "memory.add.place"
    static let editField = "memory.edit.field"
    static let cancel = "memory.editor.cancel"
    static let save = "memory.editor.save"

    enum Row: String { case open, pin, menu, use, delete }
    static func row(_ control: Row, _ id: UUID) -> String { "memory.\(control.rawValue).\(id)" }
  }
}

/// An icon button's label: a small symbol in a 28 point target.
struct CommandMemoryIcon: View {
  let symbol: String
  let size: CGFloat
  var isStrong = false

  init(_ symbol: String, size: CGFloat = 13, isStrong: Bool = false) {
    self.symbol = symbol
    self.size = size
    self.isStrong = isStrong
  }

  var body: some View {
    Image(systemName: symbol)
      .font(.system(size: size, weight: .medium))
      .foregroundStyle(isStrong ? DesignTokens.Palette.primary : DesignTokens.Palette.sidebarSymbol)
      .frame(width: 28, height: 28)
      .contentShape(Rectangle())
  }
}
