import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The settings of Command Mode for what it may look up and which apps it must not read.
struct CommandContextSettings: View {
  static let lookupID = "command.settings.lookup"
  static let addID = "command.settings.excludedApps.add"
  static func removeID(_ bundleID: String) -> String {
    "command.settings.excludedApps.remove.\(bundleID)"
  }

  @Binding var preferences: CommandContextPreferences
  /// Asks for an app and gives its bundle ID; nil when the user changed their mind.
  var chooseApp: () -> String? = Self.chooseApp

  var body: some View {
    Section {
      SettingsToggleRow(
        CommandPanelCopy.lookupSetting, subtitle: CommandPanelCopy.lookupSettingDetail,
        info: CommandPanelCopy.lookupSettingInfo, isOn: $preferences.looksUpFacts
      )
      .hitTestAnchor(Self.lookupID)
    }
    Section {
      SettingsRow(
        CommandPanelCopy.excludedApps, subtitle: CommandPanelCopy.excludedAppsDetail
      ) {
        Button(CommandPanelCopy.addApp) {
          if let bundleID = chooseApp() { preferences.exclude(bundleID) }
        }
        .hitTestAnchor(Self.addID)
      }
      ForEach(preferences.excludedApps, id: \.self) { bundleID in
        let name = Self.name(of: bundleID)
        LabeledContent {
          Button { preferences.include(bundleID) } label: { Image(systemName: "minus.circle") }
            .buttonStyle(.borderless)
            .help(CommandPanelCopy.includeApp(name))
            .accessibilityLabel(CommandPanelCopy.includeApp(name))
            .hitTestAnchor(Self.removeID(bundleID))
        } label: {
          Text(name)
        }
      }
    }
  }

  /// The app's name on this Mac. The list can hold apps that only another Mac has.
  static func name(of bundleID: String) -> String {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
      return bundleID
    }
    let name = FileManager.default.displayName(atPath: url.path)
    return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
  }

  private static func chooseApp() -> String? {
    let panel = NSOpenPanel()
    panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
    panel.allowedContentTypes = [.application]
    panel.allowsMultipleSelection = false
    panel.prompt = CommandPanelCopy.excludeApp
    guard panel.runModal() == .OK else { return nil }
    return panel.url.flatMap { Bundle(url: $0)?.bundleIdentifier }
  }
}
