import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import WonderWhisper

/// The test host is the app itself, on a Mac someone may be using. It must neither see their keys
/// nor send any: a second copy that hears the dictation shortcut would paste a second text.
@MainActor
struct GlobalInputIsolationTests {
  @Test func theTestHostRegistersNoPromptShortcut() {
    let manager = PromptHotkeyManager()
    manager.register(
      shortcut: HotkeyManager.Shortcut(keyCode: UInt32(kVK_F19), modifiers: UInt32(controlKey)),
      for: UUID()
    )
    #expect(!manager.hasRegisteredShortcuts)
  }

  @Test func theTestHostRegistersNoPasteLastShortcut() {
    let manager = HotkeyManager()
    manager.pasteShortcut = HotkeyManager.Shortcut(
      keyCode: UInt32(kVK_F19), modifiers: UInt32(optionKey)
    )
    #expect(!manager.isPasteShortcutRegistered)
  }

  /// Covers the view model the host builds at launch as well as this one.
  @Test func theTestHostHasNoEventTap() throws {
    let vm = DictationViewModel()
    let manager = PromptHotkeyManager()
    manager.register(selection: .fnGlobe, for: UUID())

    var count: UInt32 = 0
    #expect(CGGetEventTapList(0, nil, &count) == .success)
    var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count) + 8)
    #expect(CGGetEventTapList(UInt32(taps.count), &taps, &count) == .success)
    #expect(!taps.prefix(Int(count)).contains { $0.tappingProcess == getpid() })
    withExtendedLifetime((vm, manager)) {}
  }
}
