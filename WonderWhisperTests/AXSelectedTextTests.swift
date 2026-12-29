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
        return true
      })
    }
    service.useAXInsertion = true
    let method = service.insertExternally("🎙️", target: 42, isOnTarget: { true }) { .cgEvent }
    #expect(method == .axValue)
    #expect(draft == "🌍 before 🎙️ after")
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
        return false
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
