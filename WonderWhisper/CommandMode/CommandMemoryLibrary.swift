import Foundation
import Observation

/// The app's one `CommandMemoryStore`. It is opened once, a while after launch or when something
/// first asks for it, and never on the way to a window or a dictation.
@MainActor
@Observable
final class CommandMemoryLibrary {
  static let shared = CommandMemoryLibrary()

  /// Nil until the first open has finished. Nothing waits for it to start a session.
  private(set) var store: CommandMemoryStore?
  /// The person has read that a damaged file was set aside.
  var hasSeenSetAside = false

  @ObservationIgnored private var opening: Task<CommandMemoryStore, Never>?
  @ObservationIgnored private let makeStore: @MainActor () async -> CommandMemoryStore
  @ObservationIgnored private let pause: @Sendable () async -> Void

  /// `pause` is the wait before the one automatic retry, for whoever holds the file to let go.
  init(
    makeStore: @escaping @MainActor () async -> CommandMemoryStore = { await CommandMemoryStore() },
    pause: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(1)) }
  ) {
    self.makeStore = makeStore
    self.pause = pause
  }

  /// Opens the store once the launch has settled, so that it competes with nothing.
  func openAfterLaunch(delay: Duration = .seconds(5)) {
    Task(priority: .utility) {
      try? await Task.sleep(for: delay)
      _ = await open()
    }
  }

  /// The store, opened by the first caller and shared by all of them.
  @discardableResult
  func open() async -> CommandMemoryStore {
    if let opening { return await opening.value }
    let task = Task {
      let store = await makeStore()
      if store.loadStatus == .unavailable {
        await pause()
        _ = try? await store.reload().value
      }
      self.store = store
      reloadWhenStale(store)
      return store
    }
    opening = task
    return await task.value
  }

  /// Something else saved the file, so the copy in memory is out of date. Read it again, once
  /// for each time that happens: a reload never ends as stale.
  private func reloadWhenStale(_ store: CommandMemoryStore) {
    withObservationTracking {
      _ = store.loadStatus
    } onChange: { [weak self, weak store] in
      Task { @MainActor in
        guard let self, let store else { return }
        if store.loadStatus == .stale { _ = try? await store.reload().value }
        self.reloadWhenStale(store)
      }
    }
  }
}
