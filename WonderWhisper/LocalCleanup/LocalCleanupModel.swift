import Foundation

/// The clean-up model that runs inside the app: where it comes from and what a complete download
/// holds. Dictation text given to it never leaves the Mac.
struct LocalCleanupModel: Equatable, Sendable {
  struct File: Equatable, Sendable {
    let name: String
    let bytes: Int64
    let sha256: String
  }

  let id: String
  let name: String
  let repository: String
  /// The commit the sizes and hashes below belong to. Nothing else is ever downloaded.
  let revision: String
  let stopTokens: [String]
  let files: [File]

  var downloadBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

  /// The model as Settings stores it. A version of the app without this model takes everything
  /// that starts with "local:" to the server on this Mac, never to a cloud service.
  static let settingPrefix = LocalLLMServer.modelPrefix + "wonderwhisper-builtin/"

  var settingID: String { Self.settingPrefix + id }

  /// Also true for a model this version does not have, so its text stays on the Mac as well.
  static func isBuiltIn(_ setting: String) -> Bool {
    setting.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix(settingPrefix)
  }

  static func named(_ setting: String) -> LocalCleanupModel? {
    let setting = setting.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return setting == gemma.settingID ? gemma : nil
  }

  /// Gemma 4 E4B, 3.2 GB, Apache 2.0.
  static let gemma = LocalCleanupModel(
    id: "gemma-4-e4b",
    name: "Gemma 4 E4B",
    repository: "maglun/Gemma-4-E4B-it-Text-MLX-Mixed-3.40bpw",
    revision: "420d07cf551b6334f1f8b2cd2333d5c283add30b",
    stopTokens: ["<turn|>", "<eos>"],
    files: [
      File(
        name: "config.json", bytes: 25_298,
        sha256: "f0e0811d9c0da90afb2743b8801fb5fdb79b8c3fe6d72c6833f8592accb0e04b"),
      File(
        name: "generation_config.json", bytes: 208,
        sha256: "d4226bbe3117d2d253ba4609720ba82c6c4ce4627a9a6ae05387c78983ac03de"),
      File(
        name: "tokenizer_config.json", bytes: 3_082,
        sha256: "9f4fec4b1dc6ecddf8f4a92e9caea5971c0e67d81309f3f9066a2bee8c362633"),
      File(
        name: "tokenizer.json", bytes: 32_169_626,
        sha256: "cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f"),
      File(
        name: "model.safetensors", bytes: 3_172_678_276,
        sha256: "8de1a304992cc0823b5adfa9acf8ca0be00ab55561a48b925d8f28bc3b990759")
    ]
  )
}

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
