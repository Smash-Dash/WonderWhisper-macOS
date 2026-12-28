import Foundation
import Testing
@testable import WonderWhisper

/// Issue #248: one default text for the Rules of Dictation and the Instructions of Command.
struct DefaultInstructionsTests {
  private static let british = DefaultInstructions.text(americanSpelling: false)
  private static let american = DefaultInstructions.text(americanSpelling: true)

  // MARK: - The text

  @Test func onlyTheFirstLineSaysTheSpelling() {
    let british = Self.british, american = Self.american
    #expect(british.hasPrefix("Use British English and reformat the text to optimise for "))
    #expect(american.hasPrefix("Use American English and reformat the text to optimise for "))
    #expect(british.dropFirst("Use British".count) == american.dropFirst("Use American".count))
    #expect(!american.contains("British"))
    #expect(british.components(separatedBy: "\n").count == 23)
    #expect(british.components(separatedBy: "\n• ").count == 16)
    #expect(british.contains("\n• Convert dictated emojis, for example fire emoji into 🔥.\n"))
    #expect(british.contains("Cut speech-only words (openers, run-ups, check-ins) unless they add "))
    #expect(british.hasSuffix(
      "\n\nPrioritise clarity and comprehension without sacrificing important details."
    ))
    #expect(!british.contains("—") && !british.contains("  ") && !british.contains(" \n"))
    #expect(!british.contains("Singapore"))
  }

  @Test func anEditedTextIsNotTheDefault() {
    #expect(DefaultInstructions.isUnedited(Self.british + "\n"))
    #expect(DefaultInstructions.isUnedited(Self.american))
    #expect(!DefaultInstructions.isUnedited(Self.british + "\n• Sign off as D."))
    #expect(!DefaultInstructions.isUnedited(""))
  }

  @Test(arguments: [
    "GB", "IE", "AU", "NZ", "SG", "MY", "HK", "IN", "ZA", "CA"
  ])
  func britishSpellingWhereItIsWritten(region: String) {
    #expect(!DefaultInstructions.usesAmericanSpelling(in: Locale.Region(region)))
  }

  @Test func americanSpellingAnywhereElse() {
    for region in ["US", "PH", "DE", "FR", "JP", "BR", "ZZ"] {
      #expect(DefaultInstructions.usesAmericanSpelling(in: Locale.Region(region)), "\(region)")
    }
    #expect(DefaultInstructions.usesAmericanSpelling(in: nil))
    #expect(DefaultInstructions.usesAmericanSpelling
      == DefaultInstructions.usesAmericanSpelling(in: Locale.current.region))
  }

  // MARK: - Both pages

  private static func key(_ kind: SimplePromptKind) -> String {
    kind == .dictation ? SimpleDefaultsKey.dictationSettings : SimpleDefaultsKey.commandSettings
  }

  private static func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
    let name = "DefaultInstructionsTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    try body(defaults)
  }

  @MainActor @Test(arguments: SimplePromptKind.allCases)
  func aNewInstallStartsWithIt(kind: SimplePromptKind) throws {
    try Self.withDefaults { defaults in
      let loaded = DictationViewModel.loadSimpleSettings(for: kind, defaults: defaults)
      #expect(loaded.rules == DefaultInstructions.text())
      #expect(defaults.data(forKey: Self.key(kind)) == nil)
    }
  }

  /// An update never flips the spelling of a saved default, and never refills or changes what
  /// somebody wrote or cleared.
  @MainActor @Test(arguments: SimplePromptKind.allCases, [
    british, american, british + "\n• Sign off as D.", "Use short lines.\n", ""
  ])
  func savedTextStaysDownToTheBytes(kind: SimplePromptKind, rules: String) throws {
    try Self.withDefaults { defaults in
      var settings = SimpleModeDefaults.settings(for: kind)
      settings.rules = rules
      settings.enableClipboardContext = true
      let data = try JSONEncoder().encode(settings)
      defaults.set(data, forKey: Self.key(kind))
      #expect(DictationViewModel.loadSimpleSettings(for: kind, defaults: defaults) == settings)
      #expect(defaults.data(forKey: Self.key(kind)) == data)
    }
  }

  // MARK: - Dictation's earlier default

  private static func template(_ id: UUID) throws -> SimplePromptTemplate {
    try #require(SimplePromptTemplateLibrary.builtInDictationTemplates.first { $0.id == id })
  }

  /// The rules Dictation came with until now are still a template. Saved as the default they
  /// become the new one, in the British spelling they asked for.
  @MainActor @Test func theUneditedEarlierDefaultBecomesTheNewOne() throws {
    let earlier = try Self.template(SimplePromptTemplateLibrary.defaultTemplateID)
    #expect(earlier.name == "Medium cleanup", "It is no longer the default")
    #expect(earlier.rules.hasPrefix("- **Voice & Tone**\n"))
    #expect(earlier.rules.contains("- Use British spelling"))
    try Self.withDefaults { defaults in
      var settings = SimpleModeDefaults.settings(for: .dictation)
      settings.rules = earlier.rules
      settings.header = "My own header"
      settings.footer = "My own footer"
      defaults.set(try JSONEncoder().encode(settings), forKey: Self.key(.dictation))

      settings.rules = Self.british
      #expect(DictationViewModel.loadSimpleSettings(for: .dictation, defaults: defaults) == settings)
      let written = try #require(defaults.data(forKey: Self.key(.dictation)))
      #expect(try JSONDecoder().decode(SimplePromptSettings.self, from: written) == settings)
    }
  }

  /// Picked as a template it is a choice, so the next start leaves it alone.
  @MainActor @Test func theEarlierDefaultStaysWhenItWasChosenAsATemplate() throws {
    let id = SimplePromptTemplateLibrary.defaultTemplateID
    let earlier = try Self.template(id)
    let vm = CommandLLMSettingsTests.viewModel()
    let before = vm.simpleDictation, selected = vm.selectedDictationPromptTemplateID
    defer {
      vm.updateSimpleRules(kind: .dictation, text: before.rules)
      vm.updateDictationFooter(before.footer)
      vm.selectedDictationPromptTemplateID = selected
    }
    vm.applyDictationPromptTemplate(id: id)
    let chosen = vm.simpleDictation
    #expect(chosen.rules == earlier.rules + "\n")
    try Self.withDefaults { defaults in
      defaults.set(try JSONEncoder().encode(chosen), forKey: Self.key(.dictation))
      #expect(DictationViewModel.loadSimpleSettings(for: .dictation, defaults: defaults) == chosen)
    }

    // What is sent is the template as it was.
    var plain = chosen
    plain.rules = earlier.rules
    #expect(SimplePromptComposer.systemPrompt(settings: chosen)
      == SimplePromptComposer.systemPrompt(settings: plain))

    vm.applyDictationPromptTemplate(id: SimplePromptTemplateLibrary.highCleanupTemplateID)
    #expect(vm.simpleDictation.rules
      == (try Self.template(SimplePromptTemplateLibrary.highCleanupTemplateID)).rules)
  }
}
