import AppKit
import Foundation
import SwiftUI
import Testing
@testable import WonderWhisper

/// Settings › Transcription with TinyASR, used the way a person does but off screen (see
/// `SettingsClickStage`): choosing it, its language, and the model's download and delete.
@MainActor
@Suite(.serialized)
struct TranscriptionSettingsClickTests {
  private typealias Pane = TranscriptionSettingsPane.ControlID
  private typealias Row = LocalModelStatusRow.ControlID

  @Test func tinyASRIsChosenAndTheLanguageDecidesItsPack() async throws {
    let vm = CommandLLMSettingsTests.viewModel()
    let (choice, language) = (vm.transcriptionChoice, vm.transcriptionLanguage)
    defer {
      vm.selectTranscriptionChoice(choice)
      vm.transcriptionLanguage = language
    }
    vm.transcriptionLanguage = "en"
    let stage = SettingsClickStage(TranscriptionSettingsPane(vm: vm))
    defer { stage.close() }
    await stage.settle()

    try await stage.choose("TinyASR (Real-time On-device)", in: Pane.model)
    #expect(vm.simpleVoiceEngine == .tinyASRLocal && vm.transcriptionChoice == .engine(.tinyASRLocal))
    #expect(try await stage.selected(Pane.model) == "TinyASR (Real-time On-device)")
    #expect(stage.has(Row.download) && !stage.has(Row.delete), "nothing is downloaded")

    try await stage.choose("French (fr)", in: Pane.language)
    #expect(vm.transcriptionLanguage == "fr" && stage.has(Row.download))
    try await stage.choose("Ukrainian (uk)", in: Pane.language)
    #expect(vm.transcriptionLanguage == "uk" && stage.has(Row.download))
    try await stage.choose("Filipino (fil)", in: Pane.language)
    #expect(!stage.has(Row.download), "no pack knows it, so there is nothing to download")
    #expect(!stage.window.isKeyWindow && !NSApp.isActive)
  }

  @Test func aPackIsDownloadedFromItsRowAndCanThenBeDeleted() async throws {
    let (gate, disk) = (TranscriptionModelStatusTests.DownloadGate(), TranscriptionModelStatusTests.Disk())
    let model = LocalTranscriptionModel.tinyASR(.english)
    let center = TranscriptionModelStatusCenter(
      downloader: { model, force, report in
        try await gate.run(model, force: force, report: report)
        disk.set(model, true)
      }, filesPresent: { disk.contains($0) }, remover: { disk.set($0, false) })
    let stage = SettingsClickStage(
      Form { LocalModelStatusRow(model: model, status: center) }.formStyle(.grouped))
    defer { stage.close() }
    await stage.settle()
    #expect(!stage.has(Row.delete))

    await stage.click(try stage.centre(of: Row.download))
    await stage.settle()
    #expect(gate.isWaiting(model) && center.status(for: model) == .downloading(progress: nil))
    #expect(!stage.has(Row.download) && !stage.has(Row.delete))
    gate.finish(model)
    await stage.settle()
    #expect(center.status(for: model) == .downloaded)
    #expect(stage.has(Row.delete) && !stage.has(Row.download))

    await center.delete(model)
    await stage.settle()
    #expect(stage.has(Row.download) && !stage.has(Row.delete))
    #expect(!stage.window.isKeyWindow && !NSApp.isActive)
  }
}
