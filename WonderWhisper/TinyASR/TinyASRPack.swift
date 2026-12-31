import Foundation

/// One TinyASR download: a recognizer that knows a few languages. TinyASR has no model for all of
/// them, so the dictation language decides which pack is used (`TinyASRLanguage`).
struct TinyASRPack: Hashable, Identifiable, Sendable {
  let id: String
  /// The languages the app uses this pack for, as the library names them.
  let languages: [String]
  let recognizer: TinyASRModelFile

  init(id: String, languages: [String], recognizer: TinyASRModelFile) {
    self.id = id
    self.languages = languages
    self.recognizer = recognizer
  }

  private init(
    _ id: String, _ languages: [String], _ download: Int64, _ sha256: String, _ bytes: Int64
  ) {
    self.init(id: id, languages: languages, recognizer: TinyASRModelFile(
      name: "\(id).tzf", downloadBytes: download, sha256: sha256, bytes: bytes))
  }

  /// Everything the pack needs on disk.
  var files: [TinyASRModelFile] { [recognizer] + TinyASRModelFile.shared }

  /// "English, Russian and Ukrainian".
  var languageNames: String {
    languages.map(TinyASRLanguage.name(of:))
      .formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
  }

  /// English, and what Auto-detect uses.
  static let english = TinyASRPack(
    "en-ru-uk", ["en", "ru", "uk"], 33_400_935,
    "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53", 38_257_705)

  /// Sizes and checksums of `TinyASRModelFile.revision`. A language of a pack listed here is
  /// offered in Settings while TinyASR is chosen (`TranscriptionLanguageOption.offered`).
  static let all: [TinyASRPack] = [
    english,
    TinyASRPack(
      "ar", ["ar"], 31_288_180,
      "ab77dcb6a17fd2b4b0d0ecf1534f6b1147ab28dbabcd6e5a4c4340bdd5eeb4e3", 47_732_701),
    TinyASRPack(
      "pl-cs-sk", ["pl", "cs", "sk"], 31_813_763,
      "66ecf9a7b787e9dc77e8b1eb56357e38f309101ea8c531825b34961f8da891fd", 39_697_123),
    TinyASRPack(
      "nl-sv-no-da-is-af", ["nl", "sv", "no", "da", "is", "af"], 38_278_216,
      "f3953e13b986071c11fc333ae6d9ca973fc0a67e9364fb5203e4ac7082e8d234", 42_774_575),
    TinyASRPack(
      "fr-de", ["fr", "de"], 32_274_593,
      "bad824503ae2250abab9004e36e863746e540209e01200a2294314e185a6b226", 37_013_290),
    TinyASRPack(
      "en-es-it-pt", ["es", "it", "pt"], 32_201_841,
      "7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20", 36_923_569),
    TinyASRPack(
      "fa", ["fa"], 35_815_690,
      "88dce8f9af55e337f325834222808017fe5764a35e5a8ac52375b4779808e71f", 40_114_515),
    TinyASRPack(
      "hi-mr-ur", ["hi", "mr", "ur"], 31_845_582,
      "e3e961db0dfb0fc7508b70015280a1e7aae97d5a458840ca08b7d475e59a94ed", 42_916_681),
    TinyASRPack(
      "id-ms", ["id", "ms"], 31_307_736,
      "5f4dc3a9a59b4ffbac3dfcef3cbd487c1859cb3967f38c1400e7a85230ae7eac", 37_020_915),
    TinyASRPack(
      "ja", ["ja"], 38_764_152,
      "a45ae9ceefd835f445129186d305162ee40a2c7603b2c8bd762e4a51cbb303d7", 43_302_166),
    TinyASRPack(
      "ko", ["ko"], 37_771_646,
      "90628502ceb88b0d06f7d47a0d01f2a2c5be7ff5df940050c8a58837396a24f0", 42_241_406),
    TinyASRPack(
      "bg-sr-hr-bs-sl-mk", ["bg", "sr", "hr", "bs", "sl", "mk"], 36_792_910,
      "5a0818f88129b4ca15a6e5684901329a056661d9b8b8025d69ac8bb242d9d189", 41_178_617),
    TinyASRPack(
      "ro-sq", ["ro", "sq"], 36_809_390,
      "3ded1e7a2330cf38ebabbf1521d90f91ab6f3c32fbf01be009910fc190546d91", 41_175_750),
    TinyASRPack(
      "th-lo", ["th", "lo"], 36_804_870,
      "0293cfe94a3a344c308365e348570427d6436f7bcc737da961d69eedc4c2b7d8", 41_183_271),
    TinyASRPack(
      "tr-az", ["tr", "az"], 31_313_496,
      "8c24de3262e4615cb0734a32be7ebf9e48eaddf60d9a9bfd4f95d16bb0691a78", 37_020_527),
    TinyASRPack(
      "vi", ["vi"], 36_794_068,
      "57435cb0ccc03aabd571b15fe550dcb5474f7abc75d4e7f541aaa7d5cf6d25fe", 41_179_177)
  ]
}
