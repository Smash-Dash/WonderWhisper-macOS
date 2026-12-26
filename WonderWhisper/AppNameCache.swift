import AppKit

/// App names by bundle ID, resolved at most once each like `AppIconCache`: a view asks on every
/// render. An app that is not on this Mac keeps its bundle ID.
@MainActor
final class AppNameCache {
  static let shared = AppNameCache()

  private var names: [String: String] = [:]

  func name(forBundleID bundleID: String) -> String {
    if let name = names[bundleID] { return name }
    let name = Self.installedName(forBundleID: bundleID) ?? bundleID
    names[bundleID] = name
    return name
  }

  private static func installedName(forBundleID bundleID: String) -> String? {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
      return nil
    }
    let name = FileManager.default.displayName(atPath: url.path)
    return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
  }
}
