import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// Decides whether anything may be read from the app being dictated into. Every context read
/// asks it first: the focused field, the selection, a child element's text, the copy fallback
/// and the screen capture. Only `.allowed` reads anything.
struct ContextPrivacyGate {
  enum Verdict: String, Equatable, Sendable {
    case allowed
    /// A password or other protected field has the focus.
    case secure
    /// The app did not say what has the focus. Treated like `.secure`.
    case unknown
  }

  /// The app's focused element, handed out only when it may be read.
  enum Focus {
    case element(any ContextAXElement)
    /// The app answered that it exposes no focused element, and nothing secure is being typed in.
    case nothingExposed
    case blocked(Verdict)
  }

  /// Whether some process has turned on secure keyboard entry, as macOS and browsers do while
  /// a password field has the focus.
  var isSecureInputOn: @Sendable () -> Bool = { IsSecureEventInputEnabled() }

  func focus(of application: any ContextAXElement) -> Focus {
    let answer = application.focusedElement()
    switch answer.error {
    case .success:
      guard let element = answer.element else { return .blocked(.unknown) }
      let (verdict, role) = Self.inspect(element)
      guard verdict == .allowed else { return .blocked(verdict) }
      // A browser that does not expose its page reports a plain container while a password
      // field has the focus. Secure keyboard entry gives that away. Next to an ordinary text
      // field it means something else (Terminal's Secure Keyboard Entry), so that is readable.
      if isSecureInputOn(), !Self.textRoles.contains(role) { return .blocked(.secure) }
      return .element(element)
    case .noValue, .attributeUnsupported:
      return isSecureInputOn() ? .blocked(.secure) : .nothingExposed
    default:
      return .blocked(.unknown)
    }
  }

  func verdict(for application: any ContextAXElement) -> Verdict {
    guard case .blocked(let verdict) = focus(of: application) else { return .allowed }
    return verdict
  }

  /// Whether one element's own text may be read, from its role and subrole alone.
  static func allowsReading(_ element: any ContextAXElement) -> Bool {
    inspect(element).verdict == .allowed
  }

  private static let textRoles: Set<String> = [
    kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String
  ]

  private static func inspect(_ element: any ContextAXElement) -> (verdict: Verdict, role: String) {
    let answers = element.answers(for: [kAXRoleAttribute as String, kAXSubroleAttribute as String])
    guard let role = answers[kAXRoleAttribute as String]?.value as? String else {
      return (.unknown, "")
    }
    let subrole = answers[kAXSubroleAttribute as String]
    if [role, subrole?.value as? String ?? ""].contains(where: {
      $0.localizedCaseInsensitiveContains("secure")
    }) {
      return (.secure, role)
    }
    // Most elements have no subrole, which is an answer. A failed read is not one.
    switch subrole?.error {
    case .success, .noValue, .attributeUnsupported: return (.allowed, role)
    default: return (.unknown, role)
    }
  }
}
