import AppKit

/// A window that draws its controls as an active one does (a switch that is on is blue, not grey)
/// although it never becomes key and the app never activates. For captures only.
final class ActiveLookWindow: NSWindow {
  override var isKeyWindow: Bool { true }
  override var isMainWindow: Bool { true }

  /// What AppKit itself asks before it draws a control. Not in the public headers.
  @objc(hasKeyAppearance) var looksKey: Bool { true }
  @objc(hasMainAppearance) var looksMain: Bool { true }
  @objc(_hasActiveAppearance) var looksActive: Bool { true }
}
