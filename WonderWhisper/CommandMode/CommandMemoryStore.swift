import Foundation
import CryptoKit
import Darwin
import Observation

/// Session selection reads the last confirmed value without waiting for the writer.
@MainActor
@Observable
final class CommandMemoryStore {
  enum LoadStatus { case ready, setAside, unavailable, stale, eraseFailed }
  enum UndoResult { case undone, noLongerPossible }

  private(set) var memory = CommandMemory()
  private(set) var loadStatus = LoadStatus.unavailable
  /// Counts the deletions asked for, so that an answer the learning step asked for before one
  /// saves nothing after it.
  @ObservationIgnored private(set) var removals = 0
  private let files: CommandMemoryFiles
  @ObservationIgnored private var previous: (id: UUID, memory: CommandMemory)?
  @ObservationIgnored private var tail: Task<Void, Never>?

  init(supportRoot: URL? = nil, at date: Date = Date(), calendar: Calendar = .current,
       waitForLock: @escaping @Sendable () async throws -> Void = {
         try await Task.sleep(for: .milliseconds(25))
       },
       beforeReplace: @escaping @Sendable () async throws -> Void = {}) async {
    files = CommandMemoryFiles(supportRoot: supportRoot, waitForLock: waitForLock,
                               beforeReplace: beforeReplace)
    await read(at: date, calendar: calendar)
  }

  /// Damaged files kept for the user to recover, also from earlier launches. Only Delete
  /// Everything removes them, so a deleted memory's text can still be in one.
  var setAsideFiles: [URL] { files.setAsideFiles() }
  var folder: URL { files.directory }

  /// A reload replaces both the visible snapshot and the revision used for the next save.
  func reload(at date: Date = Date(), calendar: Calendar = .current) -> Task<LoadStatus, Error> {
    enqueue {
      if self.loadStatus != .eraseFailed { await self.read(at: date, calendar: calendar) }
      return self.loadStatus
    }
  }

  private func read(at date: Date, calendar: Calendar) async {
    previous = nil
    var (next, status) = await files.load()
    let loaded = next
    next.expire(at: date, calendar: calendar)
    if next != loaded {
      do { try await files.save(next) }
      catch { status = .unavailable }
    }
    memory = next
    loadStatus = status
  }

  /// Keep the change ID from an applied spoken instruction or page edit for Undo.
  /// `onlyIf` is asked when it is this change's turn; the changes before it are saved by then.
  func submit(_ change: CommandMemory.Change, at date: Date = Date(),
              calendar: Calendar = .current, onlyIf isWanted: @escaping @MainActor () -> Bool = { true }
  ) -> Task<CommandMemory.ChangeResult, Error> {
    if case .delete = change { removals += 1 }
    return enqueue {
      guard isWanted() else { return .unchanged }
      try self.requireAvailable()
      var next = self.memory
      let result = next.apply(change, at: date, calendar: calendar)
      let changed = next != self.memory
      if changed { try await self.save(next) }
      switch change {
      case .say, .edit:
        if let id = result.changeID { self.previous = (id, self.memory) }
        self.previous?.memory.expire(at: date, calendar: calendar)
      case .learn, .used:
        // Replay even a vote that only the instruction being undone suppressed.
        self.previous?.memory.apply(change, at: date, calendar: calendar)
      case .pin, .delete:
        if result.changeID != nil { self.previous = nil }
        self.previous?.memory.expire(at: date, calendar: calendar)
      }
      if changed { self.memory = next }
      return result
    }
  }

  func undo(_ changeID: UUID) -> Task<UndoResult, Error> {
    enqueue {
      guard let previous = self.previous, previous.id == changeID else { return .noLongerPossible }
      try self.requireAvailable()
      try await self.save(previous.memory)
      self.memory = previous.memory
      self.previous = nil
      return .undone
    }
  }

  func deleteEverything() -> Task<Void, Error> {
    removals += 1
    return enqueue {
      self.memory = CommandMemory()
      self.previous = nil
      self.loadStatus = .unavailable
      do {
        try await self.files.erase()
        self.loadStatus = .ready
      } catch {
        self.loadStatus = .eraseFailed
        throw error
      }
    }
  }

  private func save(_ next: CommandMemory) async throws {
    do {
      try await files.save(next)
    } catch CocoaError.fileWriteFileExists {
      // Another writer may have deleted text. Stop using the stale copy immediately.
      previous = nil
      memory = CommandMemory()
      loadStatus = .stale
      throw CocoaError(.fileWriteFileExists)
    }
  }

  private func requireAvailable() throws {
    guard loadStatus == .ready || loadStatus == .setAside else { throw CocoaError(.fileReadUnknown) }
  }

  private func enqueue<T: Sendable>(
    _ operation: @escaping @MainActor () async throws -> T
  ) -> Task<T, Error> {
    let task = Task { [tail] in
      await tail?.value
      return try await operation()
    }
    tail = Task { _ = await task.result }
    return task
  }
}

/// Every operation locks the directory, including cleanup on open. The digest prevents a
/// second store that loaded an older snapshot from replacing this writer's work later.
private actor CommandMemoryFiles {
  private struct Header: Decodable { let version: Int }
  let supportRoot: URL?
  let waitForLock: @Sendable () async throws -> Void
  let beforeReplace: @Sendable () async throws -> Void
  private var revision: SHA256.Digest?
  private let fm = FileManager.default

  init(supportRoot: URL?, waitForLock: @escaping @Sendable () async throws -> Void,
       beforeReplace: @escaping @Sendable () async throws -> Void) {
    self.supportRoot = supportRoot
    self.waitForLock = waitForLock
    self.beforeReplace = beforeReplace
  }

  nonisolated var directory: URL {
    (supportRoot ?? AppStoragePaths.appSupportRoot()).appendingPathComponent("CommandMemory")
  }

  private var file: URL { directory.appendingPathComponent("memory.json") }

  static let setAsidePrefix = "unreadable-"

  nonisolated func setAsideFiles() -> [URL] {
    let files = try? FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil
    )
    return (files ?? []).filter { $0.lastPathComponent.hasPrefix(Self.setAsidePrefix) }
  }

  private func lock() throws -> Int32 {
    try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                           attributes: [.posixPermissions: 0o700])
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      close(fd)
      throw CocoaError(.fileLocking)
    }
    return fd
  }

  private func read() throws -> Data? {
    do {
      let attributes = try fm.attributesOfItem(atPath: file.path)
      guard attributes[.type] as? FileAttributeType == .typeRegular else {
        throw CocoaError(.fileReadNoPermission)
      }
      return try Data(contentsOf: file)
    } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { return nil }
  }

  private func writeLock() async throws -> Int32 {
    for _ in 0..<20 {
      do { return try lock() }
      catch CocoaError.fileLocking { try await waitForLock() }
    }
    return try lock()
  }

  private func checkRevision() throws {
    guard try read().map({ SHA256.hash(data: $0) }) == revision else {
      throw CocoaError(.fileWriteFileExists)
    }
  }

  func load() -> (CommandMemory, CommandMemoryStore.LoadStatus) {
    revision = nil
    do {
      let fd = try lock()
      defer { close(fd) }
      let data = try read()
      if let data, let header = try? JSONDecoder().decode(Header.self, from: data),
         header.version > 1 {
        return (CommandMemory(), .unavailable)
      }
      guard fchmod(fd, 0o700) == 0 else { throw CocoaError(.fileWriteNoPermission) }
      try removeCopies(prefix: "pending-")
      guard let data else { return (CommandMemory(), .ready) }
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
      if let value = try? JSONDecoder().decode(CommandMemory.self, from: data), value.isValid {
        revision = SHA256.hash(data: data)
        return (value, .ready)
      }
      try fm.moveItem(
        at: file, to: directory.appendingPathComponent("\(Self.setAsidePrefix)\(UUID()).json")
      )
      return (CommandMemory(), .setAside)
    } catch {
      return (CommandMemory(), .unavailable)
    }
  }

  private func removeCopies(prefix: String) throws {
    for url in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      where url.lastPathComponent.hasPrefix(prefix) {
      try fm.removeItem(at: url)
    }
  }

  func save(_ memory: CommandMemory) async throws {
    guard memory.isValid else { throw CocoaError(.fileWriteUnknown) }
    let lockFD = try await writeLock()
    defer { close(lockFD) }
    try checkRevision()
    try removeCopies(prefix: "pending-")
    let data = try JSONEncoder().encode(memory)
    let pending = directory.appendingPathComponent("pending-\(UUID())")
    let fd = open(pending.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { try? fm.removeItem(at: pending) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try handle.write(contentsOf: data)
    try handle.synchronize()
    try handle.close()
    try await beforeReplace()
    try checkRevision()
    guard rename(pending.path, file.path) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    revision = SHA256.hash(data: data)
  }

  /// An explicit erase applies to the whole directory, even if its contents cannot be read.
  func erase() async throws {
    let fd = try await writeLock()
    defer { close(fd) }
    try fm.removeItem(at: directory)
    revision = nil
  }
}
