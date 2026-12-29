import Foundation

/// Whether this Mac can run the model.
enum LocalCleanupSupport: Equatable, Sendable {
  case supported
  case needsAppleSilicon
  case needsMemory

  /// The model takes about 4 GB while it works, beside the speech model and the user's own apps.
  static let minimumMemory: UInt64 = 16 << 30

  static func resolve(
    memory: UInt64 = ProcessInfo.processInfo.physicalMemory,
    isAppleSilicon: Bool = QwenASRManager.isAppleSilicon
  ) -> LocalCleanupSupport {
    guard isAppleSilicon else { return .needsAppleSilicon }
    return memory >= minimumMemory ? .supported : .needsMemory
  }

  var reason: String? {
    switch self {
    case .supported: return nil
    case .needsAppleSilicon: return "Needs a Mac with Apple silicon."
    case .needsMemory: return "Needs a Mac with at least 16 GB of memory."
    }
  }
}
