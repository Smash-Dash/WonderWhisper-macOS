import SwiftUI

/// Editing one memory in its place: the field, Cancel and Save on a card.
struct CommandMemoryEditCard: View {
  private typealias Copy = CommandMemoryCopy
  private typealias ControlID = CommandMemoryPage.ControlID

  @Bindable var model: CommandMemoryPageModel
  let record: CommandMemory.Record

  var body: some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xSmall) {
      HStack(spacing: DesignTokens.Spacing.xSmall) {
        CommandMemoryField(
          label: Copy.statement, prompt: Copy.statementPrompt, text: $model.editedText,
          startsFocused: true, onSubmit: save
        )
        .hitTestAnchor(ControlID.editField)
        CommandMemoryEditorButtons(
          title: model.changedMeanwhile == nil ? Copy.save : Copy.replace,
          isEnabled: model.canSave(record.id),
          onCancel: { model.closeEditor() }, onSave: save
        )
      }
      if let changed = model.changedMeanwhile {
        CommandMemoryHint(text: Copy.changedMeanwhile, isProblem: true)
        CommandMemoryQuote(
          text: changed.preference.statement,
          detail: Copy.place(of: changed, appName: model.services.appName)
        )
        .font(.system(size: 13))
      }
      if model.isTooLong(record.id) {
        CommandMemoryHint(text: Copy.tooLong, isProblem: true)
      } else if let app = record.exceptedApp {
        CommandMemoryHint(text: Copy.editUsesAgain(in: model.services.appName(app)))
      }
    }
    .cardSurface(padding: CommandMemoryPage.Layout.cardPadding)
  }

  private func save() { Task { await model.saveEdit() } }
}

/// Before a memory is used again: what that would do to others.
struct CommandMemoryReplaceCard: View {
  let model: CommandMemoryPageModel
  let record: CommandMemory.Record

  var body: some View {
    let effects = model.effects(ofUsing: record)
    let use = model.status(of: record) == .candidate
      ? CommandMemoryCopy.useNow : CommandMemoryCopy.useAgain
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
      Text(record.preference.statement)
        .font(.system(size: 14))
        .fixedSize(horizontal: false, vertical: true)
      CommandMemoryEffects(model: model, effects: effects)
      HStack {
        Spacer(minLength: 0)
        CommandMemoryEditorButtons(
          title: effects.contains { $0.kind == .replaced } ? CommandMemoryCopy.replace : use,
          isEnabled: true,
          onCancel: { model.closeEditor() },
          onSave: { Task { await model.useAsIs(record.id) } }
        )
      }
    }
    .cardSurface(padding: CommandMemoryPage.Layout.cardPadding)
  }
}

/// Adding a memory: its text, what kind of thing it is about and where to use it. It shows what
/// it would replace before anything is saved.
struct CommandMemoryAddForm: View {
  private typealias Copy = CommandMemoryCopy
  private typealias ControlID = CommandMemoryPage.ControlID

  @Bindable var model: CommandMemoryPageModel

  var body: some View {
    let effects = model.draftEffects
    let problem = model.draftProblem
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
      CommandMemoryField(
        label: Copy.statement, prompt: Copy.statementPrompt, text: $model.draft.statement,
        startsFocused: true, onSubmit: add
      )
      .hitTestAnchor(ControlID.statement)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: DesignTokens.Spacing.medium) {
          kindPicker
          topicField.frame(minWidth: 220)
          placePicker
        }
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
          HStack(spacing: DesignTokens.Spacing.medium) {
            kindPicker
            placePicker
          }
          topicField
        }
      }
      switch problem {
      case .tooLong: CommandMemoryHint(text: Copy.tooLong, isProblem: true)
      case .topicTooLong: CommandMemoryHint(text: Copy.topicTooLong, isProblem: true)
      case .alreadyHere: CommandMemoryHint(text: Copy.alreadyHere)
      case nil:
        CommandMemoryEffects(model: model, effects: effects)
      }
      HStack {
        Spacer(minLength: 0)
        CommandMemoryEditorButtons(
          title: problem == nil && effects.contains { $0.kind == .replaced }
            ? Copy.replace : Copy.add,
          isEnabled: model.canAdd, onCancel: { model.closeEditor() }, onSave: add
        )
      }
    }
    .cardSurface(padding: CommandMemoryPage.Layout.cardPadding)
  }

  private func add() { Task { await model.add() } }

  private var kindPicker: some View {
    Picker(Copy.kind, selection: $model.draft.kind) {
      ForEach([CommandMemory.Kind.style, .format, .spelling, .vocabulary, .appHabit], id: \.self) {
        Text(Copy.name(of: $0)).tag($0)
      }
    }
    .fixedSize()
    .hitTestAnchor(ControlID.kind)
  }

  private var placePicker: some View {
    var apps = model.knownApps()
    // The app that was chosen can be closed, or lose its last memory, while the form is open.
    if case .app(let id) = model.draft.scope, !apps.contains(id) { apps.append(id) }
    return Picker(Copy.place, selection: $model.draft.scope) {
      Text(Copy.everywhere).tag(CommandMemory.Scope.everywhere)
      ForEach(apps, id: \.self) { id in
        Text(Copy.onlyIn(model.services.appName(id))).tag(CommandMemory.Scope.app(id))
      }
    }
    .fixedSize()
    .hitTestAnchor(ControlID.place)
  }

  private var topicField: some View {
    let topics = model.knownTopics
    return HStack(spacing: DesignTokens.Spacing.xxSmall) {
      Text(Copy.topic)
      InfoButton(Copy.topic.lowercased(), message: Copy.topicInfo)
        .hitTestAnchor(ControlID.topicInfo)
      CommandMemoryField(
        label: Copy.topic, prompt: Copy.topicPrompt, text: $model.draft.topic,
        size: 13, onSubmit: add
      )
      .hitTestAnchor(ControlID.topic)
      if !topics.isEmpty {
        Menu {
          ForEach(topics, id: \.self) { topic in
            Button(topic) { model.draft.topic = topic }
          }
        } label: {
          CommandMemoryIcon("chevron.down", size: 11)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Copy.knownTopics)
        .accessibilityLabel(Copy.knownTopics)
        .hitTestAnchor(ControlID.knownTopics)
      }
    }
  }
}

/// What a change does to other memories: those that would go, then those that would change.
private struct CommandMemoryEffects: View {
  private typealias Copy = CommandMemoryCopy

  let model: CommandMemoryPageModel
  let effects: [CommandMemory.SideEffect]

  var body: some View {
    let replaced = effects.filter { $0.kind == .replaced }
    let changed = effects.filter { $0.kind != .replaced }
    if !effects.isEmpty {
      VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
        if !replaced.isEmpty { list(Copy.replaces(replaced.count), replaced) }
        if !changed.isEmpty { list(Copy.alsoChanges, changed) }
      }
      .font(.system(size: 13))
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func list(_ title: String, _ effects: [CommandMemory.SideEffect]) -> some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxSmall) {
      Text(title).foregroundStyle(.secondary)
      ForEach(effects) { effect in
        CommandMemoryQuote(
          text: effect.record.preference.statement,
          detail: Copy.detail(of: effect, appName: model.services.appName)
            ?? model.subtitle(of: effect.record)
        )
      }
    }
  }
}

/// Another memory inside a card: its text and one muted line, beside a bar.
private struct CommandMemoryQuote: View {
  let text: String
  let detail: String

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(text)
        .lineLimit(3)
      Text(detail)
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }
    .padding(.leading, DesignTokens.Spacing.small)
    .overlay(alignment: .leading) {
      Capsule().fill(DesignTokens.Palette.outline).frame(width: 2)
    }
    .accessibilityElement(children: .combine)
  }
}

private struct CommandMemoryHint: View {
  let text: String
  var isProblem = false

  var body: some View {
    HStack(spacing: 6) {
      if isProblem {
        Image(systemName: StatusBadge.Kind.warning.symbol)
          .foregroundStyle(DesignTokens.Palette.warning)
          .accessibilityHidden(true)
      }
      Text(text).foregroundStyle(.secondary)
    }
    .font(.system(size: 12))
    .accessibilityElement(children: .combine)
  }
}

/// Cancel (Escape) and the one filled button (Return).
private struct CommandMemoryEditorButtons: View {
  let title: String
  let isEnabled: Bool
  let onCancel: () -> Void
  let onSave: () -> Void

  var body: some View {
    HStack(spacing: DesignTokens.Spacing.xSmall) {
      Button(CommandMemoryCopy.cancel, action: onCancel)
        .buttonStyle(.outline)
        .keyboardShortcut(.cancelAction)
        .hitTestAnchor(CommandMemoryPage.ControlID.cancel)
      Button(title, action: onSave)
        .buttonStyle(.primary)
        .keyboardShortcut(.defaultAction)
        .disabled(!isEnabled)
        .hitTestAnchor(CommandMemoryPage.ControlID.save)
    }
    .fixedSize()
  }
}

/// The text field on a card, from the Paper frame "Editing". It grows to a few lines.
private struct CommandMemoryField: View {
  let label: String
  let prompt: String
  @Binding var text: String
  var size: CGFloat = 14
  var startsFocused = false
  let onSubmit: () -> Void

  @FocusState private var isFocused: Bool

  /// Muted by its own colour: without one it looks typed while the field isn't in use.
  private var placeholder: Text {
    Text(prompt).foregroundStyle(DesignTokens.Palette.sidebarSymbol)
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
    TextField(label, text: $text, prompt: placeholder, axis: .vertical)
      .labelsHidden()
      .textFieldStyle(.plain)
      .font(.system(size: size))
      .lineLimit(1...5)
      .focused($isFocused)
      .onSubmit(onSubmit)
      .padding(.horizontal, 10)
      .padding(.vertical, size > 13 ? 6 : 5)
      .background(DesignTokens.Palette.raisedFill, in: shape)
      .overlay(shape.strokeBorder(
        isFocused ? DesignTokens.Palette.sidebarSymbol : DesignTokens.Palette.outline, lineWidth: 1
      ))
      // A turn after it appears: until the field is in the window the focus can get lost.
      .task {
        guard startsFocused else { return }
        await Task.yield()
        isFocused = true
      }
      .accessibilityLabel(label)
  }
}
