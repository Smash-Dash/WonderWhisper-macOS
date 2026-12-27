import Foundation
import Testing
@testable import WonderWhisper

struct StreamDeliveryTests {
  private static func points(_ values: [(Int, TimeInterval)]) -> [StreamDelivery.Point] {
    values.map { .init(bytes: $0.0, at: $0.1) }
  }

  private static func isClose(_ value: TimeInterval?, _ expected: TimeInterval) -> Bool {
    value.map { abs($0 - expected) < 0.000_1 } ?? false
  }

  /// Read as it comes: the wait was the service's, however long it took.
  @Test func anAnswerReadAtOnceHasNoDelay() {
    let delivery = StreamDelivery(
      opened: 0.1, openedRead: 0.1,
      arrivals: Self.points([(14, 0.1), (34, 1.8), (65, 1.9)]),
      reads: Self.points([(13, 0.1), (33, 1.801), (64, 1.9)])
    )
    #expect(Self.isClose(delivery.wait(forLineEndingAt: 33), 0.001))
    #expect(Self.isClose(delivery.wait(forLineEndingAt: 64, bodyEnd: 2.1), 0))
  }

  /// Our threads were busy from 0.2 to 1.007 s. What came meanwhile is handed over late, all at
  /// once; the metrics know the body had ended at 0.815.
  @Test func aBlockedReaderIsOurDelay() {
    let delivery = StreamDelivery(
      opened: 0.113, openedRead: 0.113,
      arrivals: Self.points([(14, 0.114), (34, 0.312), (79, 1.007)]),
      reads: Self.points([(13, 0.114), (33, 1.007), (46, 1.007), (64, 1.007)])
    )
    #expect(Self.isClose(delivery.wait(forLineEndingAt: 33), 0.695))
    // Held back since the first text: at most that long.
    #expect(Self.isClose(delivery.wait(forLineEndingAt: 64, bodyEnd: 0.815), 0.695))
  }

  /// Busy already when the head arrived: the body is seen only once the head has been read.
  @Test func aBlockBeforeTheHeadIsOurDelayToo() {
    let delivery = StreamDelivery(
      opened: 0.106, openedRead: 1.008,
      arrivals: Self.points([(14, 1.009), (79, 1.009)]),
      reads: Self.points([(13, 1.009), (33, 1.009), (64, 1.009)])
    )
    #expect(Self.isClose(delivery.wait(forLineEndingAt: 33), 0.903))
  }

  /// Once the reader has caught up, a later part has its own time again.
  @Test func aDelayDoesNotStickToWhatCameLater() {
    let delivery = StreamDelivery(
      opened: 0.1, openedRead: 0.1,
      arrivals: Self.points([(14, 0.1), (34, 0.9), (65, 0.95)]),
      reads: Self.points([(13, 0.6), (33, 0.9), (64, 0.95)])
    )
    #expect(Self.isClose(delivery.wait(forLineEndingAt: 33), 0))
    #expect(Self.isClose(delivery.wait(forLineEndingAt: 64), 0))
    // The metrics can still show a wait the parts did not.
    #expect(Self.isClose(delivery.wait(forLineEndingAt: 64, bodyEnd: 0.8), 0.15))
  }

  /// A body that is counted otherwise, such as a compressed one, gives no number at all.
  @Test func anArrivalThatWasNotSeenIsUnknown() {
    let delivery = StreamDelivery(
      arrivals: Self.points([(20, 0.3)]), reads: Self.points([(33, 0.3)])
    )
    #expect(delivery.wait(forLineEndingAt: 33) == nil)
    #expect(StreamDelivery().wait(forLineEndingAt: 10) == nil)
  }

  /// The count at each line is where that line ended, in bytes and not characters.
  @Test func linesAreCountedInBytes() async throws {
    let text = "data: é\n\ndata: b\n"
    let bytes = CountedBytes(AsyncStream<UInt8> { stream in
      text.utf8.forEach { stream.yield($0) }
      stream.finish()
    })
    var ends: [Int] = []
    for try await _ in bytes.lines { ends.append(bytes.count.bytes) }
    #expect(ends == [9, 18])
  }
}
