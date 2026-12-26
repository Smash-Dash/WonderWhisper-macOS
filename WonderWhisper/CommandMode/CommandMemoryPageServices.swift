import AppKit
import UniformTypeIdentifiers

/// What the Memory page reads from and asks of the Mac. Tests replace all of it, so a click there
/// opens no panel and no Finder window.
@MainActor
struct CommandMemoryPageServices {
  var now: () -> Date = { Date() }
  var calendar: () -> Calendar = { .current }
  var appName: (String) -> String = { AppNameCache.shared.name(forBundleID: $0) }
  /// Bundle IDs of the open apps, offered beside the apps that already have memories.
  var openApps: () -> [String] = {
    NSWorkspace.shared.runningApplications
      .filter { $0.activationPolicy == .regular && $0 != .current }
      .compactMap(\.bundleIdentifier)
  }
  /// Asks where to save the text and writes it. False when the person cancels.
  var export: (String) async throws -> Bool = CommandMemoryPageServices.saveMarkdown
  /// Shows the damaged file that was set aside.
  var showSetAside: () -> Void = CommandMemoryPageServices.revealSetAside

  static let exportName = "Command Mode memory.md"

  private static func saveMarkdown(_ text: String) async throws -> Bool {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = exportName
    if let type = UTType(filenameExtension: "md") { panel.allowedContentTypes = [type] }
    let response: NSApplication.ModalResponse
    if let window = NSApp.keyWindow {
      response = await panel.beginSheetModal(for: window)
    } else {
      response = await panel.begin()
    }
    guard response == .OK, let url = panel.url else { return false }
    try Data(text.utf8).write(to: url, options: .atomic)
    return true
  }

  private static func revealSetAside() {
    let folder = AppStoragePaths.appSupportRoot().appendingPathComponent("CommandMemory")
    let files = (try? FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil
    )) ?? []
    let damaged = files.filter { $0.lastPathComponent.hasPrefix("unreadable-") }
    NSWorkspace.shared.activateFileViewerSelecting(damaged.isEmpty ? [folder] : damaged)
  }
}
