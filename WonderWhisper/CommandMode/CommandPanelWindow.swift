import AppKit
import Carbon.HIToolbox

/// The panel's window. It takes the keyboard without activating WonderWhisper, so the app behind
/// it stays the active one, and it handles the session's keys before the text in it does.
final class CommandPanelWindow: NSPanel {
  var onAction: ((CommandPanelAction) -> Void)?
  /// Off only in tests: a click would otherwise take the keyboard from whoever uses that Mac.
  var takesKeyboard = true

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: CommandPanelView.width, height: 120),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
    )
    title = "Command Mode"
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    level = .floating
    // Follows Spaces and shows over full screen apps.
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    hidesOnDeactivate = false
    isMovableByWindowBackground = true
    isReleasedWhenClosed = false
    animationBehavior = .none
  }

  /// An input method is composing a word in the draft. Return and Escape belong to it then.
  var isComposing: Bool { (firstResponder as? NSTextView)?.hasMarkedText() == true }

  override var canBecomeKey: Bool { takesKeyboard }
  override var canBecomeMain: Bool { false }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, handle(event) { return }
    super.sendEvent(event)
  }

  /// Command keys come here before the main menu sees them.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    handle(event) || super.performKeyEquivalent(with: event)
  }

  private func handle(_ event: NSEvent) -> Bool {
    let textView = firstResponder as? NSTextView
    guard !isComposing, let press = CommandPanelKeyPress(event) else { return false }
    switch press {
    // A held Return can be left over from the app the panel took the keyboard from.
    case .action(.paste) where event.isARepeat: break
    case .action(.copy):
      if let textView, textView.selectedRange().length > 0 {
        textView.copy(nil)
      } else {
        onAction?(.copy)
      }
    case .action(let action): onAction?(action)
    case .newline: textView?.insertNewline(nil)
    case .selectAll: textView?.selectAll(nil)
    case .cut: textView?.cut(nil)
    case .paste: textView?.pasteAsPlainText(nil)
    }
    return true
  }
}

/// A key press that the panel handles itself.
enum CommandPanelKeyPress: Equatable {
  case action(CommandPanelAction)
  case newline
  // The Edit menu belongs to the active app, so the draft's own editing keys are handled here.
  case selectAll
  case cut
  case paste

  init?(_ event: NSEvent) {
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    switch (Int(event.keyCode), modifiers) {
    case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []): self = .action(.paste)
    case (kVK_Return, [.shift]), (kVK_Return, [.option]): self = .newline
    case (kVK_Escape, []): self = .action(.escape)
    case (kVK_Tab, []): self = .action(.flipReading)
    default:
      // By letter, so that every keyboard layout works.
      switch (event.charactersIgnoringModifiers?.lowercased(), modifiers) {
      case ("z", [.command]), ("[", [.command]): self = .action(.undo)
      case ("z", [.command, .shift]), ("]", [.command]): self = .action(.redo)
      case ("c", [.command]): self = .action(.copy)
      case ("r", [.command]): self = .action(.retry)
      case ("a", [.command]): self = .selectAll
      case ("x", [.command]): self = .cut
      case ("v", [.command]): self = .paste
      default: return nil
      }
    }
  }
}
