import Foundation
import Carbon.HIToolbox

/// Return and Enter without modifiers, claimed from every app for a while. Registered as a system
/// shortcut, so no other key can be caught, held or delayed by it.
@MainActor
final class CommandReturnKey {
  /// What is asked of the system. Tests script it, so that no key is ever claimed there.
  struct System {
    var install: (_ key: UnsafeMutableRawPointer) -> EventHandlerRef?
    var remove: (EventHandlerRef) -> Void
    var register: (_ code: Int, _ id: UInt32) -> EventHotKeyRef?
    var unregister: (EventHotKeyRef) -> Void
  }

  nonisolated fileprivate static let signature = OSType(0x5757_5254)  // 'WWRT'
  /// The handlers of the shortcuts look at the number only.
  private static let firstID: UInt32 = 0x5254_0000

  private let system: System
  private let onPress: @MainActor () -> Void
  private var keys: [EventHotKeyRef] = []
  private var handler: EventHandlerRef?

  /// `onPress` runs while the system handles the key, so it must not give the keys back itself:
  /// that would free what is in use.
  ///
  /// Claims the keys until the returned closure is called or let go. Nil when it is not possible;
  /// they then stay with the app.
  static func claim(_ onPress: @escaping @MainActor () -> Void) -> (() -> Void)? {
    LiveSystemAccess.isAllowed ? claim(from: .live, onPress) : nil
  }

  static func claim(
    from system: System, _ onPress: @escaping @MainActor () -> Void
  ) -> (() -> Void)? {
    let key = CommandReturnKey(system, onPress)
    return key.register() ? { key.unregister() } : nil
  }

  private init(_ system: System, _ onPress: @escaping @MainActor () -> Void) {
    self.system = system
    self.onPress = onPress
  }

  /// The handler knows this object by its address, so it never outlives it.
  deinit {
    keys.forEach(system.unregister)
    handler.map(system.remove)
  }

  private func register() -> Bool {
    // Without a handler the keys would be dead in every app.
    handler = system.install(Unmanaged.passUnretained(self).toOpaque())
    guard handler != nil else { return false }
    keys = [kVK_Return, kVK_ANSI_KeypadEnter].enumerated().compactMap { id, code in
      system.register(code, Self.firstID + UInt32(id))
    }
    return !keys.isEmpty
  }

  private func unregister() {
    keys.forEach(system.unregister)
    keys = []
    handler.map(system.remove)
    handler = nil
  }

  nonisolated fileprivate static func handle(
    _ event: EventRef?, _ info: UnsafeMutableRawPointer?
  ) -> OSStatus {
    guard let info, isOurs(event) else { return OSStatus(eventNotHandledErr) }
    let key = Unmanaged<CommandReturnKey>.fromOpaque(info).takeUnretainedValue()
    // At once: a key typed right after it is seen before anything that is queued here.
    MainActor.assumeIsolated { key.onPress() }
    return noErr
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

extension CommandReturnKey.System {
  fileprivate static let live = Self(
    install: { key in
      var pressed = EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)
      )
      var handler: EventHandlerRef?
      // The handler added last is asked first. What is not this key goes on to the others.
      let status = InstallEventHandler(
        GetApplicationEventTarget(), { CommandReturnKey.handle($1, $2) }, 1, &pressed, key,
        &handler
      )
      if status != noErr { AppLog.hotkeys.error("Command panel: no handler for Return: \(status)") }
      return status == noErr ? handler : nil
    },
    remove: { RemoveEventHandler($0) },
    register: { code, id in
      var key: EventHotKeyRef?
      let status = RegisterEventHotKey(
        UInt32(code), 0, EventHotKeyID(signature: CommandReturnKey.signature, id: id),
        GetApplicationEventTarget(), 0, &key
      )
      if status != noErr { AppLog.hotkeys.error("Command panel: Return not claimed: \(status)") }
      return status == noErr ? key : nil
    },
    unregister: { UnregisterEventHotKey($0) }
  )
}
