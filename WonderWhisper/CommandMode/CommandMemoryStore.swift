import Foundation
import CryptoKit
import Darwin

/// Session selection reads the last confirmed value without waiting for the writer.
@MainActor
final class CommandMemoryStore {
  enum LoadStatus { case ready, setAside, unavailable }
  enum UndoResult { case undone, noLongerPossible }

  private(set) var memory: CommandMemory
  private(set) var loadStatus: LoadStatus
  private let files: CommandMemoryFiles
  private var previous: (id: UUID, memory: CommandMemory)?
  private var tail: Task<Void, Never>?

  init(supportRoot: URL? = nil, at date: Date = Date(), calendar: Calendar = .current,
       beforeReplace: @escaping @Sendable () async throws -> Void = {}) async {
    let files = CommandMemoryFiles(supportRoot: supportRoot, beforeReplace: beforeReplace)
    self.files = files
    (memory, loadStatus) = await files.load()
    let count = memory.records.count
    memory.expire(at: date, calendar: calendar)
    if count != memory.records.count {
      do { try await files.save(memory) }
      catch { loadStatus = .unavailable }
    }
  }

  /// Await the task before confirming a save. nil means the request was ignored.
  /// Keep the change ID from a spoken instruction or page edit for Undo.
  func submit(_ change: CommandMemory.Change, at date: Date = Date(),
              calendar: Calendar = .current) -> Task<UUID?, Error> {
    enqueue {
      try self.requireAvailable()
      var next = self.memory
      let applied = next.apply(change, at: date, calendar: calendar)
      guard applied || next != self.memory else { return nil }
      let deleting: Bool
      if case .delete = change { deleting = applied } else { deleting = false }
      try await self.files.save(next, deleting: deleting)
      let id = UUID()
      if applied {
        switch change {
        case .say, .edit:
          self.previous = (id, self.memory)
        case .learn, .used:
          // Keep the same background changes in the state Undo would restore.
          self.previous?.memory.apply(change, at: date, calendar: calendar)
        case .pin, .delete:
          self.previous = nil
        }
      }
      self.previous?.memory.expire(at: date, calendar: calendar)
      self.memory = next
      return applied ? id : nil
    }
  }

  func undo(_ changeID: UUID) -> Task<UndoResult, Error> {
    enqueue {
      guard let previous = self.previous, previous.id == changeID else { return .noLongerPossible }
      try self.requireAvailable()
      try await self.files.save(previous.memory)
      self.memory = previous.memory
      self.previous = nil
      return .undone
    }
  }

  func deleteEverything() -> Task<Void, Error> {
    enqueue {
      try self.requireAvailable()
      self.memory = CommandMemory()
      self.previous = nil
      // Even a partial erase invalidates the writer. Never save its old snapshot again.
      self.loadStatus = .unavailable
      try await self.files.erase()
      self.loadStatus = .ready
    }
  }

  private func requireAvailable() throws {
    guard loadStatus != .unavailable else { throw CocoaError(.fileReadUnknown) }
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
  let beforeReplace: @Sendable () async throws -> Void
  private var revision: SHA256.Digest?
  private let fm = FileManager.default

  init(supportRoot: URL?, beforeReplace: @escaping @Sendable () async throws -> Void) {
    self.supportRoot = supportRoot
    self.beforeReplace = beforeReplace
  }

  private var directory: URL {
    (supportRoot ?? AppStoragePaths.appSupportRoot()).appendingPathComponent("CommandMemory")
  }

  private var file: URL { directory.appendingPathComponent("memory.json") }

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

  private func checkRevision() throws {
    guard try read().map({ SHA256.hash(data: $0) }) == revision else {
      throw CocoaError(.fileWriteFileExists)
    }
  }

  func load() -> (CommandMemory, CommandMemoryStore.LoadStatus) {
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
      try fm.moveItem(at: file, to: directory.appendingPathComponent("unreadable-\(UUID()).json"))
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

  func save(_ memory: CommandMemory, deleting: Bool = false) async throws {
    guard memory.isValid else { throw CocoaError(.fileWriteUnknown) }
    let lockFD = try lock()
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
    if deleting { try removeCopies(prefix: "unreadable-") }
    guard rename(pending.path, file.path) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    revision = SHA256.hash(data: data)
  }

  func erase() throws {
    let fd = try lock()
    defer { close(fd) }
    try checkRevision()
    try fm.removeItem(at: directory)
    revision = nil
  }
}
