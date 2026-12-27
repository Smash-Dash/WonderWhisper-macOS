import ApplicationServices
import Foundation

/// One answer from Accessibility: a value, or why there is none.
struct ContextAXAnswer {
  var error: AXError
  var value: AnyObject?

  /// The value as text, plain or attributed.
  var text: String? {
    (value as? String) ?? (value as? NSAttributedString)?.string
  }

  var range: CFRange? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var range = CFRange(location: 0, length: 0)
    // CFGetTypeID check above ensures this is an AXValue
    guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
    return range
  }
}

/// The Accessibility calls that context reads are made of. `LiveContextAXElement` is the real
/// one; tests substitute scripted elements that record what was asked of them.
protocol ContextAXElement {
  /// The element with the keyboard focus; only an application element has one.
  func focusedElement() -> (error: AXError, element: (any ContextAXElement)?)
  /// Several attributes in one round trip, by name.
  func answers(for attributes: [String]) -> [String: ContextAXAnswer]
  /// The text in a UTF-16 range, without fetching the rest of the document.
  func string(in range: CFRange) -> ContextAXAnswer
  /// At most the first `limit` children.
  func children(limit: Int) -> [any ContextAXElement]
  /// The window-server number of the window the element is in; nil when it cannot be told.
  func windowNumber() -> Int?
  /// Whether both stand for the same element of the same app.
  func isSameElement(as other: any ContextAXElement) -> Bool
  /// The title of the app's focused window; only an application element has one.
  func focusedWindowTitle() -> String?
  /// The element this one is in. Only the window text of Command Mode walks upwards.
  func parent() -> (any ContextAXElement)?
  func childCount() -> Int
  /// The children at these places; fewer when there are not that many.
  func children(in range: Range<Int>) -> [any ContextAXElement]
}

extension ContextAXElement {
  /// Not known to be the same is not the same.
  func isSameElement(as _: any ContextAXElement) -> Bool { false }
  func focusedWindowTitle() -> String? { nil }
  func parent() -> (any ContextAXElement)? { nil }
  func childCount() -> Int { 0 }
  func children(in _: Range<Int>) -> [any ContextAXElement] { [] }
}

struct LiveContextAXElement: ContextAXElement {
  /// How long one call may wait for the app. Set on each element: on the system-wide element
  /// it would change the timeout of every Accessibility call this process makes.
  private static let messagingTimeout: Float = 0.25

  private typealias WindowLookup = @convention(c) (
    AXUIElement, UnsafeMutablePointer<CGWindowID>
  ) -> AXError

  /// The public API has no way from an element to its window number, so this uses a private
  /// function of the Accessibility framework, looked up at run time. On a macOS without it no
  /// window is ever known, and `ContextPrivacyGate` then blocks every read.
  private static let windowLookup: WindowLookup? = {
    let everyLoadedImage = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
    return dlsym(everyLoadedImage, "_AXUIElementGetWindow").map {
      unsafeBitCast($0, to: WindowLookup.self)
    }
  }()

  private let element: AXUIElement

  init(processIdentifier: pid_t) {
    self.init(AXUIElementCreateApplication(processIdentifier))
  }

  private init(_ element: AXUIElement) {
    self.element = element
    AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
  }

  func set(_ attribute: String, to flag: Bool) -> AXError {
    AXUIElementSetAttributeValue(
      element, attribute as CFString, flag ? kCFBooleanTrue : kCFBooleanFalse
    )
  }

  /// Nil when the app does not answer. An attribute that was never set is off.
  func flag(_ attribute: String) -> Bool? {
    let answer = answer(for: attribute)
    if answer.error == .noValue { return false }
    return answer.error == .success ? (answer.value as? NSNumber)?.boolValue : nil
  }

  func focusedElement() -> (error: AXError, element: (any ContextAXElement)?) {
    let answer = self.answer(for: kAXFocusedUIElementAttribute as String)
    guard let value = answer.value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
      return (answer.error, nil)
    }
    // CFGetTypeID check above ensures this is an AXUIElement
    return (answer.error, LiveContextAXElement(value as! AXUIElement))
  }

  func answers(for attributes: [String]) -> [String: ContextAXAnswer] {
    var copied: CFArray?
    let error = AXUIElementCopyMultipleAttributeValues(
      element, attributes as CFArray, AXCopyMultipleAttributeOptions(), &copied
    )
    if error == .success, let values = copied as? [AnyObject], values.count == attributes.count {
      return Dictionary(zip(attributes, values.map(Self.answer(fromBatched:))), uniquingKeysWith: { first, _ in first })
    }
    switch error {
    case .cannotComplete, .apiDisabled, .invalidUIElement:
      // The app is hung or gone; asking again one by one would only wait longer.
      return Dictionary(
        attributes.map { ($0, ContextAXAnswer(error: error, value: nil)) },
        uniquingKeysWith: { first, _ in first }
      )
    default:
      return Dictionary(
        attributes.map { ($0, answer(for: $0)) }, uniquingKeysWith: { first, _ in first }
      )
    }
  }

  func string(in range: CFRange) -> ContextAXAnswer {
    var range = range
    guard let parameter = AXValueCreate(.cfRange, &range) else {
      return ContextAXAnswer(error: .illegalArgument, value: nil)
    }
    var value: AnyObject?
    let error = AXUIElementCopyParameterizedAttributeValue(
      element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value
    )
    return ContextAXAnswer(error: error, value: value)
  }

  func children(limit: Int) -> [any ContextAXElement] { children(in: 0..<limit) }

  func parent() -> (any ContextAXElement)? {
    guard let value = answer(for: kAXParentAttribute as String).value,
          CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    // CFGetTypeID check above ensures this is an AXUIElement
    return LiveContextAXElement(value as! AXUIElement)
  }

  func childCount() -> Int {
    var count: CFIndex = 0
    let error = AXUIElementGetAttributeValueCount(
      element, kAXChildrenAttribute as CFString, &count
    )
    return error == .success ? count : 0
  }

  func children(in range: Range<Int>) -> [any ContextAXElement] {
    guard !range.isEmpty else { return [] }
    var copied: CFArray?
    let error = AXUIElementCopyAttributeValues(
      element, kAXChildrenAttribute as CFString, range.lowerBound, range.count, &copied
    )
    guard error == .success, let children = copied as? [AXUIElement] else { return [] }
    return children.map { LiveContextAXElement($0) }
  }

  func windowNumber() -> Int? {
    Self.windowNumber(of: element, owners: answers(for: Self.ownerAttributes)) {
      LiveContextAXElement($0).ownWindowNumber()
    }
  }

  func isSameElement(as other: any ContextAXElement) -> Bool {
    guard let other = other as? LiveContextAXElement else { return false }
    return CFEqual(element, other.element)
  }

  func focusedWindowTitle() -> String? {
    guard let window = answer(for: kAXFocusedWindowAttribute as String).value,
          CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
    // CFGetTypeID check above ensures this is an AXUIElement
    return LiveContextAXElement(window as! AXUIElement).answer(for: kAXTitleAttribute as String).text
  }

  /// The top-level element first: for a sheet that is the sheet, a window of its own, while the
  /// window attribute names the window it is attached to.
  private static let ownerAttributes = [
    kAXTopLevelUIElementAttribute as String, kAXWindowAttribute as String
  ]

  /// The number `lookup` gives for the innermost owner that `element` reports. When that one's
  /// number or the owner itself cannot be read, the window is unknown: the next owner can be
  /// another window. Only an attribute the element does not have is passed over.
  static func windowNumber(
    of element: AXUIElement, owners: [String: ContextAXAnswer], lookup: (AXUIElement) -> Int?
  ) -> Int? {
    for name in ownerAttributes {
      guard let answer = owners[name] else { return nil }
      switch answer.error {
      case .success:
        guard let owner = answer.value, CFGetTypeID(owner) == AXUIElementGetTypeID() else {
          return nil
        }
        // CFGetTypeID check above ensures this is an AXUIElement
        return lookup(owner as! AXUIElement)
      case .noValue, .attributeUnsupported:
        continue
      default:
        return nil
      }
    }
    return lookup(element)
  }

  private func ownWindowNumber() -> Int? {
    var number = CGWindowID(0)
    guard let lookup = Self.windowLookup, lookup(element, &number) == .success, number != 0 else {
      return nil
    }
    return Int(number)
  }

  private func answer(for attribute: String) -> ContextAXAnswer {
    var value: AnyObject?
    let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
    return ContextAXAnswer(error: error, value: value)
  }

  /// One entry of a batched read. A missing attribute comes back as an AXValue holding its error.
  static func answer(fromBatched value: AnyObject) -> ContextAXAnswer {
    if CFGetTypeID(value) == CFNullGetTypeID() { return ContextAXAnswer(error: .noValue, value: nil) }
    if CFGetTypeID(value) == AXValueGetTypeID() {
      // CFGetTypeID check above ensures this is an AXValue
      let axValue = value as! AXValue
      var error = AXError.failure
      if AXValueGetType(axValue) == .axError {
        AXValueGetValue(axValue, .axError, &error)
        return ContextAXAnswer(error: error, value: nil)
      }
    }
    return ContextAXAnswer(error: .success, value: value)
  }
}
