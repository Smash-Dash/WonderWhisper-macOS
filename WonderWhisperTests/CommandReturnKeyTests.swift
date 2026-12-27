import Carbon.HIToolbox
import Foundation
import Testing
@testable import WonderWhisper

/// The claim on Return, with the system scripted: no key is claimed on this Mac.
@MainActor
struct CommandReturnKeyTests {
  @MainActor
  private final class Registry {
    var canInstall = true
    var refused: Set<Int> = []
    var handlers: Set<OpaquePointer> = []
    var keys: [OpaquePointer: Int] = [:]
    private var count = 0

    var isEmpty: Bool { handlers.isEmpty && keys.isEmpty }

    private func next() -> OpaquePointer? {
      count += 1
      return OpaquePointer(bitPattern: count * 16)
    }

    var system: CommandReturnKey.System {
      CommandReturnKey.System(
        install: { [unowned self] _ in
          guard canInstall, let handler = next() else { return nil }
          handlers.insert(handler)
          return handler
        },
        remove: { [unowned self] in handlers.remove($0) },
        register: { [unowned self] code, _ in
          guard !refused.contains(code), let key = next() else { return nil }
          keys[key] = code
          return key
        },
        unregister: { [unowned self] in keys[$0] = nil }
      )
    }
  }

  @Test func bothKeysAreClaimedAndGivenBackOnce() {
    let registry = Registry()
    let release = CommandReturnKey.claim(from: registry.system) {}
    #expect(registry.handlers.count == 1)
    #expect(Set(registry.keys.values) == [kVK_Return, kVK_ANSI_KeypadEnter])
    release?()
    #expect(release != nil && registry.isEmpty)
    release?()
    #expect(registry.isEmpty)
  }

  /// The handler holds the address of the claim, so it must not outlive it.
  @Test func aClaimThatIsLetGoLeavesNothingBehind() {
    let registry = Registry()
    var release = CommandReturnKey.claim(from: registry.system) {}
    #expect(release != nil && !registry.isEmpty)
    release = nil
    #expect(registry.isEmpty)
  }

  @Test func withoutAHandlerNoKeyIsClaimed() {
    let registry = Registry()
    registry.canInstall = false
    #expect(CommandReturnKey.claim(from: registry.system) {} == nil)
    #expect(registry.isEmpty)
  }

  @Test func oneKeyIsEnoughAndNoneIsNoClaim() {
    let registry = Registry()
    registry.refused = [kVK_ANSI_KeypadEnter]
    let release = CommandReturnKey.claim(from: registry.system) {}
    #expect(Array(registry.keys.values) == [kVK_Return])
    release?()
    registry.refused.insert(kVK_Return)
    #expect(CommandReturnKey.claim(from: registry.system) {} == nil)
    #expect(registry.isEmpty)
  }
}
