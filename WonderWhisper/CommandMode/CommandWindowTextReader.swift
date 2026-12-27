import ApplicationServices
import Foundation

/// Reads the text around the field a draft is for: the conversation above a reply box, the message
/// being answered. Starts at the field and works outwards, so that what is nearest comes first and
/// of a long list only its last items are ever asked for. Bounded by characters, elements and
/// time, whatever the app holds. `ContextPrivacyGate` is asked before and after.
struct CommandWindowTextReader {
  struct Limits: Equatable, Sendable {
    var characters = 6_000
    /// Once this much was found, the read does not go further out, where other conversations and
    /// the app's own lists are.
    var enough = 1_500
    var elements = 2_500
    var seconds: TimeInterval = 1.5
    var depth = 60
  }

  /// What a read took, for the log and for measuring.
  struct Report: Equatable, Sendable {
    var text: String?
    var elements = 0
    var seconds: TimeInterval = 0
  }

  /// How many children are fetched at once.
  private static let page = 50
  /// How many are fetched at once while the way back to the field is looked for.
  private static let searchPage = 500

  private static let skipped: Set<String> = [
    kAXButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXMenuRole, kAXMenuBarRole,
    kAXMenuItemRole, kAXToolbarRole, kAXScrollBarRole, kAXImageRole, kAXCheckBoxRole,
    kAXRadioButtonRole, kAXSliderRole, kAXIncrementorRole, kAXTextFieldRole, kAXComboBoxRole,
    kAXSplitterRole, kAXProgressIndicatorRole, kAXBusyIndicatorRole, kAXDisclosureTriangleRole
  ]
  private static let kind = [kAXRoleAttribute, kAXSubroleAttribute]
  /// Where the text of an element is, by role, and in this order. Others are looked into.
  private static let texts = [
    kAXStaticTextRole: [kAXValueAttribute, kAXDescriptionAttribute],
    kAXTextAreaRole: [kAXValueAttribute]
  ]
  private static let described: Set<String> = [kAXGroupRole, kAXCellRole, kAXRowRole]

  var gate = ContextPrivacyGate()
  var limits = Limits()
  var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  var isCancelled: () -> Bool = { Task.isCancelled }

  func read(_ application: any ContextAXElement, in windowNumber: Int?) -> Report {
    let started = now()
    guard case .element(let field) = gate.focus(of: application, in: windowNumber) else {
      return Report()
    }
    let walk = Walk(limits: limits, deadline: started + limits.seconds, now: now,
                    isCancelled: isCancelled)
    walk.read(around: field)
    var report = Report(text: walk.text, elements: walk.elements)
    // The focus may have left the window, or gone to a password field, while this was read.
    if walk.wasCancelled || gate.verdict(for: application, in: windowNumber) != .allowed {
      report.text = nil
    }
    report.seconds = now() - started
    return report
  }

  /// One read under way.
  private final class Walk {
    private let limits: Limits
    private let deadline: TimeInterval
    private let now: () -> TimeInterval
    private let isCancelled: () -> Bool
    private(set) var elements = 0
    private var characters = 0
    /// Nearest to the field first.
    private var before: [String] = []
    /// In reading order.
    private var after: [String] = []
    private(set) var wasCancelled = false
    /// The title of the window whose own children are being read.
    private var titleBar: String?

    init(
      limits: Limits, deadline: TimeInterval, now: @escaping () -> TimeInterval,
      isCancelled: @escaping () -> Bool
    ) {
      self.limits = limits
      self.deadline = deadline
      self.now = now
      self.isCancelled = isCancelled
    }

    var text: String? {
      let lines = before.reversed() + after
      return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private var isOver: Bool {
      if isCancelled() { wasCancelled = true }
      return wasCancelled || elements >= limits.elements || characters >= limits.characters
        || now() >= deadline
    }

    func read(around field: any ContextAXElement) {
      var child = field
      for _ in 0..<limits.depth {
        guard !isOver, characters < limits.enough, let parent = child.parent() else { return }
        let (verdict, role) = ContextPrivacyGate.inspect(
          parent.answers(for: CommandWindowTextReader.kind)
        )
        guard verdict != .secure, !role.isEmpty, role != kAXApplicationRole else { return }
        // A native window lists the text of its title bar with its content.
        titleBar = role == kAXWindowRole
          ? parent.answers(for: [kAXTitleAttribute])[kAXTitleAttribute]?.text.map(Self.oneLine)
          : nil
        let count = parent.childCount()
        switch place(of: child, in: parent, count: count) {
        case .at(let place):
          read(parent, range: 0..<place, backwards: true)
          read(parent, range: (place + 1)..<max(place + 1, count), backwards: false)
        case .notListed: read(parent, range: 0..<count, backwards: true)
        case .notReached: return
        }
        guard role != kAXWindowRole, role != kAXSheetRole else { return }
        child = parent
      }
    }

    private enum Place {
      case at(Int)
      /// Some apps name a parent that does not name the child.
      case notListed
      /// The list is too long for the time there is. What is at its end can be far from the field.
      case notReached
    }

    /// Where `child` is among the children of `parent`, looked for from the end: that is where the
    /// field of a chat is.
    private func place(
      of child: any ContextAXElement, in parent: any ContextAXElement, count: Int
    ) -> Place {
      var end = count
      while end > 0 {
        guard !isOver else { return .notReached }
        let size = end == count
          ? CommandWindowTextReader.page : CommandWindowTextReader.searchPage
        let start = max(0, end - size)
        let page = parent.children(in: start..<end)
        if let index = page.lastIndex(where: { $0.isSameElement(as: child) }) {
          return .at(start + index)
        }
        end = start
      }
      return .notListed
    }

    /// The texts of some children, in pages from the end nearest to the field. Text directly next
    /// to other text is one line: a page splits a sentence at every link and bold word.
    private func read(
      _ parent: any ContextAXElement, range: Range<Int>, backwards: Bool, depth: Int = 0
    ) {
      var rest = range
      var line: [String] = []
      func endLine() {
        if !line.isEmpty { add(line.joined(separator: " "), backwards: backwards) }
        line = []
      }
      while !rest.isEmpty, !isOver {
        let size = min(rest.count, CommandWindowTextReader.page)
        let page = backwards
          ? (rest.upperBound - size)..<rest.upperBound : rest.lowerBound..<(rest.lowerBound + size)
        rest = backwards
          ? rest.lowerBound..<page.lowerBound : page.upperBound..<rest.upperBound
        let children = parent.children(in: page)
        for child in backwards ? children.reversed() : children {
          guard !isOver else { break }
          switch look(at: child, backwards: backwards) {
          case .text(let text) where depth == 0 && text == titleBar: continue
          case .text(let text):
            if backwards { line.insert(text, at: 0) } else { line.append(text) }
          case .group(let role):
            endLine()
            guard depth < limits.depth else { continue }
            let found = characters
            read(child, range: 0..<child.childCount(), backwards: backwards, depth: depth + 1)
            // Some apps draw a message themselves and only describe it.
            guard characters == found, CommandWindowTextReader.described.contains(role),
                  let description = text(
                    of: child, in: [kAXDescriptionAttribute], backwards: backwards
                  ) else { continue }
            add(description, backwards: backwards)
          case .nothing: continue
          }
        }
      }
      endLine()
    }

    private enum Look {
      case text(String)
      case group(role: String)
      case nothing
    }

    /// What an element is comes first, in a request of its own: a password field is never asked
    /// for its text.
    private func look(at element: any ContextAXElement, backwards: Bool) -> Look {
      elements += 1
      let (verdict, role) = ContextPrivacyGate.inspect(
        element.answers(for: CommandWindowTextReader.kind)
      )
      // What is below a password field can hold its text under an ordinary role.
      guard verdict == .allowed, !CommandWindowTextReader.skipped.contains(role) else {
        return .nothing
      }
      guard let attributes = CommandWindowTextReader.texts[role] else { return .group(role: role) }
      return text(of: element, in: attributes, backwards: backwards).map(Look.text) ?? .nothing
    }

    /// The first of `attributes` that holds text, all from one request. Only for an element that
    /// may be read, and not once the time is up: finding out what it is can have taken the rest.
    private func text(
      of element: any ContextAXElement, in attributes: [String], backwards: Bool
    ) -> String? {
      guard !isCancelled(), now() < deadline else { return nil }
      let answers = element.answers(for: attributes)
      return attributes.lazy.compactMap { self.line(answers[$0]?.text, backwards: backwards) }.first
    }

    /// Another editor in the window can hold a whole book: only its end nearest to the field.
    private func line(_ text: String?, backwards: Bool) -> String? {
      guard let text else { return nil }
      let near = backwards ? text.suffix(limits.characters) : text.prefix(limits.characters)
      let line = Self.oneLine(near)
      return line.isEmpty ? nil : line
    }

    private static func oneLine(_ text: some StringProtocol) -> String {
      text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func add(_ line: String, backwards: Bool) {
      let last = backwards ? before.last : after.last
      guard line != last, line.contains(where: { $0.isLetter || $0.isNumber }) else { return }
      let room = limits.characters - characters
      guard room > 0 else { return }
      // Of a text that does not fit, the end nearest to the field stays.
      let kept = line.count <= room ? line : String(backwards ? line.suffix(room) : line.prefix(room))
      characters += kept.count + 1
      if backwards { before.append(kept) } else { after.append(kept) }
    }
  }
}
