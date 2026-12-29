import ApplicationServices

/// What is known after one way of inserting text was tried. Only `notSent` lets another way be
/// tried: after anything else the text may be in the app already, and trying again would put it
/// there twice.
enum PasteAttempt: Equatable {
  case sent
  /// The app certainly got nothing.
  case notSent
  /// The app was asked, and it is not known whether it did it.
  case unconfirmed

  /// Reads the answer to an Accessibility call that changes the app. An app that is too slow to
  /// answer (`cannotComplete`) usually still does what it was asked, and `failure` says nothing.
  init(_ error: AXError) {
    switch error {
    case .success:
      self = .sent
    case .illegalArgument, .invalidUIElement, .attributeUnsupported, .actionUnsupported,
         .notImplemented, .apiDisabled, .noValue:
      self = .notSent
    default:
      self = .unconfirmed
    }
  }
}
