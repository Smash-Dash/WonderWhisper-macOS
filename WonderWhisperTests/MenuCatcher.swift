import AppKit
import Foundation

/// Takes every menu this process asks AppKit to show and shows none of them. All of AppKit's
/// "pop up" methods are replaced for the life of the test process, not only the one SwiftUI uses
/// today, so neither a late menu nor another macOS version can put one on a display.
@MainActor
enum MenuCatcher {
  private static var handler: ((NSMenu) -> Void)?

  private static var isBusy = false
  private static var waiting: [CheckedContinuation<Void, Never>] = []

  /// Hands `use` the menu that `click` makes AppKit show, at the point where AppKit would have
  /// tracked the mouse in it. Nil when there was none after 3 seconds. Suites run in parallel, so
  /// one click at a time has the catcher; otherwise a suite could get the menu of another.
  static func menu<T>(
    after click: () async -> Void, _ use: @escaping (NSMenu) throws -> T
  ) async throws -> T? {
    if isBusy {
      await withCheckedContinuation { waiting.append($0) }
    } else {
      isBusy = true
    }
    defer {
      handler = nil
      if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() }
    }
    _ = installed
    var result: Result<T, Error>?
    handler = { menu in result = Result { try use(menu) } }
    await click()
    for _ in 0..<60 where result == nil { try await Task.sleep(for: .milliseconds(50)) }
    return try result?.get()
  }

  private static func caught(_ menu: NSMenu?) {
    guard let menu, let handler else { return }
    self.handler = nil
    handler(menu)
  }

  private static let installed: Bool = {
    for name in ["NSMenu", "NSCocoaMenuImpl", "NSContextMenuImpl"] {
      guard let type: AnyClass = NSClassFromString(name) else { continue }
      for target in [type, object_getClass(type)].compactMap({ $0 }) { replacePopUps(of: target) }
    }
    return true
  }()

  private static func replacePopUps(of type: AnyClass) {
    var count: UInt32 = 0
    guard let methods = class_copyMethodList(type, &count) else { return }
    defer { free(methods) }
    for index in 0..<Int(count) {
      let selector = NSStringFromSelector(method_getName(methods[index]))
      guard selector.contains(":"),
            ["popUp", "_popUp", "presentPopup"].contains(where: selector.hasPrefix)
      else { continue }
      // The menu is the receiver, or the first argument; every one of these takes an object
      // first among its non-floating-point arguments. 0 reads as "nothing chosen".
      let show: @convention(block) (AnyObject, AnyObject?) -> Int = { receiver, argument in
        MainActor.assumeIsolated { caught(receiver as? NSMenu ?? argument as? NSMenu) }
        return 0
      }
      method_setImplementation(methods[index], imp_implementationWithBlock(show))
    }
  }
}

/// Takes every popover this process asks AppKit to show and shows none of them, like
/// `MenuCatcher`: AppKit moves a popover of a window that is off every display back onto one.
@MainActor
enum PopoverCatcher {
  private(set) static var count = 0

  static func install() { _ = installed }

  private static let installed: Bool = {
    var count: UInt32 = 0
    guard let methods = class_copyMethodList(NSPopover.self, &count) else { return false }
    defer { free(methods) }
    for index in 0..<Int(count) {
      let selector = NSStringFromSelector(method_getName(methods[index]))
      guard selector.hasPrefix("showRelativeTo") else { continue }
      let show: @convention(block) (AnyObject) -> Void = { _ in
        MainActor.assumeIsolated { PopoverCatcher.count += 1 }
      }
      method_setImplementation(methods[index], imp_implementationWithBlock(show))
    }
    return true
  }()
}
