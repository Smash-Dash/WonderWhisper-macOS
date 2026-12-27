import Foundation

/// When the parts of a streamed answer reached this Mac, and when our code read them. The
/// difference is time we lost ourselves: with our threads busy, an answer that has long arrived
/// looks like a slow provider.
///
/// Times are on one monotonic clock; positions count the bytes of the body.
struct StreamDelivery: Sendable, Equatable {
  struct Point: Sendable, Equatable {
    let bytes: Int
    let at: TimeInterval
  }

  /// The answer's head arrived, and our code went on with it.
  var opened: TimeInterval?
  var openedRead: TimeInterval?
  /// The body's length so far, each time more of it arrived.
  var arrivals: [Point] = []
  /// Where each line ended, and when it was read.
  var reads: [Point] = []

  /// A wait this long means the reader was held up. URLSession then holds back what follows and
  /// hands it over right after the read, so its own arrival time comes too late.
  static let heldUp: TimeInterval = 0.02
  static let handover: TimeInterval = 0.01

  /// How long the line that ended at byte `end` had been here when it was read. What was held
  /// back behind an unread part counts from that part's arrival, so this can be too long but
  /// does not hide a wait. `bodyEnd` is when the whole body had arrived, if known. Nil when the
  /// arrival was not seen.
  func wait(forLineEndingAt end: Int, bodyEnd: TimeInterval? = nil) -> TimeInterval? {
    var held: (since: TimeInterval, until: TimeInterval)?
    if let opened, let openedRead, openedRead - opened > Self.heldUp { held = (opened, openedRead) }
    var next = 0
    for read in reads {
      while next < arrivals.count, arrivals[next].bytes < read.bytes { next += 1 }
      guard next < arrivals.count else { return nil }
      let arrived = arrivals[next].at
      var since = arrived
      if let held, arrived >= held.until, arrived - held.until < Self.handover { since = held.since }
      if read.bytes >= end {
        return max(0, read.at - since, bodyEnd.map { read.at - $0 } ?? 0)
      }
      if read.at - arrived > Self.heldUp { held = (since, read.at) }
    }
    return nil
  }
}

/// Counts the bytes of a body as they are read, so that a line can be matched with its arrival.
struct CountedBytes<Base: AsyncSequence>: AsyncSequence where Base.Element == UInt8 {
  typealias Element = UInt8

  /// Used by the one task that reads.
  final class Count: @unchecked Sendable {
    fileprivate(set) var bytes = 0
  }

  struct AsyncIterator: AsyncIteratorProtocol {
    var base: Base.AsyncIterator
    let count: Count

    mutating func next() async throws -> UInt8? {
      let byte = try await base.next()
      if byte != nil { count.bytes += 1 }
      return byte
    }
  }

  let base: Base
  let count = Count()

  init(_ base: Base) { self.base = base }

  func makeAsyncIterator() -> AsyncIterator {
    AsyncIterator(base: base.makeAsyncIterator(), count: count)
  }
}
