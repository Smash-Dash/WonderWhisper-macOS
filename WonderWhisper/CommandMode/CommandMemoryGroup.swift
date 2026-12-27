import Foundation

/// One heading on the Memory page with its rows.
struct CommandMemoryGroup: Identifiable, Equatable {
  enum Kind: Hashable {
    case everywhere
    case app(String)
    case learning
  }

  let id: Kind
  let records: [CommandMemory.Record]

  /// Everywhere, then each app by name, then what is still being learnt. In a group the
  /// memories in use come first, pinned ones before the rest, then the newest.
  static func groups(
    _ records: [CommandMemory.Record], now: Date, calendar: Calendar, appName: (String) -> String
  ) -> [CommandMemoryGroup] {
    let rows = Dictionary(grouping: records) { record -> Kind in
      if record.status == .candidate { return .learning }
      if case .app(let id) = record.scope { return .app(id) }
      return .everywhere
    }
    func order(_ kind: Kind) -> (Int, String, String) {
      switch kind {
      case .everywhere: return (0, "", "")
      case .app(let id): return (1, appName(id).lowercased(), id)
      case .learning: return (2, "", "")
      }
    }
    return rows.map { kind, records in
      CommandMemoryGroup(id: kind, records: records.sorted { a, b in
        let inUse = (a.pageStatus(at: now, calendar: calendar) == .active,
                     b.pageStatus(at: now, calendar: calendar) == .active)
        if inUse.0 != inUse.1 { return inUse.0 }
        if a.pinned != b.pinned { return a.pinned }
        if a.created != b.created { return a.created > b.created }
        return a.id.uuidString < b.id.uuidString
      })
    }.sorted { order($0.id) < order($1.id) }
  }
}

extension CommandMemory.Record {
  /// The status now, which the file only learns at the next change. A candidate stays one: it is
  /// removed when its time is up, never dormant.
  func pageStatus(at now: Date, calendar: Calendar) -> Status {
    status == .candidate ? .candidate : currentStatus(at: now, calendar: calendar)
  }
}
