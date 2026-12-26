import Foundation
import CryptoKit

/// The caller supplies the observation time and calendar. Nothing here reads a clock or a file.
struct CommandMemory: Codable, Equatable, Sendable {
  enum Kind: String, Codable, Sendable {
    case style, format, spelling, vocabulary, appHabit
  }

  enum Scope: Codable, Equatable, Sendable {
    case app(String)
    case everywhere

    func includes(_ other: Scope) -> Bool { self == .everywhere || self == other }
  }

  /// A topic identifies mutually exclusive choices within a kind, e.g. style / sign-off.
  /// The caller supplies a consistent statement for equivalent corrections.
  struct Preference: Codable, Equatable, Sendable {
    let kind: Kind
    let topic: String
    let statement: String

    init(_ kind: Kind, topic: String, statement: String) {
      self.kind = kind
      self.topic = topic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      self.statement = statement.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    fileprivate func sameTopic(as other: Self) -> Bool { kind == other.kind && topic == other.topic }

    // Ignore scope and topic labels so that retagging or changing app cannot undo a deletion.
    fileprivate var fingerprint: Data {
      let words = statement.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      let key = kind.rawValue + "\n" + words.lowercased().precomposedStringWithCanonicalMapping
      return Data(SHA256.hash(data: Data(key.utf8)))
    }
  }

  struct UserCorrection: Sendable {
    let preference: Preference
    let words: String
  }

  /// Only the adapter for a completed paste should construct this. There is deliberately
  /// no draft, context, transcript or optional correction in this interface.
  struct PastedCorrection: Sendable {
    let sessionID: UUID
    let bundleID: String
    let correction: UserCorrection
    let recordID = UUID()
  }

  struct Evidence: Codable, Equatable, Sendable {
    let sessionID: UUID
    let date: Date
    let bundleID: String
    let excerpt: String

    fileprivate init?(_ paste: PastedCorrection, at date: Date) {
      let words = paste.correction.words.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !words.isEmpty, !paste.bundleID.isEmpty else { return nil }
      sessionID = paste.sessionID
      bundleID = paste.bundleID
      self.date = date
      excerpt = String(words.prefix(120))
    }
  }

  struct Record: Codable, Equatable, Identifiable, Sendable {
    enum Origin: String, Codable, Sendable { case said, learnt }
    enum Status: String, Codable, Sendable { case candidate, active, suspended, dormant }

    let id: UUID
    let preference: Preference
    var scope: Scope
    let origin: Origin
    var status: Status
    var pinned = false
    var evidence: [Evidence] = []
    let created: Date
    var changed: Date
    var lastUsed: Date?

    fileprivate func unused(at now: Date, calendar: Calendar) -> Bool {
      let since = lastUsed ?? evidence.last?.date ?? created
      guard !pinned, let limit = calendar.date(byAdding: .day, value: 90, to: since) else {
        return false
      }
      return now.isOnOrAfter(limit)
    }
  }

  enum Change: Sendable {
    case say(Preference, Scope, id: UUID = UUID())
    case learn(PastedCorrection)
    case used(Set<UUID>)
    case pin(UUID, Bool)
    case delete(UUID)
  }

  private var version = 1
  private(set) var records: [Record] = []
  private var forgotten: Set<Data> = []

  /// Reject broken identities and impossible provenance even when the JSON still decodes.
  var isValid: Bool {
    guard version == 1, forgotten.allSatisfy({ $0.count == SHA256.Digest.byteCount }),
          Set(records.map(\.id)).count == records.count else { return false }
    return records.allSatisfy { record in
      guard record.scope != .app(""), !record.preference.topic.isEmpty,
            !record.preference.statement.isEmpty else { return false }
      if record.origin == .said { return record.evidence.isEmpty }
      let votes = record.evidence
      return !votes.isEmpty && Set(votes.map(\.sessionID)).count == votes.count
        && votes.allSatisfy { !$0.bundleID.isEmpty && !$0.excerpt.isEmpty
          && record.scope.includes(.app($0.bundleID)) }
        && (record.status != .active || votes.count >= 3)
    }
  }

  /// Return whether the request itself changed anything, independent of automatic expiry.
  @discardableResult
  mutating func apply(_ change: Change, at now: Date, calendar: Calendar) -> Bool {
    expire(at: now, calendar: calendar)
    let before = self
    switch change {
    case let .say(preference, scope, id):
      guard !preference.topic.isEmpty, !preference.statement.isEmpty, scope != .app("") else {
        return false
      }
      // An app instruction can override a wider one without changing other apps.
      records.removeAll {
        $0.scope == scope && $0.preference.sameTopic(as: preference)
          && ($0.origin == .said || $0.preference == preference)
      }
      for i in records.indices where scope.includes(records[i].scope)
        && records[i].origin == .learnt && records[i].preference.sameTopic(as: preference)
        && records[i].preference != preference {
        records[i].status = .suspended
        records[i].changed = max(now, records[i].changed)
      }
      records.append(Record(id: id, preference: preference, scope: scope, origin: .said,
                            status: .active, created: now, changed: now))
    case .learn(let paste):
      learn(paste, at: now, calendar: calendar)
    case .used(let ids):
      for i in records.indices where ids.contains(records[i].id) && records[i].status == .active {
        records[i].lastUsed = max(now, records[i].lastUsed ?? records[i].created)
      }
    case let .pin(id, pinned):
      guard let i = records.firstIndex(where: { $0.id == id }), records[i].pinned != pinned else {
        return false
      }
      records[i].pinned = pinned
      records[i].changed = max(records[i].changed, now)
      expire(at: now, calendar: calendar)
    case .delete(let id):
      guard let record = records.first(where: { $0.id == id }) else { return false }
      let key = record.preference.fingerprint
      forgotten.insert(key)
      records.removeAll { $0.preference.fingerprint == key }
    }
    return self != before
  }

  mutating func expire(at now: Date, calendar: Calendar) {
    for i in records.indices where records[i].status == .active || records[i].status == .candidate {
      if records[i].unused(at: now, calendar: calendar) {
        records[i].status = .dormant
        records[i].changed = max(now, records[i].changed)
      }
    }
  }

  private mutating func learn(_ paste: PastedCorrection, at now: Date, calendar: Calendar) {
    let preference = paste.correction.preference
    let scope = Scope.app(paste.bundleID)
    guard !preference.topic.isEmpty, !preference.statement.isEmpty,
          !forgotten.contains(preference.fingerprint),
          let vote = Evidence(paste, at: now),
          let cutoff = calendar.date(byAdding: .day, value: -30, to: now) else { return }

    guard !records.contains(where: {
      $0.preference == preference && $0.evidence.contains { $0.sessionID == vote.sessionID }
    }) else { return }
    let relevant = records.indices.filter {
      records[$0].scope.includes(scope) && records[$0].preference.sameTopic(as: preference)
    }
    // Never use a future observation to promote a preference after a clock reversal.
    guard !relevant.contains(where: {
      let record = records[$0]
      return (record.origin == .said && record.status == .active)
        || record.changed > now
    }) else { return }

    for i in relevant where records[i].preference != preference && records[i].origin == .learnt {
      records[i].status = .suspended
      records[i].changed = now
    }

    var candidate = Record(id: paste.recordID, preference: preference, scope: scope,
                           origin: .learnt, status: .candidate, created: now, changed: now)
    if let i = relevant.first(where: {
      records[$0].origin == .learnt && records[$0].preference == preference
    }) {
      // Suspension requires an explicit instruction. Dormant learnt records start afresh.
      guard records[i].status == .candidate || records[i].status == .dormant else { return }
      let previous = records.remove(at: i)
      if previous.status == .candidate {
        candidate = previous
        candidate.evidence.removeAll { $0.date < cutoff }
      }
    }
    candidate.evidence.append(vote)
    candidate.changed = now
    if candidate.evidence.count >= 3,
       candidate.evidence.contains(where: { !calendar.isDate($0.date, inSameDayAs: now) }) {
      candidate.status = .active
      // Widening must never silently undo a suspension in a third app.
      let suspended = records.contains { $0.preference == preference && $0.status == .suspended }
      if !suspended, let other = records.first(where: {
        $0.preference == preference && $0.status == .active && $0.origin == .learnt
          && $0.scope != scope && $0.scope != .everywhere && $0.changed.isOnOrBefore(now)
      }) {
        candidate.scope = .everywhere
        candidate.pinned = candidate.pinned || other.pinned
        candidate.evidence = (other.evidence + candidate.evidence).sorted { $0.date < $1.date }
        records.removeAll { $0.preference == preference && $0.origin == .learnt }
      }
    }
    records.append(candidate)
  }

  /// The prompt gets statements only. Never include a correction excerpt or session metadata.
  struct Match: Equatable, Sendable {
    let id: UUID
    let kind: Kind
    let statement: String
  }

  func selected(for bundleID: String, types: Set<Kind>, at now: Date, calendar: Calendar) -> [Match] {
    let eligible = records.filter {
      $0.status == .active && $0.scope.includes(.app(bundleID)) && types.contains($0.preference.kind)
        && !$0.unused(at: now, calendar: calendar)
    }
    // Resolve conflicts before ranking so pinning cannot displace an explicit instruction.
    var winners: [Kind: [String: Record]] = [:]
    for record in eligible {
      let key = record.preference
      if let old = winners[key.kind]?[key.topic] {
        if old.origin == .said && record.origin == .learnt { continue }
        if old.origin == record.origin && old.scope != .everywhere { continue }
      }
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
