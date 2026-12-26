import AppKit
import ApplicationServices

/// Turns on the Accessibility of an app that leaves out what is in its windows until assistive
/// software asks for it.
struct AppAccessibilitySwitch {
  /// Browsers built on Chromium. They only know the attribute that VoiceOver sets, which also
  /// makes them behave as if a screen reader were running and which window managers trip over.
  /// So it is used for these alone, and only while a session is open.
  static let browsers: Set<String> = [
    "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev",
    "com.google.Chrome.canary", "com.google.chrome.for.testing", "org.chromium.Chromium",
    "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev",
    "com.microsoft.edgemac.Canary", "com.brave.Browser", "com.brave.Browser.beta",
    "com.brave.Browser.nightly", "company.thebrowser.Browser", "com.vivaldi.Vivaldi",
    "com.vivaldi.Vivaldi.snapshot", "com.operasoftware.Opera", "com.operasoftware.OperaNext",
    "com.operasoftware.OperaDeveloper", "com.operasoftware.OperaGX"
  ]

  /// `AXManualAccessibility`, which Electron documents. It stays on until the app quits.
  var setManual: @Sendable () -> AXError
  /// `AXEnhancedUserInterface`; nil when the app does not say.
  var enhanced: @Sendable () -> Bool?
  var setEnhanced: @Sendable (Bool) -> AXError
  var isVoiceOverOn: @Sendable () -> Bool

  func turnOn(bundleID: String?) -> CommandExposure.Answer {
    if setManual() == .success { return .asked(undo: nil) }
    guard let bundleID, Self.browsers.contains(bundleID), let isOn = enhanced() else {
      return .unsupported
    }
    // Somebody else's: left alone, now and afterwards.
    guard !isOn else { return .asked(undo: nil) }
    let error = setEnhanced(true)
    // Chrome answers that this is not implemented and does it all the same, so what counts is
    // what it says afterwards. An app that did not answer in time can also have done it.
    guard error == .success || error == .cannotComplete || enhanced() == true else {
      return .unsupported
    }
    return .asked { [isVoiceOverOn, setEnhanced] in
      // VoiceOver was started meanwhile and needs it now.
      if !isVoiceOverOn() { _ = setEnhanced(false) }
    }
  }
}

extension AppAccessibilitySwitch {
  static func live(_ processIdentifier: pid_t) -> AppAccessibilitySwitch {
    let app = LiveContextAXElement(processIdentifier: processIdentifier)
    return AppAccessibilitySwitch(
      setManual: { app.set("AXManualAccessibility", to: true) },
      enhanced: { app.flag("AXEnhancedUserInterface") },
      setEnhanced: { app.set("AXEnhancedUserInterface", to: $0) },
      isVoiceOverOn: { NSWorkspace.shared.isVoiceOverEnabled }
    )
  }
}
