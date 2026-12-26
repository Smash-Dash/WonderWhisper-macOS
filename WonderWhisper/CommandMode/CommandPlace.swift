import ApplicationServices
import Foundation

/// Where a draft belongs: the app, window, field and selection at one moment. Two of these are
/// compared before a paste. Sendable: the elements in it are only read, and Accessibility calls
/// may come from any thread.
struct CommandPlace: @unchecked Sendable {
  enum Field {
    case element(any ContextAXElement)
    /// The app says through Accessibility that it has no focused element to tell of.
    case notExposed
    /// A password or other protected field.
    case secure
    /// The app did not answer, or what has the focus is in another window.
    case unknown
  }

  enum Selection: Equatable {
    case none
    /// `location` is where it starts in the field, when the app says.
    case text(String, location: Int?)
    /// The app does not say whether anything is selected.
    case unreadable
  }

  let processIdentifier: pid_t
  let isRunning: Bool
  let isFrontmost: Bool
  let windowNumber: Int?
  /// The window's title as the window server gives it (nil without Screen Recording permission)
  /// and as the app gives it.
  let listedTitle: String?
  let reportedTitle: String?
  let field: Field
  let selection: Selection

  var element: (any ContextAXElement)? {
    if case .element(let element) = field { return element }
    return nil
  }

  func isSameWindow(as other: CommandPlace) -> Bool {
    isFrontmost && other.isFrontmost && processIdentifier == other.processIdentifier
      && windowNumber == other.windowNumber && hasSameTitle(as: other)
  }

  func hasSameTitle(as other: CommandPlace) -> Bool {
    Self.withoutUnread(listedTitle) == Self.withoutUnread(other.listedTitle)
      && Self.withoutUnread(reportedTitle) == Self.withoutUnread(other.reportedTitle)
  }

  /// A window title without what a chat or mail app changes in it when something arrives: a count
  /// in brackets, a dot or an asterisk at the very start, and Slack's " - 2 new items". Every
  /// other character says where the user is.
  static func withoutUnread(_ title: String?) -> String? {
    title?
      .replacing(#/^(?:\(\d+\+?\)\s+|[•●*]\s*)/#, with: "")
      .replacing(#/ - \d+ new items?(?= - |$)/#, with: "")
  }

  /// The app's own name for the window first.
  var windowTitle: String? {
    [reportedTitle, listedTitle].compactMap { $0 }.first { !$0.isEmpty }
  }
}

/// Reads the place a process has the focus in right now.
struct CommandPlaceReader {
  var isRunning: (pid_t) -> Bool
  var frontmost: () -> pid_t?
  var frontWindow: (pid_t) -> ScreenContextWindowKey?
  var application: (pid_t) -> any ContextAXElement
  var gate = ContextPrivacyGate()

  func place(of processIdentifier: pid_t) -> CommandPlace {
    let application = application(processIdentifier)
    let window = frontWindow(processIdentifier)
    let field = field(of: application, in: window?.windowNumber)
    return CommandPlace(
      processIdentifier: processIdentifier,
      isRunning: isRunning(processIdentifier),
      isFrontmost: frontmost() == processIdentifier,
      windowNumber: window?.windowNumber,
      listedTitle: window?.title,
      reportedTitle: application.focusedWindowTitle(),
      field: field,
      selection: Self.selection(in: field)
    )
  }

  private func field(
    of application: any ContextAXElement, in windowNumber: Int?
  ) -> CommandPlace.Field {
    switch gate.focus(of: application, in: windowNumber) {
    case .element(let element): return .element(element)
    case .blocked(.secure): return .secure
    case .blocked(.unknown): break
    case .blocked: return .unknown
    }
    let answer = application.focusedElement()
    switch answer.error {
    case .success, .noValue, .attributeUnsupported, .notImplemented:
      // Nothing to read, but a password prompt still gives itself away.
      guard answer.element == nil else { return .unknown }
      return gate.isSecureInputOn() ? .secure : .notExposed
    default:
      return .unknown
    }
  }

  private static func selection(in field: CommandPlace.Field) -> CommandPlace.Selection {
    guard case .element(let element) = field else { return .unreadable }
    let answers = element.answers(
      for: [kAXSelectedTextAttribute as String, kAXSelectedTextRangeAttribute as String]
    )
    let range = answers[kAXSelectedTextRangeAttribute as String]?.range
    let location = range.map(\.location)
    if let text = answers[kAXSelectedTextAttribute as String]?.text, !text.isEmpty {
      return .text(text, location: location)
    }
    if let range {
      guard range.length > 0 else { return .none }
      let text = element.string(in: range).text ?? ""
      return text.isEmpty ? .unreadable : .text(text, location: location)
    }
    return answers[kAXSelectedTextAttribute as String]?.error == .success ? .none : .unreadable
  }
}
