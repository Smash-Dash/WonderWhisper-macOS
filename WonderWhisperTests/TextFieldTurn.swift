import Testing

/// Gives tests that focus a SwiftUI text field one turn at a time, across suites. SwiftUI has one
/// field editor for the whole app: a field that takes the focus in one window pulls it out of the
/// field in another. A person types in one window only, but suites run side by side.
struct TextFieldTurn: SuiteTrait, TestTrait, TestScoping {
  var isRecursive: Bool { true }

  func provideScope(
    for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
  ) async throws {
    await Self.take()
    do {
      try await function()
    } catch {
      await Self.pass()
      throw error
    }
    await Self.pass()
  }

  @MainActor private static var isTaken = false
  @MainActor private static var waiting: [CheckedContinuation<Void, Never>] = []

  @MainActor private static func take() async {
    if isTaken {
      await withCheckedContinuation { waiting.append($0) }
    } else {
      isTaken = true
    }
  }

  @MainActor private static func pass() {
    if waiting.isEmpty { isTaken = false } else { waiting.removeFirst().resume() }
  }
}

extension Trait where Self == TextFieldTurn {
  static var usesTextFields: TextFieldTurn { TextFieldTurn() }
}
