import Foundation
import Testing
@testable import WonderWhisper

/// Issue #265: a prompt template holds the Header as well as the rules and the Footer. All texts are
/// made up.
@MainActor
@Suite(.serialized)
struct PromptTemplateHeaderTests {
  /// A template as versions before issue #265 read and write it.
  struct EarlierTemplate: Codable {
    let id: UUID
    var name: String
    var rules: String
    var footer: String
    var source: String
  }

  private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
    let name = "PromptTemplateHeaderTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    try body(defaults)
  }

  /// A view model with a prompt and templates of its own, put back afterwards.
  private func withViewModel(_ body: (DictationViewModel) throws -> Void) rethrows {
    let vm = DictationViewModel()
    let (before, templates) = (vm.simpleDictation, vm.customDictationPromptTemplates)
    defer {
      vm.customDictationPromptTemplates = templates
      vm.updateDictationHeader(before.header)
      vm.updateSimpleRules(kind: .dictation, text: before.rules)
      vm.updateDictationFooter(before.footer)
    }
    vm.customDictationPromptTemplates = []
    vm.updateDictationHeader("Header in use")
    vm.updateSimpleRules(kind: .dictation, text: "- Rule in use")
    vm.updateDictationFooter("Footer in use")
    try body(vm)
  }

  // MARK: - Storage

  @Test func templatesAreReadBackWithTheirHeaders() throws {
    try withDefaults { defaults in
      let templates = [
        SimplePromptTemplate(name: "Letters", header: "Write letters.", rules: "- One", footer: "End"),
        SimplePromptTemplate(name: "Emptied header", header: "", rules: "- Two", footer: ""),
        SimplePromptTemplate(name: "No header", rules: "- Three", footer: "End")
      ]
      SimplePromptTemplateStore.save(templates, to: defaults)
      #expect(SimplePromptTemplateStore.load(from: defaults) == templates)

      // A header goes with its template.
      SimplePromptTemplateStore.save(Array(templates.suffix(1)), to: defaults)
      #expect(SimplePromptTemplateStore.load(from: defaults) == Array(templates.suffix(1)))
      #expect(defaults.object(forKey: SimpleDefaultsKey.dictationPromptTemplateHeaders) == nil)
    }
  }

  @Test func templatesSavedByAnEarlierVersionHaveNoHeader() throws {
    try withDefaults { defaults in
      let id = UUID()
      let stored = #"[{"id":"\#(id.uuidString)","name":"Old one","rules":"- Old rule","#
        + #""footer":"Old footer","source":"custom"}]"#
      defaults.set(Data(stored.utf8), forKey: "simple.dictation.promptTemplates")
      #expect(SimplePromptTemplateStore.load(from: defaults)
        == [SimplePromptTemplate(id: id, name: "Old one", rules: "- Old rule", footer: "Old footer")])
    }
  }

  /// An earlier version decodes the list, changes it and writes all of it again.
  @Test func headersOutliveAnEditInAnEarlierVersion() throws {
    try withDefaults { defaults in
      var template = SimplePromptTemplate(
        name: "Letters", header: "Write letters.", rules: "- One", footer: "End"
      )
      SimplePromptTemplateStore.save([template], to: defaults)

      let key = "simple.dictation.promptTemplates"
      var earlier = try JSONDecoder().decode(
        [EarlierTemplate].self, from: try #require(defaults.data(forKey: key))
      )
      earlier[0].rules = "- Changed there"
      defaults.set(try JSONEncoder().encode(earlier), forKey: key)

      template.rules = "- Changed there"
      #expect(SimplePromptTemplateStore.load(from: defaults) == [template])
    }
  }

  // MARK: - Saving, editing and choosing

  @Test func savingKeepsWhatWasTypedAndUsesIt() throws {
    try withViewModel { vm in
      vm.addDictationPromptTemplate(
        name: " Letters ", header: "Typed header", rules: "- Typed rule", footer: "Typed footer"
      )
      let saved = try #require(vm.customDictationPromptTemplates.first)
      #expect(saved.name == "Letters" && saved.header == "Typed header")
      #expect(saved.rules == "- Typed rule" && saved.footer == "Typed footer")
      #expect(vm.selectedDictationPromptTemplateID == saved.id)
      #expect(vm.simpleDictation.header == "Typed header")
      #expect(vm.simpleDictation.rules == "- Typed rule")
      #expect(vm.simpleDictation.footer == "Typed footer")
    }
  }

  @Test func choosingATemplateUsesItsWholePrompt() {
    withViewModel { vm in
      let template = SimplePromptTemplate(
        name: "Letters", header: "Template header", rules: "- Template rule", footer: "Template footer"
      )
      vm.customDictationPromptTemplates = [template]
      let command = vm.simpleCommand

      vm.applyDictationPromptTemplate(id: template.id)
      #expect(vm.simpleDictation.header == "Template header")
      #expect(vm.simpleDictation.rules == "- Template rule")
      #expect(vm.simpleDictation.footer == "Template footer")
      #expect(vm.simpleCommand == command)
    }
  }

  @Test(arguments: ["Header in use", ""])
  func aTemplateWithoutAHeaderLeavesTheOneInUse(header: String) {
    withViewModel { vm in
      vm.updateDictationHeader(header)
      let old = SimplePromptTemplate(name: "Old one", rules: "- Old rule", footer: "Old footer")
      vm.customDictationPromptTemplates = [old]

      let builtIn = SimplePromptTemplateLibrary.builtInDictationTemplates.map(\.id)
      for id in [old.id] + builtIn {
        vm.applyDictationPromptTemplate(id: id)
        #expect(vm.simpleDictation.header == header)
      }

      // Editing something else gives it no header either.
      vm.applyDictationPromptTemplate(id: old.id)
      vm.updateDictationPromptTemplate(
        id: old.id, name: "Renamed", header: nil, rules: "- New rule", footer: "Old footer"
      )
      #expect(vm.customDictationPromptTemplates.first?.header == nil)
      #expect(vm.simpleDictation.header == header && vm.simpleDictation.rules == "- New rule")
    }
  }

  /// Emptied is a choice: the header box is empty and the default is sent, as on the page.
  @Test func anEmptyHeaderInATemplateEmptiesTheOneInUse() {
    withViewModel { vm in
      let template = SimplePromptTemplate(name: "Emptied", header: "", rules: "- Rule", footer: "End")
      vm.customDictationPromptTemplates = [template]
      vm.applyDictationPromptTemplate(id: template.id)
      #expect(vm.simpleDictation.header == "")
      #expect(SimpleModeDefaults.effectiveSettings(vm.simpleDictation, for: .dictation).header
        == SimpleModeDefaults.systemHeader(for: .dictation))
    }
  }

  @Test func editingAHeaderReachesThePromptOnlyWhenTheTemplateIsInUse() {
    withViewModel { vm in
      let used = SimplePromptTemplate(name: "Used", header: "One", rules: "- One", footer: "End")
      let other = SimplePromptTemplate(name: "Other", header: "Two", rules: "- Two", footer: "End")
      vm.customDictationPromptTemplates = [used, other]
      vm.applyDictationPromptTemplate(id: used.id)

      vm.updateDictationPromptTemplate(
        id: other.id, name: "Other", header: "Two, edited", rules: "- Two", footer: "End"
      )
      #expect(vm.customDictationPromptTemplates.last?.header == "Two, edited")
      #expect(vm.simpleDictation.header == "One")

      vm.updateDictationPromptTemplate(
        id: used.id, name: "Used", header: "One, edited", rules: "- One", footer: "End"
      )
      #expect(vm.customDictationPromptTemplates.first?.header == "One, edited")
      #expect(vm.simpleDictation.header == "One, edited")

      // Renamed after the header was changed on the page.
      vm.updateDictationHeader("Changed on the page")
      vm.updateDictationPromptTemplate(
        id: used.id, name: "Renamed", header: "One, edited", rules: "- One", footer: "End"
      )
      #expect(vm.simpleDictation.header == "Changed on the page")
    }
  }
}
