import Foundation

/// Samples waiting to be framed, first in first out. Reading moves an index; the samples already
/// read are removed only now and then, so taking a frame never copies everything after it.
struct MeetingSampleQueue {
  /// Read samples are kept until there are this many, and more of them than unread ones.
  static let compactionThreshold = 16_384

  private var storage: [Float] = []
  private var readIndex = 0

  var count: Int { storage.count - readIndex }
  /// Everything held, including samples already read.
  var storedCount: Int { storage.count }

  mutating func append(_ samples: [Float]) {
    storage.append(contentsOf: samples)
  }

  /// Hands the next `count` samples (or all that are left) to `body` and removes them.
  mutating func read<Result>(
    _ count: Int,
    _ body: (UnsafeBufferPointer<Float>) -> Result
  ) -> Result {
    let end = readIndex + min(max(0, count), self.count)
    let result = storage.withUnsafeBufferPointer {
      body(UnsafeBufferPointer(rebasing: $0[readIndex..<end]))
    }
    readIndex = end
    compact()
    return result
  }

  mutating func removeAll() {
    storage.removeAll(keepingCapacity: true)
    readIndex = 0
  }

  private mutating func compact() {
    if readIndex == storage.count {
      removeAll()
    } else if readIndex >= Self.compactionThreshold, readIndex > count {
      storage.removeSubrange(..<readIndex)
      readIndex = 0
    }
  }
}
