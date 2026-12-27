import Foundation

extension CommandMemory {
  /// What saying something would do to one of the other memories.
  struct SideEffect: Equatable, Identifiable {
    enum Kind: Equatable {
      case replaced
      /// The store is full, and this one goes to make room.
      case makesRoom
      /// It was limited to an app and becomes a default.
      case usedEverywhere
      /// Its exception for this app ends.
      case usedAgain(in: String)
    }

    /// As it is now.
    let record: Record
    let kind: Kind
    var id: UUID { record.id }
  }

  /// Tries the change on a copy, so the preview cannot leave out anything the change really does.
  func sideEffects(
    ofSaying preference: Preference, in scope: Scope, id: UUID = UUID(),
    at now: Date, calendar: Calendar
  ) -> [SideEffect] {
    var before = self
    before.expire(at: now, calendar: calendar)
    var after = self
    guard after.apply(.say(preference, scope, id: id), at: now, calendar: calendar).changeID != nil
    else { return [] }
    let rows = Dictionary(uniqueKeysWithValues: after.records.map { ($0.id, $0) })
    let replaced = Set(before.recordsReplaced(by: preference, in: scope).map(\.id))
    let widened = before.records.first {
      $0.id != id && $0.scope != .everywhere && rows[$0.id]?.scope == .everywhere
    }
    return before.records.compactMap { old in
      guard old.id != id else { return nil }
      guard let new = rows[old.id] else {
        // The same memory learnt in several apps becomes one that is used everywhere.
        let joins = old.scope != .everywhere
          && widened?.preference.matches(old.preference) == true
        if joins { return SideEffect(record: old, kind: .usedEverywhere) }
        return SideEffect(record: old, kind: replaced.contains(old.id) ? .replaced : .makesRoom)
      }
      if new.scope != old.scope { return SideEffect(record: old, kind: .usedEverywhere) }
      if let app = old.exceptedApp, new.exceptedApp == nil {
        return SideEffect(record: old, kind: .usedAgain(in: app))
      }
      return nil
    }
  }
}
