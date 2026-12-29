import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import WonderWhisper

/// The test host is the app itself, on a Mac someone may be using. It must not hear their keys,
/// record them or insert anything: a second copy that did pasted a second text.
@MainActor
struct LiveSystemIsolationTests {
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

  /// The same start and insertion the shortcuts lead to, on a complete view model.
  @Test func theTestHostCannotRecordOrInsert() async throws {
    let controller = try #require(DictationViewModel().controller)

    await controller.toggle(userPrompt: "")
    let reason = LiveSystemAccess.Refused().localizedDescription
    #expect(await controller.currentState() == .error("Recording start failed: \(reason)"))

    #expect(await controller.insertCommandDraft("The invented parcel is here.", target: nil) == .qaGuard)
  }

  @Test func theTestHostOpensNoMicrophone() {
    #expect(throws: LiveSystemAccess.Refused.self) { try AudioRecorder().startRecording() }
  }
}
