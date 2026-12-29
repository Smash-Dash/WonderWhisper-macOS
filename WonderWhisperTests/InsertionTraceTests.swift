import Foundation
import Testing
@testable import WonderWhisper

struct InsertionTraceTests {
  @Test func theLineHasEveryTryInOrderWithItsEndingAndTime() {
    var trace = InsertionTrace()
    trace.add(.axMenu, .error(-25204), seconds: 1.5034)
    trace.add(.appleScript, .declined, seconds: 0)
    trace.add(.cgEvent, .ok, seconds: 0.002)
    #expect(
      trace.line(number: 3, result: .cgEvent, sinceLast: 12.5, copies: 2)
        == "[Insertion] number=3 result=cgEvent "
        + "tries=axMenu:error-25204:1503ms,appleScript:declined:0ms,cgEvent:ok:2ms "
        + "sinceLastMs=12500 runningCopies=2"
    )
  }

  @Test func theFirstInsertionThatTriedNothingHasDashes() {
    #expect(
      InsertionTrace().line(number: 1, result: .targetUnavailable, sinceLast: nil, copies: 1)
        == "[Insertion] number=1 result=targetUnavailable tries=- sinceLastMs=- runningCopies=1"
    )
  }

  @Test(arguments: [true, false])
  func anAccessibilityWriteIsNotedAndStillDecidesTheFallback(works: Bool) {
    let service = InsertionService(focusedEditor: {
      .init(pid: 42, isSettable: { _ in true }, write: { _, _ in works })
    })
    service.useAXInsertion = true
    let method = service.insertExternally("invented", target: 42, isOnTarget: { true }) { .cgEvent }
    #expect(method == (works ? .axValue : .cgEvent))
    #expect(service.trace.attempts.map(\.method) == [.axValue])
    #expect(service.trace.attempts.map(\.ending) == [works ? .ok : .failed])
  }

  @Test func theSystemEventsErrorNumberIsReported() {
    var number: Int?
    let script = PasteAppleScript(run: { -1712 })
    let pasted = script.paste { number = $0 }
    #expect(!pasted)
    #expect(number == -1712)
  }
}
