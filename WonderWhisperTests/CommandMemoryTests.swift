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

  func correction(_ preference: Preference, in app: String, session: UUID = UUID()) -> Memory.Change {
    .learn(.init(sessionID: session, bundleID: app,
                 correction: .init(preference: preference, words: "Please change the length")))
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

  @Test func promotionNeedsTwoIndependentAppsAndAContradictionSuspendsEverywhere() {
    var memory = Memory()
    teach(&memory, brief, in: first)
    for _ in 0..<2 {
      memory.apply(correction(brief, in: second), at: start + day, calendar: calendar())
    }
    #expect(memory.selected(for: second, types: [.style], at: start + day, calendar: calendar()).isEmpty)
    memory.apply(correction(brief, in: second), at: start + day * 2, calendar: calendar())
    #expect(memory.records.map(\.scope) == [.everywhere])
    #expect(memory.records.first?.evidence.count == 6)
    memory.apply(correction(long, in: "test.third"), at: start + 3 * day, calendar: calendar())
    #expect(memory.records.first { $0.preference == brief }?.status == .suspended)
    #expect(memory.selected(for: first, types: [.style], at: start + 3 * day, calendar: calendar()).isEmpty)
  }

  @Test func contradictionDuringLearningAndExplicitPriority() {
    var memory = Memory()
    let now = start + day
    memory.apply(correction(brief, in: first), at: start, calendar: calendar())
    memory.apply(correction(long, in: first), at: start, calendar: calendar())
    teach(&memory, brief, in: first)
    #expect(memory.records.first { $0.preference == brief }?.status == .suspended)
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
    memory.apply(.learn(.init(sessionID: UUID(), bundleID: first, correction: empty)),
                 at: start, calendar: calendar())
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
      switch draw(10) {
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
      default:
        change = correction(preference, in: app)
      }
      memory.apply(change, at: date, calendar: calendar())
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
        #expect(!deleted.contains(item.preference.statement))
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
