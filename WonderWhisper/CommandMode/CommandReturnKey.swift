import Carbon.HIToolbox
import Foundation

/// Return and Enter without modifiers, claimed from every app for a moment. Registered as a
/// system shortcut, so no other key can be caught, held or delayed by it.
@MainActor
final class CommandReturnKey {
  nonisolated private static let signature = OSType(0x5757_5254)  // 'WWRT'
  /// The handlers of the shortcuts look at the number only.
  private static let firstID: UInt32 = 0x5254_0000

  private let onPress: @MainActor () -> Void
  private var keys: [EventHotKeyRef] = []
  private var handler: EventHandlerRef?

  /// Claims the key until the returned closure is called.
  static func claim(_ onPress: @escaping @MainActor () -> Void) -> () -> Void {
    guard !AppConfig.runsHeadless else { return {} }
    let key = CommandReturnKey(onPress)
    key.register()
    return { key.unregister() }
  }

  private init(_ onPress: @escaping @MainActor () -> Void) { self.onPress = onPress }

  private func register() {
    var pressed = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)
    )
    // The handler added last is asked first. What is not this key goes on to the others.
    let callback: EventHandlerUPP = { _, event, info in
      guard let info, CommandReturnKey.isOurs(event) else { return OSStatus(eventNotHandledErr) }
      let key = Unmanaged<CommandReturnKey>.fromOpaque(info).takeUnretainedValue()
      // Unregistering while its own handler runs would free what is in use.
      DispatchQueue.main.async { key.onPress() }
      return noErr
    }
    InstallEventHandler(
      GetApplicationEventTarget(), callback, 1, &pressed,
      Unmanaged.passUnretained(self).toOpaque(), &handler
    )
    for (id, code) in [kVK_Return, kVK_ANSI_KeypadEnter].enumerated() {
      var key: EventHotKeyRef?
      let status = RegisterEventHotKey(
        UInt32(code), 0, EventHotKeyID(signature: Self.signature, id: Self.firstID + UInt32(id)),
        GetApplicationEventTarget(), 0, &key
      )
      if let key { keys.append(key) }
      if status != noErr { AppLog.hotkeys.error("Command panel: Return not claimed: \(status)") }
    }
  }

  private func unregister() {
    keys.forEach { UnregisterEventHotKey($0) }
    keys = []
    if let handler { RemoveEventHandler(handler) }
    handler = nil
  }

  nonisolated private static func isOurs(_ event: EventRef?) -> Bool {
    var id = EventHotKeyID()
    let status = GetEventParameter(
      event, UInt32(kEventParamDirectObject), UInt32(typeEventHotKeyID), nil,
      MemoryLayout<EventHotKeyID>.size, nil, &id
    )
    return status == noErr && id.signature == signature
  }
}
