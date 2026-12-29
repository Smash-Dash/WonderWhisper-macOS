import Foundation
import Testing
@testable import WonderWhisper

/// No template is lost because of its name. All texts are made up.
@MainActor
@Suite(.serialized)
struct PromptTemplateNameTests {
  private static let key = SimpleDefaultsKey.dictationPromptTemplates

  /// The list as an earlier version stores it, with names that version let through.
  private static func earlierList(_ names: [String]) throws -> Data {
    try JSONEncoder().encode(names.enumerated().map { index, name in
      PromptTemplateHeaderTests.EarlierTemplate(
        id: UUID(), name: name, rules: "- Rule \(index)", footer: "Footer \(index)", source: "custom"
      )
    })
  }

  @Test func templatesWithTheSameNameAreAllReadBack() throws {
    let suite = "PromptTemplateNameTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(try Self.earlierList(["Letters", "letters ", "Letters", "  "]), forKey: Self.key)

    let loaded = SimplePromptTemplateStore.load(from: defaults)
    #expect(loaded.map(\.name) == ["Letters", "letters", "Letters", "Untitled"])
    #expect(loaded.map(\.rules) == ["- Rule 0", "- Rule 1", "- Rule 2", "- Rule 3"])

    SimplePromptTemplateStore.save(loaded, to: defaults)
    #expect(SimplePromptTemplateStore.load(from: defaults) == loaded)
  }

  /// Received through sync, then another template is saved, which writes this whole list. Other suites
  /// use the same preferences, so nothing is awaited and what was written is not read here.
  @Test func templatesWithTheSameNameOutliveSyncAndTheNextEdit() throws {
    let defaults = AppConfig.defaults
    let keys = [Self.key, SimpleDefaultsKey.dictationPromptTemplateHeaders]
    defer { keys.forEach { defaults.removeObject(forKey: $0) } }
    let vm = DictationViewModel()
    let before = vm.simpleDictation
    defer {
      vm.updateDictationHeader(before.header)
      vm.updateSimpleRules(kind: .dictation, text: before.rules)
      vm.updateDictationFooter(before.footer)
    }

    defaults.set(try Self.earlierList(["Letters", "Letters"]), forKey: Self.key)
    vm.applySyncedSettings(changedKeys: [Self.key])
    #expect(vm.customDictationPromptTemplates.map(\.rules) == ["- Rule 0", "- Rule 1"])

    vm.addDictationPromptTemplate(name: "Notes", header: nil, rules: "- Rule 2", footer: "")
    #expect(vm.customDictationPromptTemplates.map(\.rules)
      == ["- Rule 0", "- Rule 1", "- Rule 2"])
  }

  @Test func aTakenNameGetsANumberWhenItIsSaved() throws {
    let vm = DictationViewModel()
    let (before, templates) = (vm.simpleDictation, vm.customDictationPromptTemplates)
    defer {
      vm.customDictationPromptTemplates = templates
      vm.updateDictationHeader(before.header)
      vm.updateSimpleRules(kind: .dictation, text: before.rules)
      vm.updateDictationFooter(before.footer)
    }
    vm.customDictationPromptTemplates = []
    func names() -> [String] { vm.customDictationPromptTemplates.map(\.name) }

    for name in ["Letters", "letters", "Letters", "Medium cleanup"] {
      vm.addDictationPromptTemplate(name: name, header: nil, rules: "- Rule", footer: "")
    }
    #expect(names() == ["Letters", "letters 2", "Letters 3", "Medium cleanup 2"])

    // Its own name is not taken, and only a rename is numbered.
    func rename(_ index: Int, to name: String) {
      let id = vm.customDictationPromptTemplates[index].id
      vm.updateDictationPromptTemplate(id: id, name: name, header: nil, rules: "- New", footer: "")
    }
    rename(0, to: "LETTERS")
    #expect(names()[0] == "LETTERS")
    rename(3, to: "Letters")
    #expect(names()[3] == "Letters 4")

    vm.customDictationPromptTemplates = ["Same", "Same"].map {
      SimplePromptTemplate(name: $0, rules: "- Rule", footer: "")
    }
    rename(1, to: "Same")
    #expect(names() == ["Same", "Same"])
  }
}
