import AppKit
import ApplicationServices

/// Clicks a menu item in an app's menu bar through Accessibility.
enum FrontmostAppMenu {
  /// The Edit menu's title in an app running in English. Other languages fall back to the
  /// whole menu bar.
  static let editMenuTitle = "Edit"

  /// Finds the first menu item (depth-first) of `processIdentifier`'s menu bar for which
  /// `isMatch` returns true, and returns what presses it. Walking the menus takes a while, so
  /// the caller decides after it whether the press is still wanted. `isMatch` runs only for
  /// elements whose role is a menu item and reads whatever attributes it needs.
  static func findPress(
    in processIdentifier: pid_t, where isMatch: (AXUIElement) -> Bool
  ) -> (() -> Bool)? {
    guard LiveSystemAccess.isAllowed, let menubar = menuBar(of: processIdentifier),
          let item = findItem(in: menubar, where: isMatch) else { return nil }
    return { AXUIElementPerformAction(item, kAXPressAction as CFString) == .success }
  }

  /// Presses a matching item, looking in the Edit menu first, which is where Paste lives. That
  /// skips walking the Apple, app and File menus (and their submenus) on the way, the bulk of
  /// the search. The menu bar is read fresh on every call, so no element is ever kept across
  /// a focus change. When there is no menu titled Edit, or it holds no match, the whole menu
  /// bar is searched as before.
  /// `processIdentifier` names the app whose menu bar is used; nil means the frontmost app.
  static func pressEditMenuItem(
    in processIdentifier: pid_t? = nil, where isMatch: (AXUIElement) -> Bool
  ) -> PasteAttempt {
    guard LiveSystemAccess.isAllowed else { return .notSent }
    let owner = menuBarOwner(
      target: processIdentifier,
      frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier
    )
    guard let owner, let menubar = menuBar(of: owner) else { return .notSent }
    let menus = children(of: menubar)
    let item: AXUIElement?
    if let index = editMenuIndex(inTitles: menus.map { title(of: $0) }),
       let found = findItem(in: menus[index], where: isMatch) {
      item = found
    } else {
      item = findItem(in: menubar, where: isMatch)
    }
    guard let item else { return .notSent }
    let error = AXUIElementPerformAction(item, kAXPressAction as CFString)
    guard error != .success else { return .sent }
    let attempt = error == .failure && isDisabled(item) ? .notSent : PasteAttempt(error)
    AppLog.insertion.error(
      "Menu item press failed error=\(error.rawValue, privacy: .public) attempt=\(String(describing: attempt), privacy: .public)"
    )
    return attempt
  }

  /// Which top-level menu is Edit, given the menu bar's titles in order.
  static func editMenuIndex(inTitles titles: [String?]) -> Int? {
    titles.firstIndex { $0 == editMenuTitle }
  }

  /// The process whose menu bar a press goes to: an explicit target, never the app that
  /// happens to be in front instead; otherwise the frontmost app.
  static func menuBarOwner(target: pid_t?, frontmost: pid_t?) -> pid_t? {
    target ?? frontmost
  }

  private static func menuBar(of processIdentifier: pid_t) -> AXUIElement? {
    let appAX = AXUIElementCreateApplication(processIdentifier)
    AXUIElementSetMessagingTimeout(appAX, 0.25)
    var menubarObj: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appAX, kAXMenuBarAttribute as CFString, &menubarObj) == .success,
          let menubarCF = menubarObj else { return nil }
    guard CFGetTypeID(menubarCF) == AXUIElementGetTypeID() else { return nil }
    return (menubarCF as! AXUIElement)
  }

  private static func children(of element: AXUIElement) -> [AXUIElement] {
    AXUIElementSetMessagingTimeout(element, 0.25)
    var childrenObj: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenObj) == .success
    else { return [] }
    return childrenObj as? [AXUIElement] ?? []
  }

  /// A disabled item does nothing when it is pressed.
  private static func isDisabled(_ item: AXUIElement) -> Bool {
    var enabled: CFTypeRef?
    guard AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabled) == .success
    else { return false }
    return (enabled as? Bool) == false
  }

  private static func title(of element: AXUIElement) -> String? {
    var titleObj: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleObj) == .success
    else { return nil }
    return titleObj as? String
  }

  private static func findItem(
    in element: AXUIElement,
    depth: Int = 0,
    where isMatch: (AXUIElement) -> Bool
  ) -> AXUIElement? {
    if depth > 6 { return nil } // avoid runaway recursion
    for child in children(of: element) {
      var roleObj: CFTypeRef?
      _ = AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleObj)
      let role = roleObj as? String ?? ""
      if role == (kAXMenuItemRole as String), isMatch(child) { return child }
      if let found = findItem(in: child, depth: depth + 1, where: isMatch) { return found }
    }
    return nil
  }
}
