import AppKit
import Combine
import SwiftUI

/// Puts the open Command session on screen, in one panel that is only ever shown or hidden.
@MainActor
final class CommandPanelController: CommandPanelPresenting {
  /// The most of the screen's height the panel takes.
  private static let heightShare: CGFloat = 0.6
  /// Where the panel's top is, as a share of the screen's height from its top.
  private static let topShare: CGFloat = 0.2

  private let commandMode: CommandModeController
  private let shortcut: () -> String
  private let level: AnyPublisher<Float, Never>
  /// Moves the panel in front. Tests keep theirs off every display.
  private let orderFront: (NSPanel) -> Void
  /// Gives the panel the keyboard. Tests never take it.
  private let makeKey: (NSPanel) -> Void
  /// Has VoiceOver say something.
  private let announce: @MainActor (String, NSPanel) -> Void
  let window = CommandPanelWindow()
  private let clicks: CommandAppClicks
  private var announced: CommandSession.State?
  private var shownSession: Int?
  private var cancellables: Set<AnyCancellable> = []

  init(
    commandMode: CommandModeController, shortcut: @escaping () -> String,
    level: AnyPublisher<Float, Never>, heard: AnyPublisher<String, Never>,
    orderFront: @escaping (NSPanel) -> Void = { $0.orderFrontRegardless() },
    makeKey: @escaping (NSPanel) -> Void = { $0.makeKey() },
    announce: @escaping @MainActor (String, NSPanel) -> Void = {
      CommandPanelController.announce($0, in: $1)
    },
    clicks: CommandAppClicks? = nil
  ) {
    self.commandMode = commandMode
    self.shortcut = shortcut
    self.level = level
    self.orderFront = orderFront
    self.makeKey = makeKey
    self.announce = announce
    self.clicks = clicks ?? CommandAppClicks()
    window.onAction = { [weak self] in self?.perform($0) }
    window.onListKey = { [weak self] in self?.listKey($0) == true }
    commandMode.panel = self
    heard.sink { [weak commandMode] in commandMode?.hear($0) }.store(in: &cancellables)
  }

  func show() {
    if shownSession != commandMode.sessionNumber {
      shownSession = commandMode.sessionNumber
      announced = nil
      let host = CommandPanelHostingView(rootView: CommandPanelRoot(
        commandMode: commandMode, shortcut: shortcut, level: level,
        maximumHeight: (screen?.visibleFrame.height ?? 900) * Self.heightShare,
        icon: commandMode.target.flatMap {
          NSRunningApplication(processIdentifier: $0.processIdentifier)?.icon
            ?? $0.bundleID.flatMap(AppIconCache.shared.icon)
        },
        onAction: { [weak self] in self?.perform($0) },
        onUnlock: { [weak commandMode] in commandMode?.unlock($0) },
        onRemoveReference: { [weak commandMode] in commandMode?.removeReference($0) },
        onOpenSource: { [weak commandMode] in commandMode?.openSource($0) },
        onOpenRecent: { [weak commandMode] id in Task { await commandMode?.openRecent(id) } },
        onHeight: { [weak self] in self?.fit(height: $0) },
        onState: { [weak self] in self?.stateChanged($0) },
        onLookup: { [weak self] in self?.lookupChanged($0) },
        onMemory: { [weak self] in self?.memoryChanged($0) },
        onSelection: { [weak self] in self?.selectionChanged() }
      ))
      host.sizingOptions = []
      window.contentView = host
      // An earlier session takes the place of the one it was opened from.
      if !commandMode.isFromEarlier { position() }
      host.layoutSubtreeIfNeeded()
    }
    if !window.isVisible { orderFront(window) }
    if let state = commandMode.session?.state { stateChanged(state) }
  }

  func takeKeyboard() {
    guard window.isVisible else { return }
    makeKey(window)
    focusText()
  }

  func releaseKeyboard() {
    // Return as well: what needs the keyboard, such as a dictation, goes to the app in front.
    clicks.release()
    guard window.isKeyWindow else { return }
    // Only a window that leaves the screen gives the keyboard back to the app behind it.
    window.orderOut(nil)
    orderFront(window)
  }

  func hide() {
    clicks.stop()
    window.orderOut(nil)
  }

  private func perform(_ action: CommandPanelAction) {
    switch action {
    case .paste: commandMode.paste()
    case .escape: commandMode.escape()
    case .undo: step(commandMode.undo)
    case .redo: step(commandMode.redo)
    case .copy: commandMode.copy()
    case .retry: commandMode.retry()
    case .flipReading: commandMode.flipReading()
    case .recent: commandMode.toggleRecent()
    case .memories: commandMode.memory?.toggleList()
    case .stopMemories: commandMode.stopMemories()
    case .undoMemory: commandMode.memory?.undo()
    }
  }

  /// Every plain key goes to the list while it is open, so that nothing is typed under it.
  private func listKey(_ key: CommandPanelListKey?) -> Bool {
    let recent = commandMode.recent
    guard recent.isOpen else { return false }
    switch key {
    case .previous: recent.move(by: -1)
    case .next: recent.move(by: 1)
    case .first: recent.select(0)
    case .last: recent.select((recent.rows?.count ?? 0) - 1)
    case .open: if let id = recent.selected?.id { Task { await commandMode.openRecent(id) } }
    case .close: recent.close()
    case nil: break
    }
    return true
  }

  private func memoryChanged(_ notice: CommandMemoryUse.Notice?) {
    if let notice { announce(CommandPanelCopy.memory(notice), window) }
  }

  /// Says the row the keys are on.
  private func selectionChanged() {
    let recent = commandMode.recent
    guard recent.isOpen, let rows = recent.rows else { return }
    guard let row = recent.selected else {
      return announce(CommandPanelCopy.noRecent, window)
    }
    announce(
      "\(CommandRecentList.label(row)), \(recent.selection + 1) of \(rows.count)", window
    )
  }

  /// Shows another draft and says which one it is.
  private func step(_ show: () -> Void) {
    let before = commandMode.session?.currentVersion?.id
    show()
    guard let session = commandMode.session, session.currentVersion?.id != before,
          let badge = CommandPanelContent.badge(for: session) else { return }
    announce(badge, window)
  }

  static func announce(_ message: String, in window: NSPanel) {
    NSAccessibility.post(
      element: window, notification: .announcementRequested,
      userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue]
    )
  }

  // MARK: - Following the session

  private func stateChanged(_ state: CommandSession.State) {
    if state == .ready { focusText() }
    if window.isVisible, commandMode.session?.asksForPlace == true {
      watchClicks()
    } else {
      clicks.stop()
    }
    guard state != announced else { return }
    announced = state
    let message: String
    switch state {
    case .ready where commandMode.session?.isLookingUp == true: message = CommandPanelCopy.lookingUp
    case .ready: message = "Draft ready"
    case .failed(.writing): message = CommandPanelCopy.writerFailed
    case .failed(.busy): message = CommandPanelCopy.writerBusy
    case .failed(.lock(let phrases)): message = CommandPanelCopy.keptWordsWouldChange(phrases)
    case .failed(.outsideScope): message = CommandPanelCopy.restWouldChange
    case .failed(.noSpeech): message = CommandPanelCopy.noSpeech
    case .failed(.transcription(let isInHistory)):
      message = CommandPanelCopy.transcriptionFailed(isInHistory: isInHistory)
    default: return
    }
    announce(message, window)
  }

  /// Says how the search ended, unless another draft is on screen: that one has not changed.
  private func lookupChanged(_ lookup: CommandLookup.State?) {
    guard let session = commandMode.session, session.state == .ready else { return }
    switch lookup {
    case .found where session.currentVersion?.isFilled == true: announce("Draft ready", window)
    case .notFound where session.unfilledLookup == .notFound:
      announce(CommandPanelCopy.lookupNotFound, window)
    case .failed where session.unfilledLookup == .failed:
      announce(CommandPanelCopy.lookupFailed, window)
    case .searching where session.isLookingUp: announce(CommandPanelCopy.lookingUp, window)
    default: break
    }
  }

  private func focusText() {
    guard window.isKeyWindow, let host = window.contentView,
          let text = Self.textView(in: host), window.firstResponder !== text else { return }
    window.makeFirstResponder(text)
  }

  private static func textView(in view: NSView) -> CommandDraftTextView? {
    if let text = view as? CommandDraftTextView { return text }
    for subview in view.subviews {
      if let text = textView(in: subview) { return text }
    }
    return nil
  }

  /// While the panel asks for a place, a click into another app is the answer, and Return pastes
  /// there. The keyboard stays with that app, before and after.
  private func watchClicks() {
    clicks.start { [weak self] in
      guard let self else { return }
      // Return belongs to an input method while it is composing a word in the draft. One that was
      // left there does not count.
      if window.isKeyWindow, window.isComposing {
        clicks.release()
      } else if commandMode.recent.isOpen {
        // The draft is under the list. The next Return pastes it, once it can be seen.
        commandMode.recent.close()
      } else {
        perform(.paste)
      }
    }
  }

  // MARK: - Place on screen

  /// The screen of the window being worked in.
  private var screen: NSScreen? {
    guard let bounds = commandMode.target?.window?.bounds,
          let main = NSScreen.screens.first else { return NSScreen.main }
    // The window server counts from the top of the first screen, AppKit from its bottom.
    let centre = NSPoint(x: bounds.midX, y: main.frame.maxY - bounds.midY)
    return NSScreen.screens.first { $0.frame.contains(centre) } ?? NSScreen.main
  }

  private func position() {
    guard let visible = screen?.visibleFrame else { return }
    window.setFrameTopLeftPoint(NSPoint(
      x: (visible.midX - window.frame.width / 2).rounded(),
      y: (visible.maxY - visible.height * Self.topShare).rounded()
    ))
  }

  /// Grows and shrinks downwards; the header stays where it is.
  private func fit(height: CGFloat) {
    guard height > 0, abs(window.frame.height - height) > 0.5 else { return }
    let top = window.frame.maxY
    window.setFrame(
      NSRect(x: window.frame.minX, y: top - height, width: CommandPanelView.width, height: height),
      display: true
    )
    window.invalidateShadow()
  }
}

/// Lets the first click on a control count while another app is active.
final class CommandPanelHostingView: NSHostingView<CommandPanelRoot> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Follows the session and redraws the panel.
struct CommandPanelRoot: View {
  let commandMode: CommandModeController
  let shortcut: () -> String
  let level: AnyPublisher<Float, Never>
  let maximumHeight: CGFloat
  let icon: NSImage?
  let onAction: (CommandPanelAction) -> Void
  let onUnlock: (String) -> Void
  let onRemoveReference: (CommandReference.Kind) -> Void
  let onOpenSource: (CommandSource) -> Void
  let onOpenRecent: (UUID) -> Void
  let onHeight: (CGFloat) -> Void
  let onState: (CommandSession.State) -> Void
  let onLookup: (CommandLookup.State?) -> Void
  let onMemory: (CommandMemoryUse.Notice?) -> Void
  let onSelection: () -> Void

  private func content(of session: CommandSession) -> CommandPanelContent {
    var content = CommandPanelContent(
      session: session, liveText: commandMode.liveText, shortcut: shortcut(),
      offersLookup: commandMode.offersLookup, canSearch: commandMode.canSearch
    )
    content.add(
      memory: commandMode.memory, of: session,
      canShowRecent: commandMode.recent.isAvailable ? commandMode.canShowRecent : nil
    )
    return content
  }

  var body: some View {
    VStack(spacing: 0) {
      if let session = commandMode.session {
        CommandPanelView(
          content: content(of: session),
          recent: commandMode.recent,
          icon: icon,
          appName: commandMode.target?.appName ?? "",
          windowTitle: commandMode.windowTitle,
          maximumHeight: maximumHeight,
          level: level,
          onAction: onAction,
          onEdit: { commandMode.edit($0, pasting: $1) },
          onUnlock: onUnlock,
          onRemoveReference: onRemoveReference,
          onOpenSource: onOpenSource,
          onOpenRecent: onOpenRecent
        )
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
        .onChange(of: session.state, initial: true) { _, state in onState(state) }
        .onChange(of: session.asksForPlace) { onState(session.state) }
        .onChange(of: session.lookup?.state) { _, lookup in onLookup(lookup) }
        .onChange(of: commandMode.memory?.notice) { _, notice in onMemory(notice) }
        .onChange(of: commandMode.recent.selection) { onSelection() }
        .onChange(of: commandMode.recent.rows == nil) { onSelection() }
      }
      Spacer(minLength: 0)
    }
    .ignoresSafeArea()
  }
}

extension HotkeyManager.Selection {
  /// The key as it is drawn on a keycap.
  var keycap: String {
    switch self {
    case .fnGlobe: return "Fn"
    case .leftCommand: return "Left ⌘"
    case .leftOption: return "Left ⌥"
    case .control: return "⌃"
    case .rightCommand: return "Right ⌘"
    case .rightOption: return "Right ⌥"
    case .commandRightShift: return "⌘ Right ⇧"
    case .optionRightShift: return "⌥ Right ⇧"
    case .backslash: return "\\"
    case .f5: return "F5"
    }
  }
}
