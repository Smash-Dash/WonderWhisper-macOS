import Foundation
import Testing
@testable import WonderWhisper

struct CommandMemoryTests {
  typealias Memory = CommandMemory
  typealias Preference = Memory.Preference
  let start = Date(timeIntervalSince1970: 1_735_689_600) // Midnight UTC
  let day: TimeInterval = 86_400
  let first = "test.first"
  let second = "test.second"
  let brief = Preference(.style, topic: "length", statement: "Keep it short")
  let long = Preference(.style, topic: "length", statement: "Give details")

  func calendar(_ hours: Int = 0) -> Calendar {
    var value = Calendar(identifier: .gregorian)
    value.timeZone = TimeZone(secondsFromGMT: hours * 3600) ?? .gmt
    return value
  }

  func correction(_ preference: Preference, in app: String, session: UUID = UUID(),
                  pastedAt: Date? = nil) -> Memory.Change {
    let user = Memory.UserCorrection(preference: preference, words: "Please change the length")
    return Memory.learningChanges(sessionID: session, bundleID: app, pasted: true,
                                  inputs: [.correction(user)], pastedAt: pastedAt)[0]
  }

  func teach(_ memory: inout Memory, _ preference: Preference, in app: String, dayNumber: Int = 0) {
    for offset in [0, 0, 1] {
      memory.apply(correction(preference, in: app),
                   at: start + Double(dayNumber + offset) * day, calendar: calendar())
    }
  }

  @Test(arguments: [
    ([0, 1, 2], 0, false),
    ([0, 1, 86_399], 0, false),
    ([0, 1, 86_400], 0, true),
    ([0, 1, 57_600], 8, true),
    ([0, 1, 57_600], 0, false),
    ([0, 1, 28_800], -8, true),
    ([0, 1, 30 * 86_400], 0, true),
    ([0, 1, 30 * 86_400 + 1], 0, false),
    ([0, 1, -86_400], 0, false)
  ])
  func window(seconds: [Int], zone: Int, active: Bool) throws {
    var memory = Memory()
    for offset in seconds {
      memory.apply(correction(brief, in: first), at: start + Double(offset), calendar: calendar(zone))
    }
    let record = try #require(memory.records.first)
    #expect(record.status == (active ? .active : .candidate))
    #expect(record.created == start)
    #expect(record.changed.isOnOrAfter(record.created))
    #expect(record.scope == .app(first))
    #expect(record.origin == .learnt)
    #expect(record.evidence.first?.bundleID == first)
  }

  @Test func sessionOnlyCountsOnceAndOldVotesFallOut() throws {
    var memory = Memory()
    let id = UUID()
    for offset in [0, 1, 2] {
      memory.apply(correction(brief, in: first, session: id), at: start + day * Double(offset),
                   calendar: calendar())
    }
    #expect(memory.records.first?.evidence.map(\.sessionID) == [id])
    for offset in [29, 31] {
      memory.apply(correction(brief, in: first), at: start + day * Double(offset), calendar: calendar())
    }
    let record = try #require(memory.records.first)
    #expect(record.status == .candidate)
    #expect(record.evidence.count == 2)
    memory.apply(correction(brief, in: first), at: start + 32 * day, calendar: calendar())
    #expect(memory.records.first?.status == .active)
  }

  @Test func promotionAndSuspensionEachNeedTwoIndependentApps() {
    var memory = Memory()
    teach(&memory, brief, in: first)
    for _ in 0..<2 {
      memory.apply(correction(brief, in: second), at: start + day, calendar: calendar())
    }
    #expect(memory.selected(for: second, types: [.style], at: start + day, calendar: calendar()).isEmpty)
    memory.apply(correction(brief, in: second), at: start + day * 2, calendar: calendar())
    #expect(memory.records.map(\.scope) == [.everywhere])
    #expect(memory.records.first?.evidence.count == 6)
    let now = start + 3 * day
    for _ in 0..<2 {
      memory.apply(correction(long, in: "test.third"), at: now, calendar: calendar())
      #expect(memory.selected(for: "test.third", types: [.style], at: now, calendar: calendar()).isEmpty)
      for app in [first, second] {
        let matches = memory.selected(for: app, types: [.style], at: now, calendar: calendar())
        #expect(matches.map(\.statement) == [brief.statement])
      }
    }
    #expect(memory.markdown().contains("Everywhere except test.third"))
    memory.apply(correction(long, in: second), at: now, calendar: calendar())
    #expect(memory.records.first { $0.preference == brief }?.status == .suspended)
    #expect(memory.selected(for: first, types: [.style], at: now, calendar: calendar()).isEmpty)
    #expect(!memory.markdown().contains("Everywhere except"))
    #expect(memory.isValid)
  }

  @Test func exceptionEndsWithFreshEvidenceOrAnInstruction() throws {
    var memory = Memory()
    teach(&memory, brief, in: first)
    teach(&memory, brief, in: second)
    let id = try #require(memory.records.first?.id)
    teach(&memory, long, in: first, dayNumber: 2)
    let now = start + 4 * day
    var spoken = memory
    spoken.apply(.say(brief, .app(first)), at: now, calendar: calendar())
    let defaultRow = try #require(spoken.records.first { $0.id == id })
    #expect(defaultRow.exceptedApp == nil)
    #expect(spoken.isValid)
    for _ in 0..<2 {
      memory.apply(correction(brief, in: first), at: now, calendar: calendar())
      #expect(memory.selected(for: first, types: [.style], at: now, calendar: calendar()).isEmpty)
      #expect(memory.records.first { $0.id == id }?.exceptedApp == first)
    }
    memory.apply(correction(brief, in: first), at: now + day, calendar: calendar())
    #expect(memory.records.filter { $0.status == .active }.map(\.id) == [id])
    let restored = try #require(memory.records.first { $0.id == id })
    #expect(restored.exceptedApp == nil)
    #expect(restored.evidence.count == 9)
    #expect(memory.isValid)
  }

  @Test func endingAnExceptionDoesNotKeepADormantDefaultLonger() throws {
    var memory = Memory()
    teach(&memory, brief, in: first)
    teach(&memory, brief, in: second)
    let id = try #require(memory.records.first?.id)
    teach(&memory, long, in: first, dayNumber: 2)
    let saved = start + 200 * day
    memory.expire(at: saved, calendar: calendar())
    let before = try #require(memory.records.first { $0.id == id })
    #expect(before.status == .dormant && before.exceptedApp == first)
    memory.apply(.say(brief, .app(first)), at: saved + 60 * day, calendar: calendar())
    let after = try #require(memory.records.first { $0.id == id })
    #expect(after.exceptedApp == nil)
    #expect(after.removalDate(calendar: calendar()) == saved + 90 * day)
  }

  /// Whatever the preview leaves out must be exactly as it was after the change.
  @Test func thePreviewNamesEveryMemoryThatChanges() throws {
    var memory = Memory()
    teach(&memory, brief, in: first)
    let widening = memory.sideEffects(
      ofSaying: brief, in: .app(second), at: start + 2 * day, calendar: calendar()
    )
    #expect(widening.map(\.kind) == [.usedEverywhere])
    teach(&memory, brief, in: second)
    teach(&memory, long, in: first, dayNumber: 2)
    let now = start + 4 * day
    #expect(memory.sideEffects(ofSaying: brief, in: .app(first), at: now, calendar: calendar())
      .map(\.kind) == [.replaced, .usedAgain(in: first)]
      || memory.sideEffects(ofSaying: brief, in: .app(first), at: now, calendar: calendar())
      .map(\.kind) == [.usedAgain(in: first), .replaced])
    for value in [brief, long] {
      for scope in [Memory.Scope.everywhere, .app(first), .app(second)] {
        let effects = memory.sideEffects(ofSaying: value, in: scope, at: now, calendar: calendar())
        var after = memory
        after.apply(.say(value, scope), at: now, calendar: calendar())
        let untouched = memory.records.filter { row in !effects.contains { $0.id == row.id } }
        #expect(untouched.allSatisfy(after.records.contains))
        #expect(effects.allSatisfy { !after.records.contains($0.record) })
      }
    }
  }

  @Test func exceptionsRequireAValidAppAndALearntDefault() throws {
    var memory = Memory()
    teach(&memory, brief, in: first)
    var row = try #require(memory.records.first)
    func valid(_ row: Memory.Record) throws -> Bool {
      let data = try JSONEncoder().encode([row])
      let rows = try JSONSerialization.jsonObject(with: data)
      let object: [String: Any] = ["version": 1, "forgotten": [], "records": rows]
      return try JSONDecoder().decode(Memory.self, from: JSONSerialization.data(withJSONObject: object)).isValid
    }
    row.exceptedApp = first
    #expect(try !valid(row))
    row.scope = .everywhere
    #expect(try valid(row))
    row.origin = .said
    #expect(try !valid(row))
    row.origin = .learnt
    row.exceptedApp = "invalid app"
    #expect(try !valid(row))
  }

  @Test func previewOfAddMatchesTheRowsReplaced() {
    var memory = Memory()
    teach(&memory, brief, in: first)
    let now = start + day
    memory.apply(correction(long, in: first), at: now, calendar: calendar())
    memory.apply(.say(brief, .app(second)), at: now, calendar: calendar())
    let replacement = Preference(.style, topic: " LENGTH ", statement: "Use one line")
    let preview = memory.recordsReplaced(by: replacement, in: .app(first))
    #expect(preview.map(\.status) == [.suspended, .candidate])
    #expect(memory.recordsReplaced(by: replacement, in: .everywhere).isEmpty)
    let different = Preference(.format, topic: "length", statement: "One line")
    #expect(memory.recordsReplaced(by: different, in: .app(first)).isEmpty)
    let before = Set(memory.records.map(\.id))
    memory.apply(.say(replacement, .app(first)), at: now, calendar: calendar())
    #expect(before.subtracting(memory.records.map(\.id)) == Set(preview.map(\.id)))
  }

  @Test func contradictionDuringLearningAndExplicitPriority() {
    var memory = Memory()
    let now = start + day
    memory.apply(correction(brief, in: first), at: start, calendar: calendar())
    memory.apply(correction(long, in: first), at: start, calendar: calendar())
    memory.apply(correction(brief, in: first), at: start, calendar: calendar())
    #expect(memory.records.map(\.status) == [.candidate])
    #expect(memory.records.first?.evidence.count == 1)
    memory.apply(correction(brief, in: first), at: now, calendar: calendar())
    #expect(memory.records.first?.status == .candidate)
    memory.apply(correction(brief, in: first), at: now, calendar: calendar())
    #expect(memory.records.first?.status == .active)
    memory.apply(.say(long, .everywhere), at: now, calendar: calendar())
    teach(&memory, brief, in: second, dayNumber: 2)
    let selected = memory.selected(for: second, types: [.style], at: start + 4 * day, calendar: calendar())
    #expect(selected.map(\.statement) == [long.statement])
    #expect(memory.records.first { $0.origin == .said }?.evidence.isEmpty == true)
  }

  @Test func explicitExceptionWinsOnlyInItsApp() {
    var memory = Memory()
    teach(&memory, brief, in: first)
    teach(&memory, brief, in: second)
    let now = start + day
    memory.apply(.say(long, .app(first)), at: now, calendar: calendar())
    for (app, expected) in [(first, long), (second, brief)] {
      let selected = memory.selected(for: app, types: [.style], at: now, calendar: calendar())
      #expect(selected.map(\.statement) == [expected.statement])
    }
  }

  @Test func otherAppsCannotUndoSuspensionOrReuseASession() {
    var memory = Memory()
    teach(&memory, brief, in: first)
    memory.apply(correction(long, in: first), at: start + day, calendar: calendar())
    let repeated = UUID()
    for app in [second, "test.third"] {
      memory.apply(correction(brief, in: app, session: repeated), at: start + day, calendar: calendar())
    }
    #expect(memory.records.flatMap(\.evidence).filter { $0.sessionID == repeated }.count == 1)
    teach(&memory, brief, in: second, dayNumber: 2)
    teach(&memory, brief, in: "test.third", dayNumber: 4)
    #expect(memory.records.filter { $0.status == .active }.count == 2)
    #expect(memory.selected(for: first, types: [.style], at: start + day * 6, calendar: calendar()).isEmpty)
    #expect(memory.isValid)
  }

  @Test(arguments: [89, 90, 91])
  func expiryAndUse(days: Int) throws {
    var memory = Memory()
    memory.apply(.say(brief, .everywhere), at: start, calendar: calendar())
    let id = try #require(memory.records.first?.id)
    memory.apply(.used([id]), at: start + day, calendar: calendar())
    memory.apply(.used([id]), at: start, calendar: calendar())
    #expect(memory.records.first?.lastUsed == start + day)
    let now = start + Double(days + 1) * day
    let matches = memory.selected(for: first, types: [.style], at: now, calendar: calendar())
    #expect(matches.isEmpty == (days >= 90))
    var pinned = memory
    pinned.apply(.pin(id, true), at: start + day, calendar: calendar())
    pinned.expire(at: now, calendar: calendar())
    #expect(pinned.records.first?.status == .active)
    memory.expire(at: now, calendar: calendar())
    #expect(memory.records.first?.status == (days >= 90 ? .dormant : .active))
  }

  @Test func stableSelectionFiltersBeforeLimiting() throws {
    var memory = Memory()
    for i in (0..<21).reversed() {
      let preference = Preference(.format, topic: "item \(i)", statement: "Format \(i)")
      memory.apply(.say(preference, .everywhere), at: start, calendar: calendar())
    }
    memory.apply(.say(brief, .app(first)), at: start, calendar: calendar())
    memory.apply(.say(long, .app(second)), at: start, calendar: calendar())
    let pinned = try #require(memory.records.first)
    memory.apply(.pin(pinned.id, true), at: start, calendar: calendar())
    func matches() -> [Memory.Match] {
      memory.selected(for: first, types: [.format, .style], at: start + day, calendar: calendar())
    }
    let before = matches()
    #expect(before.count == 15)
    #expect(before.first?.id == pinned.id)
    #expect(before.dropFirst().first?.statement == brief.statement)
    #expect(before.dropFirst(2).prefix(3).map(\.statement) == ["Format 0", "Format 1", "Format 10"])
    #expect(!before.contains { $0.statement == long.statement })
    memory.apply(.used(Set(before.suffix(4).map(\.id))), at: start + day, calendar: calendar())
    #expect(matches() == before)
    #expect(memory.selected(for: first, types: [.spelling], at: start, calendar: calendar()).isEmpty)
  }
}

extension CommandMemoryTests {
  @Test func localDaysIncludeTheClockChange() throws {
    var local = calendar()
    local.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let before = try #require(local.date(from: DateComponents(year: 2025, month: 3, day: 1, hour: 12)))
    let end = try #require(local.date(byAdding: .day, value: 30, to: before))
    #expect(end.timeIntervalSince(before) == 30 * day - 3600)
    for extra in [0.0, 1.0] {
      var memory = Memory()
      for time in [before, before + 1, end + extra] {
        memory.apply(correction(brief, in: first), at: time, calendar: local)
      }
      #expect(memory.records.first?.status == (extra == 0 ? .active : .candidate))
    }
  }

  @Test func deletionBlocksVariantsInEveryAppButAllowsExplicitReturn() throws {
    var memory = Memory()
    teach(&memory, brief, in: first)
    let id = try #require(memory.records.first?.id)
    memory.apply(.delete(id), at: start + day, calendar: calendar())
    let variant = Preference(.style, topic: "other", statement: " KEEP   it short ")
    teach(&memory, variant, in: second, dayNumber: 2)
    #expect(memory.records.isEmpty)
    memory.apply(.say(brief, .app(first)), at: start + 4 * day, calendar: calendar())
    #expect(memory.records.map(\.origin) == [.said])
    teach(&memory, brief, in: second, dayNumber: 5)
    #expect(memory.records.map(\.scope) == [.app(first)])
  }

  @Test func invalidInputIsNotEvidence() {
    var memory = Memory()
    memory.apply(correction(brief, in: ""), at: start, calendar: calendar())
    let empty = Memory.UserCorrection(preference: brief, words: "  \n")
    for change in Memory.learningChanges(sessionID: UUID(), bundleID: first, pasted: true,
                                         inputs: [.correction(empty)]) {
      memory.apply(change, at: start, calendar: calendar())
    }
    #expect(memory == Memory())
  }

  @Test func seededOperationsPreserveScopeAndEvidence() throws {
    var seed: UInt64 = 227
    func draw(_ count: Int) -> Int {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1
      return Int((seed >> 32) % UInt64(count))
    }
    var memory = Memory()
    let apps = [first, second, "test.third"]
    var date = start
    var deleted = Set<String>()
    for _ in 0..<600 {
      date += Double(draw(5) - 1) * day
      let app = apps[draw(apps.count)]
      let n = draw(12)
      let preference = Preference(.format, topic: "line \(n)", statement: "Line \(n) option \(draw(2))")
      let record = memory.records.isEmpty ? nil : memory.records[draw(memory.records.count)]
      let change: Memory.Change
      let before = memory
      switch draw(12) {
      case 0:
        change = .say(preference, draw(2) == 0 ? .everywhere : .app(app))
      case 1:
        guard let record else { continue }
        deleted.insert(record.preference.statement)
        change = .delete(record.id)
      case 2:
        guard let record else { continue }
        change = .pin(record.id, !record.pinned)
      case 3:
        guard let record else { continue }
        change = .used([record.id])
      case 4:
        guard let record else { continue }
        change = .edit(record.id, statement: preference.statement,
                       scope: draw(2) == 0 ? .everywhere : .app(app))
      default:
        change = correction(preference, in: app)
      }
      let result = memory.apply(change, at: date, calendar: calendar())
      if case let .say(value, scope, _) = change {
        #expect(result.changeID != nil)
        #expect(memory.records.contains {
          $0.preference == value && $0.scope == scope && $0.status == .active && $0.origin == .said
        })
      }
      let active = memory.records.filter { $0.status == .active }
      for row in active {
        #expect(active.filter {
          $0.scope == row.scope && $0.preference.topic == row.preference.topic
            && $0.preference.kind == row.preference.kind
        }.count == 1)
      }
      #expect(memory.isValid)
      let matches = memory.selected(for: app, types: [.format], at: date, calendar: calendar())
      #expect(matches.count <= 15)
      #expect(Set(matches.map(\.id)).count == matches.count)
      for match in matches {
        let winner = try #require(memory.records.first { $0.id == match.id })
        #expect(winner.status == .active)
        #expect(winner.scope == .app(app) || winner.scope == .everywhere)
        #expect(match.kind == .format)
      }
      for item in memory.records where item.origin == .learnt {
        if deleted.contains(item.preference.statement) {
          #expect(before.records.contains {
            $0.id == item.id && $0.scope == item.scope && $0.preference == item.preference
          })
        }
        let sessions = Set(item.evidence.map(\.sessionID))
        #expect(sessions.count == item.evidence.count)
        if item.status == .active {
          #expect(sessions.count >= 3)
          #expect(Set(item.evidence.map { calendar().startOfDay(for: $0.date) }).count >= 2)
        }
      }
    }
  }
}

extension CommandMemoryTests {
  @Test func forgottenCorrectionStillSuspendsItsOpposite() throws {
    var memory = Memory()
    memory.apply(.say(long, .app(first)), at: start, calendar: calendar())
    let id = try #require(memory.records.first?.id)
    memory.apply(.delete(id), at: start, calendar: calendar())
    teach(&memory, brief, in: first)
    memory.apply(correction(long, in: first), at: start + day, calendar: calendar())
    #expect(memory.records.map(\.status) == [.suspended])
    #expect(memory.records.first?.preference == brief)
    #expect(!memory.markdown().contains(long.statement))
  }

  @Test func confirmingLocalExceptionDoesNotContradictTheDefault() {
    var memory = Memory()
    teach(&memory, long, in: "test.third")
    teach(&memory, brief, in: first)
    teach(&memory, brief, in: second)
    memory.apply(correction(long, in: "test.third"), at: start + day * 2, calendar: calendar())
    for app in [first, second, "test.third"] {
      let matches = memory.selected(for: app, types: [.style], at: start + day * 2, calendar: calendar())
      #expect(matches.map(\.statement) == [app == "test.third" ? long.statement : brief.statement])
    }
  }

  @Test(arguments: [false, true])
  func freshVotesCanRestoreAnActivePreference(suspended: Bool) {
    var memory = Memory()
    teach(&memory, brief, in: first)
    if suspended {
      memory.apply(correction(long, in: first), at: start + day, calendar: calendar())
      var expired = memory
      expired.expire(at: start + day * 92, calendar: calendar())
      #expect(expired.records.map(\.status) == [.dormant])
    } else {
      memory.expire(at: start + day * 92, calendar: calendar())
      #expect(memory.records.map(\.status) == [.dormant])
    }
    let base = start + day * (suspended ? 2 : 93)
    for offset in [0.0, day] {
      memory.apply(correction(brief, in: first), at: base + offset, calendar: calendar())
      #expect(memory.records.first?.status == .candidate)
    }
    memory.apply(correction(brief, in: first), at: base + day, calendar: calendar())
    #expect(memory.records.map(\.status) == [.active])
    #expect(memory.records.first?.evidence.count == 3)
  }

  @Test func caseSpacingAndLateResultsDoNotLoseVotes() throws {
    var memory = Memory()
    let variant = Preference(.style, topic: " LENGTH ", statement: " KEEP   it Short ")
    memory.apply(correction(brief, in: first), at: start, calendar: calendar())
    let id = try #require(memory.records.first?.id)
    memory.apply(.pin(id, true), at: start + day + 3, calendar: calendar())
    memory.apply(correction(variant, in: first), at: start + day, calendar: calendar())
    memory.apply(correction(brief, in: first, pastedAt: start + 1),
                 at: start + day + 4, calendar: calendar())
    #expect(memory.records.map(\.status) == [.active])
    #expect(memory.records.first?.evidence.map(\.date) == [start, start + 1, start + day])
    memory.apply(.pin(id, false), at: start + day + 6, calendar: calendar())
    memory.apply(correction(long, in: first, pastedAt: start + day + 5),
                 at: start + day + 7, calendar: calendar())
    #expect(memory.records.first { $0.id == id }?.status == .suspended)
  }

  @Test func lateVoteCanSupplyTheSecondDayAtTheEvidenceLimit() {
    var memory = Memory()
    let now = start + day
    for _ in 0..<32 {
      memory.apply(correction(brief, in: first), at: now, calendar: calendar())
    }
    #expect(memory.records.first?.status == .candidate)
    memory.apply(correction(brief, in: first, pastedAt: start), at: now, calendar: calendar())
    #expect(memory.records.first?.status == .active)
    #expect(memory.records.first?.evidence.count == 32)
    #expect(memory.records.first?.evidence.first?.date == start)
  }

  @Test func correctedClockRestoresUnexpiredRecords() {
    var memory = Memory()
    teach(&memory, brief, in: first)
    memory.expire(at: start + day * 150, calendar: calendar())
    #expect(memory.records.first?.status == .dormant)
    let now = start + day * 2
    #expect(memory.selected(for: first, types: [.style], at: now, calendar: calendar()).count == 1)
    memory.expire(at: now, calendar: calendar())
    #expect(memory.records.first?.status == .active)
    memory.apply(correction(long, in: first), at: now, calendar: calendar())
    #expect(memory.records.first?.status == .suspended)
  }

  @Test func repeatKeepsPinAndDeleteTargetsOneApp() throws {
    var memory = Memory()
    for app in [first, second] {
      memory.apply(.say(brief, .app(app)), at: start, calendar: calendar())
    }
    let id = try #require(memory.records.first?.id)
    memory.apply(.pin(id, true), at: start, calendar: calendar())
    memory.apply(.say(brief, .app(first)), at: start + day, calendar: calendar())
    let repeated = try #require(memory.records.first { $0.scope == .app(first) })
    #expect(repeated.pinned)
    memory.apply(.delete(repeated.id), at: start + day, calendar: calendar())
    #expect(memory.records.map(\.scope) == [.app(second)])
  }

  @Test(arguments: [false, true])
  func mixedOriginsWidenInEitherOrder(sayFirst: Bool) {
    var memory = Memory()
    if !sayFirst { teach(&memory, brief, in: second) }
    memory.apply(.say(brief, .app(first)), at: start + day, calendar: calendar())
    if sayFirst { teach(&memory, brief, in: second, dayNumber: 1) }
    #expect(memory.records.contains { $0.scope == .everywhere && $0.status == .active })
    #expect(memory.isValid)
  }

  @Test func selectionHonoursOriginBeforeScopeAndRanksSaidFirst() {
    var memory = Memory()
    teach(&memory, brief, in: first)
    let extra = Preference(.format, topic: "layout", statement: "Use bullets")
    teach(&memory, extra, in: first)
    memory.apply(.say(long, .everywhere), at: start + day, calendar: calendar())
    let selected = memory.selected(for: first, types: [.format, .style],
                                   at: start + day, calendar: calendar())
    #expect(memory.records.filter { $0.status == .active }.count == 3)
    #expect(selected.map(\.statement) == [long.statement, extra.statement])
  }

  @Test func boundedRecordsAndInvalidFiles() throws {
    var memory = Memory()
    for value in [Preference(.style, topic: String(repeating: "a", count: 97), statement: "short"),
                  Preference(.style, topic: "a", statement: String(repeating: "b", count: 513))] {
      let said = memory.apply(.say(value, .everywhere), at: start, calendar: calendar())
      let learnt = memory.apply(correction(value, in: first), at: start, calendar: calendar())
      #expect(said == .invalid)
      #expect(learnt == .invalid)
    }
    for i in 0...256 {
      let value = Preference(.format, topic: "row \(i)", statement: "item \(i)")
      memory.apply(.say(value, .everywhere), at: start, calendar: calendar())
    }
    #expect(memory.records.count == 256)
    #expect(memory.isValid)
    let encoded = try JSONEncoder().encode(memory)
    var json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    let rows = try #require(json["records"] as? [[String: Any]])
    var bad = rows[0]
    bad["origin"] = "learnt"
    for broken in [[bad], [rows[0], rows[0]], rows + [rows[0]]] {
      json["records"] = broken
      let data = try JSONSerialization.data(withJSONObject: json)
      #expect(try !JSONDecoder().decode(Memory.self, from: data).isValid)
    }
  }
}

extension CommandMemoryTests {
  @Test func correctingAnExceptionPreservesTheEverywhereRow() throws {
    var memory = Memory()
    let third = "test.third"
    teach(&memory, long, in: third)
    teach(&memory, brief, in: first)
    teach(&memory, brief, in: second)
    let original = try #require(memory.records.first { $0.scope == .everywhere })
    memory.apply(correction(brief, in: third), at: start + 2 * day, calendar: calendar())
    #expect(memory.records.contains(original))
    #expect(memory.records.first { $0.scope == .app(third) }?.status == .suspended)
    for app in [first, second, third] {
      let matches = memory.selected(for: app, types: [.style], at: start + 2 * day, calendar: calendar())
      #expect(matches.map(\.id) == [original.id])
    }
  }

  @Test func onlyLastCorrectionPerTopicCounts() {
    var memory = Memory()
    teach(&memory, brief, in: first)
    let before = memory
    let format = Preference(.format, topic: "length", statement: "Use bullets")
    let changes = Memory.learningChanges(sessionID: UUID(), bundleID: first, pasted: true, inputs: [
      .correction(.init(preference: long, words: "Longer")),
      .correction(.init(preference: format, words: "Use bullets")),
      .correction(.init(preference: brief, words: "No, shorter")),
      .dictated("Longer")
    ])
    #expect(changes.count == 2)
    for change in changes { memory.apply(change, at: start + 2 * day, calendar: calendar()) }
    #expect(memory.records.filter { $0.preference.kind == .style } == before.records)
    #expect(memory.records.last?.preference == format)
  }

  @Test func forgottenStatementCannotWidenThroughAnExistingApp() throws {
    var memory = Memory()
    teach(&memory, brief, in: first)
    // An independent instruction with a different topic label has the same fingerprint.
    let alias = Preference(.style, topic: "size", statement: brief.statement)
    memory.apply(.say(alias, .app(second)), at: start + day, calendar: calendar())
    let id = try #require(memory.records.first { $0.preference == alias }?.id)
    memory.apply(.delete(id), at: start + day, calendar: calendar())
    memory.apply(.say(brief, .app(second)), at: start + day, calendar: calendar())
    #expect(!memory.records.contains { $0.scope == .everywhere })
    memory.apply(.say(brief, .everywhere), at: start + day, calendar: calendar())
    #expect(memory.records.contains { $0.scope == .everywhere && $0.origin == .said })
  }

  @Test func admissionPrefersOldCandidatesThenDormantLearning() throws {
    var memory = Memory()
    teach(&memory, brief, in: first)
    let now = start + 92 * day
    let rows = (0..<259).map { Preference(.format, topic: "row \($0)", statement: "value \($0)") }
    for i in 0..<3 {
      memory.apply(correction(rows[i], in: first), at: now + Double(i), calendar: calendar())
    }
    let id = try #require(memory.records.first { $0.preference == rows[0] }?.id)
    memory.apply(.pin(id, true), at: now + 3, calendar: calendar())
    for i in 3..<255 {
      memory.apply(.say(rows[i], .everywhere), at: now + 4, calendar: calendar())
    }
    #expect(memory.records.count == 256)
    for (i, evicted) in [rows[1], rows[2], brief].enumerated() {
      let new = rows[255 + i]
      memory.apply(.say(new, .everywhere), at: now + 5, calendar: calendar())
      #expect(memory.records.contains { $0.preference == new && $0.status == .active })
      #expect(!memory.records.contains { $0.preference == evicted })
      #expect(memory.records.contains { $0.id == id && $0.pinned })
    }
    let before = memory
    let result = memory.apply(.say(rows[258], .everywhere), at: now + 6, calendar: calendar())
    #expect(result == .full)
    #expect(memory == before)
  }

  @Test func dormantLearningHasAnEndAndPinProtectsIt() throws {
    var memory = Memory()
    teach(&memory, brief, in: first)
    teach(&memory, long, in: second)
    let id = try #require(memory.records.first { $0.preference == long }?.id)
    memory.apply(.pin(id, true), at: start + day, calendar: calendar())
    let saved = start + 181 * day
    memory.expire(at: saved, calendar: calendar())
    #expect(memory.records.first?.status == .dormant)
    memory.expire(at: saved + 90 * day - 1, calendar: calendar())
    #expect(memory.records.count == 2)
    memory.expire(at: saved + 90 * day, calendar: calendar())
    #expect(memory.records.map(\.id) == [id])
  }

  /// Back after half a year: pinning or keeping one row must not remove the others.
  @Test(arguments: [181, 400])
  func severalRowsCanBeKeptAfterALongAbsence(days: Int) throws {
    var memory = Memory()
    let rows = (0..<4).map { Preference(.format, topic: "row \($0)", statement: "value \($0)") }
    for row in rows { teach(&memory, row, in: first) }
    let back = start + Double(days) * day
    memory.expire(at: back, calendar: calendar())
    #expect(memory.records.map(\.status) == Array(repeating: .dormant, count: 4))
    let ids = memory.records.map(\.id)
    memory.apply(.pin(ids[0], true), at: back + 60, calendar: calendar())
    memory.apply(.pin(ids[1], true), at: back + day, calendar: calendar())
    memory.apply(.say(rows[2], .app(first), id: ids[2]), at: back + 89 * day, calendar: calendar())
    #expect(memory.records.count == 4)
    #expect(Set(memory.records.filter { $0.status == .active }.map(\.id)) == Set(ids[0...2]))
    #expect(memory.records.first { $0.id == ids[3] }?.removalDate(calendar: calendar())
      == back + 90 * day)
    memory.expire(at: back + 90 * day, calendar: calendar())
    #expect(Set(memory.records.map(\.id)) == Set(ids[0...2]))
  }

  @Test func clockJumpCannotEvictANewlyDormantDefaultAtCapacity() throws {
    var memory = Memory()
    teach(&memory, brief, in: first)
    let id = try #require(memory.records.first?.id)
    for i in 0..<255 {
      let value = Preference(.format, topic: "row \(i)", statement: "value \(i)")
      memory.apply(.say(value, .everywhere), at: start + day, calendar: calendar())
    }
    let result = memory.apply(.say(long, .app(second)), at: start + 400 * day, calendar: calendar())
    #expect(result == .full)
    #expect(memory.records.first { $0.id == id }?.status == .dormant)
    memory.expire(at: start + 2 * day, calendar: calendar())
    #expect(memory.records.first { $0.id == id }?.status == .active)
  }

  @Test func conflictingPinAndClockRollbackCannotCreateTwoWinners() throws {
    var memory = Memory()
    teach(&memory, brief, in: first)
    let old = try #require(memory.records.first?.id)
    teach(&memory, long, in: first, dayNumber: 92)
    let result = memory.apply(.pin(old, true), at: start + 94 * day, calendar: calendar())
    #expect(result == .occupied)
    memory.expire(at: start + 3 * day, calendar: calendar())
    #expect(memory.records.filter { $0.status == .active }.map(\.preference) == [long])
    #expect(memory.isValid)
  }
}

extension CommandMemoryTests {
  /// Between local corrections, disagree in one randomly chosen app using the default.
  /// No other app should lose its preference until a second app disagrees.
  @Test func seededCorrectionsStayWithinTheException() throws {
    var memory = Memory()
    let apps = (0..<8).map { "test.editor.\($0)" }
    let base = start + day
    let third = Preference(.style, topic: "length", statement: "Use one sentence")
    // Establish the exception rows independently before promoting a different default.
    for (index, app) in apps.enumerated() {
      let value = Preference(.style, topic: "length", statement: "Use \(index + 2) lines")
      teach(&memory, value, in: app)
    }
    teach(&memory, brief, in: first)
    teach(&memory, brief, in: second)
    let original = try #require(memory.records.first { $0.scope == .everywhere })
    var seed: UInt64 = 233
    func draw(_ count: Int) -> Int {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1
      return Int((seed >> 32) % UInt64(count))
    }
    func selected(_ app: String) -> [Memory.Match] {
      memory.selected(for: app, types: [.style], at: base, calendar: calendar())
    }
    for _ in 0..<100 {
      let app = apps[draw(apps.count)]
      let before = (apps + [first, second]).map(selected)
      let current = try #require(selected(app).first)
      let value = current.id == original.id ? brief : [brief, long, third][draw(3)]
      memory.apply(correction(value, in: app), at: base, calendar: calendar())
      #expect(memory.records.contains(original))
      let saved = memory
      let dissenting = [first, second][draw(2)]
      let count = 1 + draw(4)
      for _ in 0..<count {
        memory.apply(correction([long, third][draw(2)], in: dissenting), at: base, calendar: calendar())
        #expect(selected(dissenting).isEmpty)
        #expect(memory.isValid)
      }
      for other in apps + [first, second] where other != dissenting {
        #expect(selected(other) == saved.selected(for: other, types: [.style], at: base, calendar: calendar()))
      }
      memory = saved
      for (i, other) in (apps + [first, second]).enumerated() where other != app {
        #expect(selected(other) == before[i])
      }
    }
  }
}
