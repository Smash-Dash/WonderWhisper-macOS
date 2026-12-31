import Foundation

/// The one language of a recognition and the pack that knows it. TinyASR never detects the
/// language itself.
struct TinyASRLanguage: Equatable, Sendable {
  let code: String
  let pack: TinyASRPack

  /// Auto-detect and no setting mean English. Nil when no pack knows the language.
  static func resolve(_ setting: String?) -> TinyASRLanguage? {
    let code = (setting ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      .replacingOccurrences(of: "_", with: "-")
    if code.isEmpty || code == "auto" { return TinyASRLanguage(code: "en", pack: .english) }
    // "pt-BR" and the like: the packs know plain languages.
    let plain = code.split(separator: "-").first.map(String.init) ?? code
    return TinyASRPack.all.first { $0.languages.contains(plain) }
      .map { TinyASRLanguage(code: plain, pack: $0) }
  }

  /// The language's English name, for messages.
  static func name(of code: String) -> String {
    TranscriptionLanguageOption.options.first { $0.code == code }?.name
      ?? Locale(identifier: "en").localizedString(forIdentifier: code) ?? code
  }
}
