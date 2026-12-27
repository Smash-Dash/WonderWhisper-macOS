import Foundation

/// An app on this Mac, by the name people call it.
struct CommandInstalledApp: Equatable, Sendable {
  let name: String
  let bundleID: String

  /// The apps in the usual folders. Reads one small file of each, so never on the main thread.
  static func onThisMac() -> [CommandInstalledApp] {
    let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
    let folders = [
      "/Applications", "/System/Applications", "/System/Cryptexes/App/System/Applications"
    ].map { URL(fileURLWithPath: $0, isDirectory: true) } + [home]
    let found = folders.flatMap(contents).flatMap { url in
      // One folder down as well, such as Utilities.
      url.pathExtension == "app" ? [url] : url.hasDirectoryPath ? contents(of: url) : []
    }
    return found.filter { $0.pathExtension == "app" }.compactMap { url in
      guard let bundleID = Bundle(url: url)?.bundleIdentifier else { return nil }
      let name = FileManager.default.displayName(atPath: url.path)
      return CommandInstalledApp(
        name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name, bundleID: bundleID
      )
    }
  }

  private static func contents(of folder: URL) -> [URL] {
    (try? FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
    )) ?? []
  }
}
