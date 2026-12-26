import Foundation
import CryptoKit

/// The caller supplies the observation time and calendar. Nothing here reads a clock or a file.
struct CommandMemory: Codable, Equatable, Sendable {
  enum Kind: String, Codable, Sendable {
    case style, format, spelling, vocabulary, appHabit
  }

  enum Scope: Codable, Hashable, Sendable {
    case app(String)
    case everywhere

    func includes(_ other: Scope) -> Bool { self == .everywhere || self == other }

    var isValid: Bool {
      guard case .app(let id) = self else { return true }
      return !id.isEmpty && id.utf8.count <= 255 && !id.contains(where: \.isWhitespace)
    }
  }

  struct Topic: Hashable {
    let kind: Kind
    let name: String
  }

  /// A topic identifies mutually exclusive choices within a kind, e.g. style / sign-off.
  struct Preference: Codable, Equatable, Sendable {
    let kind: Kind
    let topic: String
    let statement: String

    init(_ kind: Kind, topic: String, statement: String) {
      self.kind = kind
      self.topic = Self.normalise(topic)
      self.statement = statement.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalise(_ value: String) -> String {
      value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        .lowercased().precomposedStringWithCanonicalMapping
    }

    var isValid: Bool {
      !topic.isEmpty && topic.utf8.count <= 96 && statement.utf8.count <= 512
        && !statement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var key: Topic { Topic(kind: kind, name: topic) }

    func sameTopic(as other: Self) -> Bool { key == other.key }

    func matches(_ other: Self) -> Bool {
      sameTopic(as: other) && Self.normalise(statement) == Self.normalise(other.statement)
    }

    // Ignore scope and topic labels so that retagging or changing app cannot undo a deletion.
    var fingerprint: Data {
      let key = kind.rawValue + "\n" + Self.normalise(statement)
      return Data(SHA256.hash(data: Data(key.utf8)))
    }
  }

  struct UserCorrection: Sendable {
    let preference: Preference
    let words: String
  }

  enum Input: Sendable {
    case screen(String), message(String), web(String), dictated(String), acceptance
    case correction(UserCorrection)
  }

  struct PastedCorrection: Sendable {
    let sessionID: UUID
    let bundleID: String
    let correction: UserCorrection
    let pastedAt: Date?
    fileprivate let recordID = UUID()

    fileprivate init(id: UUID, app: String, user: UserCorrection, date: Date?) {
      sessionID = id
      bundleID = app
      correction = user
      pastedAt = date
    }
  }

  /// The adapter labels the inputs. Only the user's corrections can reach the learner.
  static func learningChanges(sessionID: UUID, bundleID: String, pasted: Bool,
                              inputs: [Input], pastedAt: Date? = nil) -> [Change] {
    guard pasted else { return [] }
    var seen = Set<Topic>()
    var changes: [Change] = []
    for case .correction(let user) in inputs.reversed() where seen.insert(user.preference.key).inserted {
      changes.append(.learn(.init(id: sessionID, app: bundleID, user: user, date: pastedAt)))
    }
    return changes.reversed()
  }

  struct Evidence: Codable, Equatable, Sendable {
    let sessionID: UUID
    let date: Date
    let bundleID: String
    let excerpt: String

    fileprivate init?(_ paste: PastedCorrection, at now: Date) {
      let words = paste.correction.words.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !words.isEmpty, Scope.app(paste.bundleID).isValid else { return nil }
      sessionID = paste.sessionID
      bundleID = paste.bundleID
      date = min(paste.pastedAt ?? now, now)
      excerpt = String(words.prefix(120))
      guard excerpt.utf8.count <= 1024 else { return nil }
    }
  }

  struct Record: Codable, Equatable, Identifiable, Sendable {
    enum Origin: String, Codable, Sendable { case said, learnt }
    enum Status: String, Codable, Sendable { case candidate, active, suspended, dormant }

    let id: UUID
    var preference: Preference
    var scope: Scope
    // A second distinct disagreement suspends the whole default.
    var exceptedApp: String?
    var origin: Origin
    var status: Status
    var pinned = false
    var evidence: [Evidence] = []
    let created: Date
    var changed: Date
    var lastUsed: Date?
    var beforeDormancy: Status?
    var activated: Date?

    func covers(_ app: String) -> Bool {
      scope.includes(.app(app)) && exceptedApp != app
    }

    mutating func mergeSupport(from other: Self) {
      pinned = pinned || other.pinned
      guard preference.matches(other.preference) else { return }
      var sessions = Set(evidence.map(\.sessionID))
      let extra = other.evidence.filter { sessions.insert($0.sessionID).inserted }
      evidence = Array((evidence + extra).sorted { $0.date < $1.date }.suffix(64))
    }

    var lastActivity: Date {
      max(lastUsed ?? created, activated ?? evidence.last?.date ?? created)
    }

    func currentStatus(at now: Date, calendar: Calendar) -> Status {
      if !pinned, let limit = calendar.date(byAdding: .day, value: 90, to: lastActivity),
         now.isOnOrAfter(limit) { return .dormant }
      return beforeDormancy ?? status
    }

    /// When an unused learnt row can be removed: 90 days without a vote for a candidate, or 90
    /// days after it was saved as dormant. Saving dormancy is a dormant row's last change.
    func removalDate(calendar: Calendar) -> Date? {
      guard origin == .learnt, !pinned, status == .candidate || status == .dormant else { return nil }
      return calendar.date(byAdding: .day, value: 90, to: status == .candidate ? lastActivity : changed)
    }

    func outranks(_ other: Self) -> Bool {
      // On clock rollback, a dormant row cannot displace its active replacement.
      if scope == other.scope && status != other.status { return status == .active }
      if origin != other.origin { return origin == .said }
      return scope != .everywhere && other.scope == .everywhere
    }
  }

  enum Change: Sendable {
    case say(Preference, Scope, id: UUID = UUID())
    case learn(PastedCorrection)
    case used(Set<UUID>)
    case pin(UUID, Bool)
    case edit(UUID, statement: String, scope: Scope)
    case delete(UUID)
  }

  enum ChangeResult: Equatable, Sendable {
    case applied(UUID)
    case unchanged, invalid, occupied, full, missing

    var changeID: UUID? {
      if case .applied(let id) = self { return id }
      return nil
    }
  }

  private static let limit = 256
  private var version = 1
  private(set) var records: [Record] = []
  private var forgotten: Set<Data> = []

  var isValid: Bool {
    guard version == 1, records.count <= Self.limit,
          forgotten.allSatisfy({ $0.count == SHA256.Digest.byteCount }),
          Set(records.map(\.id)).count == records.count else { return false }
    var active: [Scope: Set<Topic>] = [:]
    return records.allSatisfy { record in
      if let app = record.exceptedApp {
        guard Scope.app(app).isValid, record.scope == .everywhere, record.origin == .learnt,
              (record.beforeDormancy ?? record.status) == .active else { return false }
      }
      if record.status == .active,
         !active[record.scope, default: []].insert(record.preference.key).inserted { return false }
      let votes = record.evidence
      guard record.scope.isValid, record.preference.isValid,
            record.beforeDormancy == nil || record.status == .dormant,
            votes.count <= 64, Set(votes.map(\.sessionID)).count == votes.count,
            votes.allSatisfy({ Scope.app($0.bundleID).isValid && record.scope.includes(.app($0.bundleID))
              && !$0.excerpt.isEmpty && $0.excerpt.count <= 120 && $0.excerpt.utf8.count <= 1024 })
      else { return false }
      if record.origin == .said { return record.status == .active || record.status == .dormant }
      return !votes.isEmpty && (record.status != .active || votes.count >= 3)
    }
  }

  /// Preview Add, including any inactive alternatives it would replace in the exact scope.
  func recordsReplaced(by preference: Preference, in scope: Scope) -> [Record] {
    records.filter { $0.scope == scope && $0.preference.sameTopic(as: preference) }
  }

  @discardableResult
  mutating func apply(_ change: Change, at now: Date, calendar: Calendar,
                      changeID: UUID = UUID()) -> ChangeResult {
    let previouslyDormant = records.count == Self.limit
      ? Set(records.filter { $0.status == .dormant }.map(\.id)) : []
    // Let the user revive a saved dormant row even if it is now old enough to prune.
    let reviving: UUID?
    if case .pin(let id, true) = change { reviving = id } else { reviving = nil }
    expire(at: now, calendar: calendar, preserving: reviving)
    let before = self
    switch change {
    case let .say(preference, scope, id):
      guard preference.isValid, scope.isValid else { return .invalid }
      let replaced = recordsReplaced(by: preference, in: scope)
      let old = replaced.first { $0.preference.matches(preference) }
      let ids = Set(replaced.map(\.id))
      records.removeAll { ids.contains($0.id) }
      guard !records.contains(where: { $0.id == id }) else {
        self = before
        return .invalid
      }
      guard makeRoomForInstruction(previouslyDormant: previouslyDormant) else { return .full }
      records.append(Record(id: id, preference: preference, scope: scope, origin: .said,
                            status: .active, pinned: old?.pinned ?? false, created: now, changed: now))
      clearException(for: preference, in: scope, at: now)
      widen(preference, at: now)
    case let .edit(id, statement, scope):
      guard let i = records.firstIndex(where: { $0.id == id }) else { return .missing }
      let old = records[i].preference
      let value = Preference(old.kind, topic: old.topic, statement: statement)
      guard value.isValid, scope.isValid else { return .invalid }
      guard value != old || records[i].scope != scope || records[i].exceptedApp != nil
      else { return .unchanged }
      if let j = activeIndex(for: value, in: scope, excluding: id) {
        guard scope == .everywhere, records[j].preference.matches(value) else { return .occupied }
        // Keep the destination identity and only supporting, distinct votes.
        let source = records[i]
        records[j].mergeSupport(from: source)
        records[j].exceptedApp = nil
        records[j].origin = .said
        records[j].changed = now
        records[j].activated = now
        records.remove(at: i)
      } else {
        records[i].evidence.removeAll { !value.matches(old) || !scope.includes(.app($0.bundleID)) }
        records[i].preference = value
        records[i].scope = scope
        records[i].exceptedApp = nil
        records[i].origin = .said
        records[i].status = .active
        records[i].beforeDormancy = nil
        records[i].activated = now
        records[i].changed = now
      }
      clearException(for: value, in: scope, at: now)
    case .learn(let paste):
      return learn(paste, at: now, calendar: calendar, changeID: changeID)
    case .used(let ids):
      for i in records.indices where ids.contains(records[i].id) && records[i].status == .active {
        records[i].lastUsed = max(now, records[i].lastUsed ?? records[i].created)
      }
    case let .pin(id, pinned):
      guard let i = records.firstIndex(where: { $0.id == id }) else { return .missing }
      guard records[i].pinned != pinned else { return .unchanged }
      let row = records[i]
      if pinned, row.status == .dormant,
         activeIndex(for: row.preference, in: row.scope, excluding: id) != nil { return .occupied }
      records[i].pinned = pinned
      records[i].changed = max(row.changed, now)
      updateStatus(at: i, now: now, calendar: calendar)
    case .delete(let id):
      guard let i = records.firstIndex(where: { $0.id == id }) else { return .missing }
      forgotten.insert(records.remove(at: i).preference.fingerprint)
    }
    return self == before ? .unchanged : .applied(changeID)
  }

  private mutating func clearException(for preference: Preference, in scope: Scope, at now: Date) {
    guard case .app(let app) = scope else { return }
    for i in records.indices where records[i].exceptedApp == app && records[i].preference.matches(preference) {
      records[i].exceptedApp = nil
      // A dormant row's time to go counts from when it was saved as dormant.
      if records[i].status != .dormant { records[i].changed = now }
    }
  }

  private func activeIndex(for preference: Preference, in scope: Scope, excluding id: UUID) -> Int? {
    records.firstIndex {
      $0.id != id && $0.scope == scope && $0.status == .active && $0.preference.sameTopic(as: preference)
    }
  }

  private mutating func makeRoomForInstruction(previouslyDormant: Set<UUID>) -> Bool {
    guard records.count == Self.limit else { return true }
    for status in [Record.Status.candidate, .dormant] {
      let eligible = records.indices.filter { index in
        let row = records[index]
        return row.status == status && row.origin == .learnt && !row.pinned
          && (status != .dormant || previouslyDormant.contains(row.id))
      }
      if let i = eligible.min(by: { records[$0].created < records[$1].created }) {
        records.remove(at: i)
        return true
      }
    }
    return false
  }

  mutating func expire(at now: Date, calendar: Calendar, preserving id: UUID? = nil) {
    for i in records.indices.reversed() {
      let row = records[i]
      // Check the saved status first. A long absence must not skip the dormant stage.
      if row.id != id, let end = row.removalDate(calendar: calendar), now.isOnOrAfter(end) {
        records.remove(at: i)
        continue
      }
      updateStatus(at: i, now: now, calendar: calendar)
    }
  }

  private mutating func updateStatus(at i: Int, now: Date, calendar: Calendar) {
    let row = records[i]
    let status = row.currentStatus(at: now, calendar: calendar)
    guard row.status != status else { return }
    if status == .active,
       activeIndex(for: row.preference, in: row.scope, excluding: row.id) != nil { return }
    records[i].beforeDormancy = status == .dormant ? row.status : nil
    records[i].status = status
    records[i].changed = now
  }

  private mutating func learn(_ paste: PastedCorrection, at now: Date, calendar: Calendar,
                              changeID: UUID) -> ChangeResult {
    let preference = paste.correction.preference
    let scope = Scope.app(paste.bundleID)
    guard preference.isValid, let vote = Evidence(paste, at: now),
          let cutoff = calendar.date(byAdding: .day, value: -30, to: now) else { return .invalid }
    guard vote.date.isOnOrAfter(cutoff),
          !records.contains(where: {
            $0.preference.matches(preference) && $0.evidence.contains { $0.sessionID == vote.sessionID }
          }) else { return .unchanged }

    let effective = records.filter {
      $0.status == .active && $0.covers(paste.bundleID) && $0.preference.sameTopic(as: preference)
    }.sorted { $0.outranks($1) }.first
    if effective?.origin == .said || effective?.preference.matches(preference) == true {
      return .unchanged
    }
    let count = records.count
    records.removeAll {
      $0.scope == scope && $0.status == .candidate && $0.preference.sameTopic(as: preference)
        && !$0.preference.matches(preference)
    }
    if let effective, let i = records.firstIndex(where: { $0.id == effective.id }) {
      if effective.scope == .everywhere && effective.exceptedApp == nil {
        records[i].exceptedApp = paste.bundleID
      } else {
        records[i].exceptedApp = nil
        records[i].status = .suspended
      }
      records[i].changed = now
      // Removing an exception may reveal a wider default. Do not spend the same vote twice.
      if records.contains(where: {
        $0.status == .active && $0.covers(paste.bundleID) && $0.preference.sameTopic(as: preference)
      }) { return .applied(changeID) }
    }
    let contradicted = effective != nil || records.count != count
    guard !forgotten.contains(preference.fingerprint) else {
      return contradicted ? .applied(changeID) : .unchanged
    }
    var candidate = Record(id: paste.recordID, preference: preference, scope: scope,
                           origin: .learnt, status: .candidate, created: now, changed: now)
    if let i = records.firstIndex(where: {
      $0.origin == .learnt && $0.status != .active && $0.scope.includes(scope)
        && $0.preference.matches(preference)
    }) {
      let previous = records.remove(at: i)
      if previous.status == .candidate {
        candidate = previous
        candidate.evidence.removeAll { $0.date < cutoff }
      } else {
        candidate.pinned = previous.pinned
      }
    }
    guard records.count < Self.limit else { return contradicted ? .applied(changeID) : .full }
    // Keep the incoming vote even when it arrived late and supplies the second day.
    candidate.evidence = Array(candidate.evidence.suffix(31))
    candidate.evidence.append(vote)
    candidate.evidence.sort { $0.date < $1.date }
    candidate.changed = max(now, candidate.changed)
    let votes = candidate.evidence.filter { $0.date.isOnOrBefore(now) }
    if votes.count >= 3, votes.contains(where: { !calendar.isDate($0.date, inSameDayAs: vote.date) }) {
      if let i = records.firstIndex(where: {
        $0.status == .active && $0.exceptedApp == paste.bundleID && $0.preference.matches(preference)
      }) {
        records[i].mergeSupport(from: candidate)
        records[i].exceptedApp = nil
        records[i].activated = now
        records[i].changed = now
        return .applied(changeID)
      }
      candidate.status = .active
      candidate.activated = now
    }
    records.append(candidate)
    if candidate.status == .active { widen(preference, at: now) }
    return .applied(changeID)
  }

  /// Keep an explicit app instruction local. Widen only the learnt default.
  private mutating func widen(_ preference: Preference, at now: Date) {
    guard !forgotten.contains(preference.fingerprint) else { return }
    let matching = records.filter { $0.preference.matches(preference) }
    let apps = matching.filter { $0.status == .active && $0.scope != .everywhere }
    guard apps.count >= 2, !matching.contains(where: { $0.status == .suspended }),
          let learnt = apps.first(where: { $0.origin == .learnt }),
          !records.contains(where: {
            $0.scope == .everywhere && $0.status == .active && $0.preference.sameTopic(as: preference)
          }) else { return }
    var result = learnt
    result.scope = .everywhere
    result.changed = now
    result.activated = now
    let sources = apps.filter { $0.origin == .learnt }
    result.pinned = sources.contains { $0.pinned }
    result.evidence = Array(sources.flatMap(\.evidence).sorted { $0.date < $1.date }.suffix(64))
    records.removeAll { $0.origin == .learnt && $0.preference.matches(preference) }
    records.append(result)
  }

  struct Match: Equatable, Sendable {
    let id: UUID
    let kind: Kind
    let statement: String
  }

  func selected(for bundleID: String, types: Set<Kind>, at now: Date, calendar: Calendar) -> [Match] {
    var winners: [Kind: [String: Record]] = [:]
    for record in records where record.covers(bundleID)
      && types.contains(record.preference.kind)
      && record.currentStatus(at: now, calendar: calendar) == .active {
      let key = record.preference
      if let old = winners[key.kind]?[key.topic], !record.outranks(old) { continue }
      winners[key.kind, default: [:]][key.topic] = record
    }
    return winners.values.flatMap { $0.values }.sorted { a, b in
      if a.pinned != b.pinned { return a.pinned }
      if a.origin != b.origin { return a.origin == .said }
      if a.scope != b.scope { return a.scope != .everywhere }
      if a.preference.kind != b.preference.kind {
        return a.preference.kind.rawValue < b.preference.kind.rawValue
      }
      return a.preference.topic < b.preference.topic
    }.prefix(15).map { Match(id: $0.id, kind: $0.preference.kind, statement: $0.preference.statement) }
  }
}
