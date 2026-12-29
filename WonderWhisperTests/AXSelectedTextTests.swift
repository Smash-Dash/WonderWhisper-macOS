import ApplicationServices
import Foundation
import Testing
@testable import WonderWhisper

struct AXSelectedTextTests {
  @Test(arguments: ["", "two words", "👩🏽‍💻"])
  func replacesOnlySelection(_ selection: String) {
    let prefix = "🌍 before "
    var draft = prefix + selection + " after"
    let range = NSRange(location: prefix.utf16.count, length: selection.utf16.count)
    let service = InsertionService {
      .init(pid: 42, isSettable: { $0 as String == kAXSelectedTextAttribute }, write: { key, text in
        #expect(key as String == kAXSelectedTextAttribute)
        draft = (draft as NSString).replacingCharacters(in: range, with: text)
        return .sent
      })
    }
    service.useAXInsertion = true
    let method = service.insertExternally("🎙️", target: 42, isOnTarget: { true }) { .cgEvent }
    #expect(method == .axValue)
    #expect(draft == "🌍 before 🎙️ after")
  }

  /// The editor took the text but did not answer in time.
  @Test func aWriteWithoutAnAnswerIsNotFollowedByAPaste() {
    var draft = ""
    let service = InsertionService {
      .init(pid: 42, isSettable: { _ in true }, write: { _, text in
        draft += text
        return .unconfirmed
      })
    }
    service.useAXInsertion = true
    let method = service.insertExternally("text", target: 42, isOnTarget: { true }) {
      draft += "text"
      return .cgEvent
    }
    #expect(draft == "text")
    #expect(method == .unconfirmed)
  }

  @Test(arguments: ["disabled", "unsupported", "failed", "wrongPID", "lostFocus"])
  func respectsFocusAndFallsBack(_ scenario: String) {
    var writes: [String] = []
    var focus = true
    var pastes = 0
    let service = InsertionService {
      #expect(scenario != "disabled")
      return .init(pid: 42, isSettable: { key in
        #expect(key as String == kAXSelectedTextAttribute)
        if scenario == "lostFocus" { focus = false }
        return scenario != "unsupported"
      }, write: { key, _ in
        writes.append(key as String)
        return .notSent
      })
    }
    service.useAXInsertion = scenario != "disabled"
    let method = service.insertExternally("text", target: scenario == "wrongPID" ? 43 : 42,
                                          isOnTarget: { focus }) {
      pastes += 1
      return .cgEvent
    }
    #expect(writes == (scenario == "failed" ? [kAXSelectedTextAttribute] : []))
    #expect(pastes == (focus ? 1 : 0))
    #expect(method == (focus ? .cgEvent : .targetUnavailable))
  }
}
