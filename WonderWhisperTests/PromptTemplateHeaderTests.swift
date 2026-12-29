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

      // Only the header of a deleted template is removed.
      SimplePromptTemplateStore.removeHeader(of: templates[0].id, from: defaults)
      #expect(SimplePromptTemplateStore.load(from: defaults).map(\.header) == [nil, "", nil])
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

  /// A header can arrive before its template. Saving the templates that are there leaves it alone.
  @Test func savingKeepsAHeaderWhoseTemplateIsNotThere() throws {
    try withDefaults { defaults in
      let key = SimpleDefaultsKey.dictationPromptTemplateHeaders
      let awaited = SimplePromptTemplate(name: "Awaited", header: "Survive", rules: "- One", footer: "")
      let here = SimplePromptTemplate(name: "Here", header: "Mine", rules: "- Two", footer: "")
      for own in [here, SimplePromptTemplate(name: "No header", rules: "- Three", footer: "")] {
        defaults.set(try JSONEncoder().encode([awaited.id.uuidString: "Survive"]), forKey: key)
        SimplePromptTemplateStore.save([own], to: defaults)
        let list = try JSONEncoder().encode([awaited, own])
        defaults.set(list, forKey: SimpleDefaultsKey.dictationPromptTemplates)
        #expect(SimplePromptTemplateStore.load(from: defaults) == [awaited, own])
      }
    }
  }

  @Test func unreadableHeadersStayUntilThereIsOneToWrite() throws {
    try withDefaults { defaults in
      let key = SimpleDefaultsKey.dictationPromptTemplateHeaders
      let unreadable = Data(#"{"A":"Made-up header","B":7}"#.utf8)
      defaults.set(unreadable, forKey: key)
      var template = SimplePromptTemplate(name: "Renamed", rules: "- One", footer: "")
      SimplePromptTemplateStore.save([template], to: defaults)
      #expect(defaults.data(forKey: key) == unreadable)

      template.header = "New header"
      SimplePromptTemplateStore.save([template], to: defaults)
      #expect(SimplePromptTemplateStore.load(from: defaults) == [template])
    }
  }

  // MARK: - Saving, editing and choosing

  private enum Field: CaseIterable { case name, header, rules, footer }

  /// The template changes elsewhere, and the prompt on the page, while the sheet is open. Only what
  /// was typed in the sheet is saved and used.
  @Test(arguments: Field.allCases)
  private func theSheetSavesOnlyWhatWasChangedInIt(field: Field) throws {
    try withViewModel { vm in
      vm.addDictationPromptTemplate(name: "Opened", header: "Opened", rules: "Opened", footer: "Opened")
      let id = try #require(vm.customDictationPromptTemplates.first?.id)
      let opened = PromptTemplateDraft(
        mode: .edit(id), currentHeader: "", name: "Opened", header: "Opened", rules: "Opened",
        footer: "Opened"
      )
      vm.updateDictationHeader("On the page")
      vm.updateSimpleRules(kind: .dictation, text: "On the page")
      vm.updateDictationFooter("On the page")
      vm.customDictationPromptTemplates = [
        SimplePromptTemplate(id: id, name: "Synced", header: "Synced", rules: "Synced", footer: "Synced")
      ]

      var draft = opened
      switch field {
      case .name: draft.name = "Typed"
      case .header: draft.header = "Typed"
      case .rules: draft.rules = "Typed"
      case .footer: draft.footer = "Typed"
      }
      vm.saveDictationPromptTemplate(draft, opened: opened)

      let saved = try #require(vm.customDictationPromptTemplates.first)
      #expect(saved.name == (field == .name ? "Typed" : "Synced"))
      #expect(saved.header == (field == .header ? "Typed" : "Synced"))
      #expect(saved.rules == (field == .rules ? "Typed" : "Synced"))
      #expect(saved.footer == (field == .footer ? "Typed" : "Synced"))
      #expect(vm.simpleDictation.header == (field == .header ? "Typed" : "On the page"))
      #expect(vm.simpleDictation.rules == (field == .rules ? "Typed" : "On the page"))
      #expect(vm.simpleDictation.footer == (field == .footer ? "Typed" : "On the page"))
    }
  }

  /// A header that arrived for a template that had none when the sheet was opened.
  @Test func aHeaderThatArrivesWhileTheSheetIsOpenStays() {
    withViewModel { vm in
      let id = UUID()
      let opened = PromptTemplateDraft(
        mode: .edit(id), currentHeader: "", name: "Old one", header: nil, rules: "- Rule", footer: ""
      )
      vm.customDictationPromptTemplates = [
        SimplePromptTemplate(id: id, name: "Old one", header: "Arrived", rules: "- Rule", footer: "")
      ]
      var draft = opened
      draft.name = "Renamed"
      vm.saveDictationPromptTemplate(draft, opened: opened)
      #expect(vm.customDictationPromptTemplates.first?.header == "Arrived")
      #expect(vm.customDictationPromptTemplates.first?.name == "Renamed")
    }
  }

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
        id: old.id, name: "Renamed", rules: "- New rule"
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
      vm.updateDictationPromptTemplate(id: used.id, name: "Renamed")
      #expect(vm.simpleDictation.header == "Changed on the page")
    }
  }
}
