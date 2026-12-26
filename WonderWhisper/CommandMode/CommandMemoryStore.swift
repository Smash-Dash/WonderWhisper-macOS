import Foundation
import Darwin

/// Open once at startup. Session selection reads the last confirmed value without waiting
/// for the writer. Await the returned task before confirming a change to the user.
@MainActor
final class CommandMemoryStore {
  enum LoadStatus { case ready, setAside, unavailable }

  private(set) var memory: CommandMemory
  private(set) var loadStatus: LoadStatus
  private let files: CommandMemoryFiles
  private var previous: CommandMemory?
  private var tail: Task<Void, Error>?

  init(supportRoot: URL? = nil, at date: Date = Date(), calendar: Calendar = .current,
       beforeReplace: @escaping @Sendable () async throws -> Void = {}) async {
    let files = CommandMemoryFiles(supportRoot: supportRoot, beforeReplace: beforeReplace)
    self.files = files
    (memory, loadStatus) = await Task.detached { files.load() }.value
    memory.expire(at: date, calendar: calendar)
  }

  func submit(_ change: CommandMemory.Change, at date: Date = Date(),
              calendar: Calendar = .current) -> Task<Void, Error> {
    enqueue {
      var next = self.memory
      let applied = next.apply(change, at: date, calendar: calendar)
      guard applied || next != self.memory else { return }
      try await self.commit(next)
      if applied {
        if case .say = change {
          self.previous = self.memory
        } else {
          self.previous = nil
        }
      }
      self.previous?.expire(at: date, calendar: calendar)
      self.memory = next
    }
  }

  /// Undo only the last instruction. Never restore an older snapshot over a later edit or delete.
  func undo() -> Task<Void, Error> {
    enqueue {
      guard let previous = self.previous else { return }
      try await self.commit(previous)
      self.memory = previous
      self.previous = nil
    }
  }

  func deleteEverything() -> Task<Void, Error> {
    enqueue {
      try await Task.detached { [files = self.files] in try files.erase() }.value
      self.memory = CommandMemory()
      self.previous = nil
      self.loadStatus = .ready
    }
  }

  private func commit(_ next: CommandMemory) async throws {
    guard loadStatus != .unavailable else { throw CocoaError(.fileReadUnknown) }
    try await Task.detached { [files] in try await files.save(next) }.value
  }

  /// Chain the whole read-modify-write, including publishing the result. A failed operation
  /// leaves the next one starting from the last successful commit.
  private func enqueue(_ operation: @escaping @MainActor () async throws -> Void) -> Task<Void, Error> {
    let task = Task { [tail] in
      _ = await tail?.result
      try await operation()
    }
    tail = task
    return task
  }
}

private struct CommandMemoryFiles: Sendable {
  let supportRoot: URL?
  let beforeReplace: @Sendable () async throws -> Void

  private var directory: URL {
    (supportRoot ?? AppStoragePaths.appSupportRoot())
      .appendingPathComponent("CommandMemory", isDirectory: true)
  }

  private var file: URL { directory.appendingPathComponent("memory.json") }

  private func prepare() throws {
    let fm = FileManager.default
    let permissions: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
    try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: permissions)
    let attributes = try fm.attributesOfItem(atPath: directory.path)
    guard attributes[.type] as? FileAttributeType == .typeDirectory else {
      throw CocoaError(.fileWriteNoPermission)
    }
    try fm.setAttributes(permissions, ofItemAtPath: directory.path)
  }

  func load() -> (CommandMemory, CommandMemoryStore.LoadStatus) {
    let fm = FileManager.default
    do {
      guard fm.fileExists(atPath: directory.path) else { return (CommandMemory(), .ready) }
      try prepare()
      for url in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where url.lastPathComponent.hasPrefix("pending-") {
        try fm.removeItem(at: url)
      }
      guard fm.fileExists(atPath: file.path) else { return (CommandMemory(), .ready) }
      let attributes = try fm.attributesOfItem(atPath: file.path)
      guard attributes[.type] as? FileAttributeType == .typeRegular else {
        return (CommandMemory(), .unavailable)
      }
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
      let data = try Data(contentsOf: file)
      if let value = try? JSONDecoder().decode(CommandMemory.self, from: data), value.isValid {
        return (value, .ready)
      }
      let saved = directory.appendingPathComponent("unreadable-\(UUID().uuidString).json")
      try fm.moveItem(at: file, to: saved)
      return (CommandMemory(), .setAside)
    } catch {
      // A permissions or I/O error is not proof of damage. Preserve the original.
      return (CommandMemory(), .unavailable)
    }
  }

  func save(_ memory: CommandMemory) async throws {
    try prepare()
    let pending = directory.appendingPathComponent("pending-\(UUID().uuidString)")
    let fd = open(pending.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { try? FileManager.default.removeItem(at: pending) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try handle.write(contentsOf: JSONEncoder().encode(memory))
    try handle.synchronize()
    try handle.close()
    try await beforeReplace()
    guard rename(pending.path, file.path) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  func erase() throws {
    do {
      try FileManager.default.removeItem(at: directory)
    } catch CocoaError.fileNoSuchFile {}
  }
}
