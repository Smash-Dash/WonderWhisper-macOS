import ApplicationServices
import Foundation
import Testing
@testable import WonderWhisper

/// A scripted Accessibility element that records everything asked of it.
final class ScriptedAXElement: ContextAXElement {
  var focus: (error: AXError, element: (any ContextAXElement)?) = (.noValue, nil)
  var attributes: [String: ContextAXAnswer] = [:]
  /// The document behind `string(in:)`; nil when ranges are unsupported.
  var document: String?
  var rangeError = AXError.parameterizedAttributeUnsupported
  var childElements: [ScriptedAXElement] = []
  private(set) var askedAttributes: [String] = []
  private(set) var askedRanges: [CFRange] = []
  private(set) var childrenAsked = 0

  init(role: String? = kAXTextAreaRole as String, subrole: String? = nil) {
    if let role { set(kAXRoleAttribute, role as NSString) }
    if let subrole { set(kAXSubroleAttribute, subrole as NSString) }
  }

  /// An application whose focus is `element`.
  static func app(focusing element: ScriptedAXElement) -> ScriptedAXElement {
    let app = ScriptedAXElement(role: kAXApplicationRole as String)
    app.focus = (.success, element)
    return app
  }

  static func app(focusError: AXError) -> ScriptedAXElement {
    let app = ScriptedAXElement(role: kAXApplicationRole as String)
    app.focus = (focusError, nil)
    return app
  }

  func set(_ attribute: String, _ value: AnyObject) {
    attributes[attribute] = ContextAXAnswer(error: .success, value: value)
  }

  /// Makes it a text element holding `text`, with ranges supported or only the whole value.
  func setText(_ text: String, caret: Int?, selected: Int = 0, supportsRanges: Bool = true) {
    set(kAXValueAttribute, text as NSString)
    if supportsRanges { document = text }
    set(kAXNumberOfCharactersAttribute, NSNumber(value: text.utf16.count))
    if let caret {
      var range = CFRange(location: caret, length: selected)
      if let value = AXValueCreate(.cfRange, &range) { set(kAXSelectedTextRangeAttribute, value) }
    }
  }

  /// Whether anything beyond role and subrole was read, from it or below it.
  var wasRead: Bool {
    let harmless: Set<String> = [kAXRoleAttribute, kAXSubroleAttribute]
    return !Set(askedAttributes).isSubset(of: harmless) || !askedRanges.isEmpty || childrenAsked > 0
  }

  func focusedElement() -> (error: AXError, element: (any ContextAXElement)?) { focus }

  func answers(for names: [String]) -> [String: ContextAXAnswer] {
    askedAttributes += names
    return Dictionary(uniqueKeysWithValues: names.map {
      ($0, attributes[$0] ?? ContextAXAnswer(error: .attributeUnsupported, value: nil))
    })
  }

  func string(in range: CFRange) -> ContextAXAnswer {
    askedRanges.append(range)
    guard let document = document as NSString?, range.location >= 0,
          range.location + range.length <= document.length else {
      return ContextAXAnswer(error: rangeError, value: nil)
    }
    let text = document.substring(with: NSRange(location: range.location, length: range.length))
    return ContextAXAnswer(error: .success, value: text as NSString)
  }

  func children(limit: Int) -> [any ContextAXElement] {
    childrenAsked += 1
    return Array(childElements.prefix(limit))
  }
}

/// Nothing is read from a protected field, or from an app that does not say what has the
/// focus: not the field, not the selection, not a child element, and not the screen.
struct ContextPrivacyGateTests {
  private static func gate(secureInput: Bool = false) -> ContextPrivacyGate {
    ContextPrivacyGate(isSecureInputOn: { secureInput })
  }

  private static func reader(
    _ app: ScriptedAXElement, secureInput: Bool = false
  ) -> ContextTextReader {
    ContextTextReader(application: app, gate: gate(secureInput: secureInput))
  }

  private static func secureElements() -> [ScriptedAXElement] {
    [
      ScriptedAXElement(role: "AXSecureTextField"),
      ScriptedAXElement(role: kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole)
    ].map {
      $0.setText("hunter2", caret: 3, selected: 2)
      $0.set(kAXSelectedTextAttribute, "te" as NSString)
      return $0
    }
  }

  @Test func aSecureFieldIsNeverRead() {
    for element in Self.secureElements() {
      let app = ScriptedAXElement.app(focusing: element)
      #expect(Self.gate().verdict(for: app) == .secure)
      #expect(Self.reader(app).activeTextField() == nil)
      let selection = Self.reader(app).selection()
      #expect(selection.text == nil)
      // The copy fallback would read it just the same.
      #expect(!selection.canFallBack)
      #expect(!element.wasRead)
    }
  }

  @Test func aSecureChildIsSkippedAndItsSiblingRead() {
    let secure = Self.secureElements()[1]
    let silent = ScriptedAXElement(role: nil)
    silent.setText("role unknown", caret: nil)
    let plain = ScriptedAXElement(role: kAXStaticTextRole)
    plain.setText("User name", caret: nil)
    let group = ScriptedAXElement(role: kAXGroupRole)
    group.childElements = [secure, silent, plain]

    let field = Self.reader(.app(focusing: group)).activeTextField()
    #expect(field == ActiveTextFieldContext(text: "User name", cursorLocation: nil))
    #expect(!secure.wasRead)
    #expect(!silent.wasRead)

    // One level down, and with nothing else to find.
    let outer = ScriptedAXElement(role: kAXGroupRole)
    let inner = ScriptedAXElement(role: kAXGroupRole)
    inner.childElements = Self.secureElements()
    outer.childElements = [inner]
    #expect(Self.reader(.app(focusing: outer)).activeTextField() == nil)
    #expect(inner.childElements.allSatisfy { !$0.wasRead })
  }

  @Test func anAppThatDoesNotSayWhatHasTheFocusIsNotRead() {
    for error in [AXError.cannotComplete, .apiDisabled, .invalidUIElement, .failure, .notImplemented] {
      let app = ScriptedAXElement.app(focusError: error)
      #expect(Self.gate().verdict(for: app) == .unknown)
      #expect(!Self.reader(app).selection().canFallBack)
    }
    // It has a focus but would not say what kind.
    let noRole = ScriptedAXElement(role: nil)
    noRole.setText("text", caret: 0)
    #expect(Self.gate().verdict(for: ScriptedAXElement.app(focusing: noRole)) == .unknown)
    let noSubrole = ScriptedAXElement()
    noSubrole.attributes[kAXSubroleAttribute] = ContextAXAnswer(error: .cannotComplete, value: nil)
    #expect(Self.gate().verdict(for: ScriptedAXElement.app(focusing: noSubrole)) == .unknown)
    #expect(Self.reader(.app(focusing: noRole)).activeTextField() == nil)
    #expect(!noRole.wasRead)
  }

  /// A browser that does not expose its page still turns on secure keyboard entry for a
  /// password field. Terminal's own Secure Keyboard Entry has an ordinary text area in focus.
  @Test func secureKeyboardEntryBlocksUnlessAnOrdinaryTextFieldHasTheFocus() {
    for error in [AXError.noValue, .attributeUnsupported] {
      let app = ScriptedAXElement.app(focusError: error)
      #expect(Self.gate().verdict(for: app) == .allowed)
      #expect(Self.reader(app).selection().canFallBack)
      #expect(Self.gate(secureInput: true).verdict(for: app) == .secure)
      #expect(!Self.reader(app, secureInput: true).selection().canFallBack)
    }
    let page = ScriptedAXElement.app(focusing: ScriptedAXElement(role: "AXWebArea"))
    #expect(Self.gate().verdict(for: page) == .allowed)
    #expect(Self.gate(secureInput: true).verdict(for: page) == .secure)
    let terminal = ScriptedAXElement.app(focusing: ScriptedAXElement(role: kAXTextAreaRole))
    #expect(Self.gate(secureInput: true).verdict(for: terminal) == .allowed)
  }

  /// The screen pipeline with the real gate in front of it.
  @Test func aSecureFocusStopsTheCaptureAndTheCachedTerms() async {
    let gate = Self.gate()
    let window = ScreenContextWindowKey(
      processIdentifier: 501, windowNumber: 3, title: "Sign in",
      bounds: CGRect(x: 0, y: 0, width: 800, height: 600)
    )
    let cache = ScreenContextTermsCache()
    let cached = ScreenContextPreprocessingResult(terms: ["Tamsin"], method: .localKeywords)
    cache.store(cached, for: window)
    let app = ScriptedAXElement.app(focusing: Self.secureElements()[0])
    var captures = 0

    func terms(_ allowed: () -> Bool) async -> ScreenContextPreprocessingResult? {
      await ScreenContextService.screenContextTerms(
        for: window, cache: cache, isAllowed: allowed,
        capture: { () -> (image: Int, isUnchanged: Bool)? in
          captures += 1
          return (1, true)
        },
        recognize: { _ in "text" },
        preprocess: { _, _ in cached },
        onLocalTerms: { _ in }
      )
    }
    #expect(await terms { gate.verdict(for: app) == .allowed } == nil)
    #expect(captures == 0)
    app.focus = (.success, ScriptedAXElement())
    #expect(await terms { gate.verdict(for: app) == .allowed } == cached)
  }
}
