import ApplicationServices
import Foundation
import Testing
@testable import WonderWhisper

/// A scripted Accessibility element that records everything asked of it.
final class ScriptedAXElement: ContextAXElement {
  /// The window every scripted element is in unless a test moves it.
  static let ordinaryWindow = 3

  var window: Int? = ScriptedAXElement.ordinaryWindow
  /// Runs whenever text or attributes are asked for, as if the user acted meanwhile.
  var whileReading: (() -> Void)?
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
    if let caret { setSelectedRange(location: caret, length: selected) }
  }

  /// Puts `text` where its selection is, or at the end when it does not tell of one.
  func type(_ text: String) {
    let whole = (document ?? "") as NSString
    let range = attributes[kAXSelectedTextRangeAttribute]?.range
    let place = range.map { NSRange(location: $0.location, length: $0.length) }
      ?? NSRange(location: whole.length, length: 0)
    setText(
      whole.replacingCharacters(in: place, with: text),
      caret: range.map { $0.location + text.utf16.count }
    )
  }

  /// Reports `range` as its selection, whatever text it holds.
  func setSelectedRange(location: Int, length: Int) {
    var range = CFRange(location: location, length: length)
    if let value = AXValueCreate(.cfRange, &range) { set(kAXSelectedTextRangeAttribute, value) }
  }

  /// Whether anything beyond role and subrole was read, from it or below it.
  var wasRead: Bool {
    let harmless: Set<String> = [kAXRoleAttribute, kAXSubroleAttribute]
    return !Set(askedAttributes).isSubset(of: harmless) || !askedRanges.isEmpty || childrenAsked > 0
  }

  func focusedElement() -> (error: AXError, element: (any ContextAXElement)?) { focus }

  func windowNumber() -> Int? { window }

  /// The title of the focused window; only for an application element.
  var focusedTitle: String?
  func focusedWindowTitle() -> String? { focusedTitle }

  func isSameElement(as other: any ContextAXElement) -> Bool {
    (other as? ScriptedAXElement) === self
  }

  func answers(for names: [String]) -> [String: ContextAXAnswer] {
    askedAttributes += names
    if !Set(names).isSubset(of: [kAXRoleAttribute, kAXSubroleAttribute]) { whileReading?() }
    return Dictionary(uniqueKeysWithValues: names.map {
      ($0, attributes[$0] ?? ContextAXAnswer(error: .attributeUnsupported, value: nil))
    })
  }

  func string(in range: CFRange) -> ContextAXAnswer {
    askedRanges.append(range)
    guard let document = document as NSString?, range.location >= 0, range.length >= 0,
          range.location <= document.length,
          range.length <= document.length - range.location else {
      return ContextAXAnswer(error: rangeError, value: nil)
    }
    let text = document.substring(with: NSRange(location: range.location, length: range.length))
    return ContextAXAnswer(error: .success, value: text as NSString)
  }

  func children(limit: Int) -> [any ContextAXElement] { children(in: 0..<limit) }

  weak var parentElement: ScriptedAXElement?
  func parent() -> (any ContextAXElement)? { parentElement }

  func childCount() -> Int { childElements.count }

  func children(in range: Range<Int>) -> [any ContextAXElement] {
    childrenAsked += 1
    return Array(childElements[range.clamped(to: childElements.indices)])
  }

  /// Puts `children` into this element, in order, and gives it back.
  @discardableResult
  func holding(_ children: ScriptedAXElement...) -> ScriptedAXElement { holding(children) }
  @discardableResult
  func holding(_ children: [ScriptedAXElement]) -> ScriptedAXElement {
    childElements += children
    for child in children { child.parentElement = self }
    return self
  }
}

/// Nothing is read from a protected field, from an app that does not say what has the focus, or
/// from another window: not the field, not the selection, not a child, and not the screen.
struct ContextPrivacyGateTests {
  private static let window = ScriptedAXElement.ordinaryWindow
  private static let otherWindow = 4

  private static func gate(secureInput: Bool = false) -> ContextPrivacyGate {
    ContextPrivacyGate(isSecureInputOn: { secureInput })
  }

  private static func reader(
    _ app: ScriptedAXElement, in window: Int? = window, secureInput: Bool = false
  ) -> ContextTextReader {
    ContextTextReader(
      application: app, windowNumber: window, gate: gate(secureInput: secureInput)
    )
  }

  /// An ordinary text field with a selection, in `window`.
  private static func field(in window: Int?) -> ScriptedAXElement {
    let field = ScriptedAXElement()
    field.window = window
    field.setText("Hello Tamsin", caret: 6, selected: 6)
    return field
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
      #expect(Self.gate().verdict(for: app, in: Self.window) == .secure)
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

  /// What is below a password field can hold its text under an ordinary role, so a child that
  /// may not be read is not looked into either.
  @Test func nothingBelowASecureChildIsRead() {
    let silent = ScriptedAXElement(role: nil)
    for blocked in Self.secureElements() + [silent] {
      let typed = ScriptedAXElement(role: kAXStaticTextRole)
      typed.setText("hunter2", caret: nil)
      blocked.childElements = [typed]
      let group = ScriptedAXElement(role: kAXGroupRole)
      group.childElements = [blocked]

      #expect(Self.reader(.app(focusing: group)).activeTextField() == nil)
      #expect(!blocked.wasRead)
      #expect(typed.askedAttributes.isEmpty && typed.askedRanges.isEmpty)
    }
  }

  /// "No focused element" is not an answer that anything is safe to read. It allows neither the
  /// screen nor the copy fallback.
  @Test func anAppThatDoesNotSayWhatHasTheFocusIsNotRead() {
    for error in [
      AXError.noValue, .attributeUnsupported, .cannotComplete, .apiDisabled, .invalidUIElement,
      .failure, .notImplemented, .success
    ] {
      let app = ScriptedAXElement.app(focusError: error)
      #expect(Self.gate().verdict(for: app, in: Self.window) == .unknown)
      #expect(Self.reader(app).activeTextField() == nil)
      #expect(!Self.reader(app).selection().canFallBack)
    }
    // It has a focus but would not say what kind.
    let noRole = ScriptedAXElement(role: nil)
    noRole.setText("text", caret: 0)
    let noRoleApp = ScriptedAXElement.app(focusing: noRole)
    #expect(Self.gate().verdict(for: noRoleApp, in: Self.window) == .unknown)
    let noSubrole = ScriptedAXElement()
    noSubrole.attributes[kAXSubroleAttribute] = ContextAXAnswer(error: .cannotComplete, value: nil)
    let noSubroleApp = ScriptedAXElement.app(focusing: noSubrole)
    #expect(Self.gate().verdict(for: noSubroleApp, in: Self.window) == .unknown)
    #expect(Self.reader(.app(focusing: noRole)).activeTextField() == nil)
    #expect(!noRole.wasRead)
  }

  /// A browser that does not expose its page still turns on secure keyboard entry for a
  /// password field. Terminal's own Secure Keyboard Entry has an ordinary text area in focus.
  @Test func secureKeyboardEntryBlocksUnlessAnOrdinaryTextFieldHasTheFocus() {
    let page = ScriptedAXElement.app(focusing: ScriptedAXElement(role: "AXWebArea"))
    #expect(Self.gate().verdict(for: page, in: Self.window) == .allowed)
    #expect(Self.gate(secureInput: true).verdict(for: page, in: Self.window) == .secure)
    let terminal = ScriptedAXElement.app(focusing: ScriptedAXElement(role: kAXTextAreaRole))
    #expect(Self.gate(secureInput: true).verdict(for: terminal, in: Self.window) == .allowed)
  }

  /// The focus has to be in the very window the dictation is about. Not knowing either window
  /// is not a match.
  @Test func aFocusInAnotherOrUnknownWindowIsNotRead() {
    let cases: [(focused: Int?, target: Int?, verdict: ContextPrivacyGate.Verdict)] = [
      (Self.window, Self.window, .allowed),
      (Self.otherWindow, Self.window, .otherWindow),
      (nil, Self.window, .unknown),
      (Self.window, nil, .unknown),
      (nil, nil, .unknown)
    ]
    for (focused, target, verdict) in cases {
      let field = Self.field(in: focused)
      let app = ScriptedAXElement.app(focusing: field)
      let isAllowed = verdict == .allowed
      #expect(Self.gate().verdict(for: app, in: target) == verdict)
      #expect((Self.reader(app, in: target).activeTextField() != nil) == isAllowed)
      let selection = Self.reader(app, in: target).selection()
      #expect(selection.text == (isAllowed ? "Tamsin" : nil))
      #expect(selection.canFallBack == isAllowed)
      #expect(field.wasRead == isAllowed)
    }
  }

  /// A field in sheet B, which is attached to window A. When B's number cannot be read, the
  /// field is not taken to be in A.
  @Test func aFailedLookupOfASheetIsNotAnsweredWithItsParentWindow() {
    // Stand-ins to tell apart; no call is made to any of them.
    let field = AXUIElementCreateApplication(1)
    let sheet = AXUIElementCreateApplication(2)
    let parent = AXUIElementCreateApplication(3)
    let missing = ContextAXAnswer(error: .attributeUnsupported, value: nil)
    let inSheet = ContextAXAnswer(error: .success, value: sheet)
    let inParent = ContextAXAnswer(error: .success, value: parent)

    func number(
      topLevel: ContextAXAnswer, window: ContextAXAnswer, unreadable: AXUIElement? = nil
    ) -> Int? {
      LiveContextAXElement.windowNumber(
        of: field,
        owners: [kAXTopLevelUIElementAttribute: topLevel, kAXWindowAttribute: window]
      ) { asked in
        if let unreadable, CFEqual(asked, unreadable) { return nil }
        if CFEqual(asked, sheet) { return Self.otherWindow }
        return CFEqual(asked, parent) ? Self.window : 9
      }
    }

    #expect(number(topLevel: inSheet, window: inParent) == Self.otherWindow)
    #expect(number(topLevel: inSheet, window: inParent, unreadable: sheet) == nil)
    // Nor when the app would not say what the top-level element is.
    let hung = ContextAXAnswer(error: .cannotComplete, value: nil)
    #expect(number(topLevel: hung, window: inParent) == nil)
    // An app without that attribute is asked for the window, and without either, for the element.
    #expect(number(topLevel: missing, window: inParent) == Self.window)
    #expect(number(topLevel: missing, window: inParent, unreadable: parent) == nil)
    #expect(number(topLevel: missing, window: missing) == 9)
  }

  /// The user moves to another window of the app, or into a password field, during the read.
  @Test func aReadIsDroppedWhenTheFocusMovedMeanwhile() {
    let destinations = [Self.field(in: Self.otherWindow), Self.secureElements()[0]]
    for destination in destinations {
      let first = Self.field(in: Self.window)
      let app = ScriptedAXElement.app(focusing: first)
      first.whileReading = { app.focus = (.success, destination) }
      #expect(Self.reader(app).activeTextField() == nil)
      #expect(first.wasRead)

      app.focus = (.success, first)
      let selection = Self.reader(app).selection()
      #expect(selection.text == nil && !selection.canFallBack)
    }
  }

  /// A dictation began in window A, which has a password field in focus. An ordinary field of
  /// window B of the same app then has the focus: that says nothing about A, which is neither
  /// captured nor served from the cache.
  @Test func anOrdinaryFocusInWindowBNeverAllowsCapturingWindowA() async {
    let windowA = Self.windowKey(Self.window)
    let cache = ScreenContextTermsCache()
    let terms = ScreenContextPreprocessingResult(terms: ["Tamsin"], method: .localKeywords)
    let app = ScriptedAXElement.app(focusing: Self.secureElements()[0])
    var captures = 0
    var recognitions = 0

    func capture(during: @escaping () -> Void = {}) async -> ScreenContextPreprocessingResult? {
      await ScreenContextService.screenContextTerms(
        for: windowA, cache: cache,
        isAllowed: { Self.gate().verdict(for: app, in: windowA.windowNumber) == .allowed },
        capture: { () -> (image: Int, isUnchanged: Bool)? in
          captures += 1
          during()
          return (1, true)
        },
        recognize: { _ in
          recognitions += 1
          return "text"
        },
        preprocess: { _, _ in terms },
        onLocalTerms: { _ in }
      )
    }
    #expect(await capture() == nil)
    app.focus = (.success, Self.field(in: Self.otherWindow))
    #expect(await capture() == nil)
    #expect(captures == 0)

    // The switch happens while A is being captured: the picture is not read and not cached.
    app.focus = (.success, Self.field(in: Self.window))
    #expect(await capture { app.focus = (.success, Self.field(in: Self.otherWindow)) } == nil)
    #expect(captures == 1 && recognitions == 0)
    #expect(cache.result(for: windowA) == nil)

    // An app that stops saying what has the focus is no better.
    app.focus = (.noValue, nil)
    cache.store(terms, for: windowA)
    #expect(await capture() == nil)
    #expect(captures == 1)
  }

  private static func windowKey(_ number: Int) -> ScreenContextWindowKey {
    ScreenContextWindowKey(
      processIdentifier: 501, windowNumber: number, title: "Sign in",
      bounds: CGRect(x: 0, y: 0, width: 800, height: 600)
    )
  }

  /// The screen pipeline with the real gate in front of it.
  @Test func aSecureFocusStopsTheCaptureAndTheCachedTerms() async {
    let gate = Self.gate()
    let window = Self.windowKey(Self.window)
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
    #expect(await terms { gate.verdict(for: app, in: window.windowNumber) == .allowed } == nil)
    #expect(captures == 0)
    app.focus = (.success, ScriptedAXElement())
    #expect(await terms { gate.verdict(for: app, in: window.windowNumber) == .allowed } == cached)
  }
}
