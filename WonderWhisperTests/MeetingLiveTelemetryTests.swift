import Combine
import Foundation
import Testing
@testable import WonderWhisper

/// Live previews and audio levels publish on `MeetingLiveTelemetry`, never through the
/// coordinator every meeting view reads; the overlay panels exist only once a meeting needs
/// them.
@MainActor
struct MeetingLiveTelemetryTests {
  private func makeCoordinator() async -> (MeetingCoordinator, URL) {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("MeetingLiveTelemetryTests-\(UUID().uuidString)", isDirectory: true)
    let coordinator = MeetingCoordinator(store: MeetingSessionStore(rootDirectory: root))
    // Let the initial (empty) load finish so its own publishes are not counted below.
    for _ in 0..<200 where coordinator.isLoadingSessions {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return (coordinator, root)
  }

  #if DEBUG
  @Test func finalBatchesLeaveSearchAloneAndStopFlushesCorrections() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = MeetingSessionStore(rootDirectory: root)
    let coordinator = MeetingCoordinator(store: store)
    for _ in 0..<200 where coordinator.isLoadingSessions {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(!coordinator.isLoadingSessions)
    defer { try? FileManager.default.removeItem(at: root) }
    let savedNotes = coordinator.generateMeetingNotes
    let savedExport = coordinator.automaticallyExportToObsidian
    let savedSpeakerPass = coordinator.localSpeakerPassEnabled
    defer {
      coordinator.generateMeetingNotes = savedNotes
      coordinator.automaticallyExportToObsidian = savedExport
      coordinator.localSpeakerPassEnabled = savedSpeakerPass
    }
    coordinator.generateMeetingNotes = false
    coordinator.automaticallyExportToObsidian = false
    coordinator.localSpeakerPassEnabled = false
    let session = MeetingSession(title: "Planning", recordingStartedAt: Date())
    let id = session.id
    let run = UUID()
    try await store.beginRecording(session, runID: run, resuming: false)
    coordinator.startSimulatedRecording(session, runID: run)
    let search = {
      _ = TimelineItem.items(entries: [], meetings: coordinator.timelineMeetingSummaries,
                             filter: .meetings, search: "planning")
    }
    func token(_ text: String, _ time: Double) -> MeetingTranscriptToken {
      MeetingTranscriptToken(source: .microphone, startTime: time, endTime: time + 0.3, text: text)
    }
    let a = token("a", 0), b = token("b", 1), c = token("c", 1), d = token("d", 3)
    let revised = token("corrected", 1)
    let fired = observationFires(reading: search) {
      coordinator.receive(tokens: [a], for: id, runID: run)
      coordinator.receive(tokens: [b, d], for: id, runID: run)
      coordinator.receive(tokens: [c], for: id, runID: run)
      coordinator.receive(tokens: [d], for: id, runID: UUID())
      coordinator.receive(corrections: [.init(replacedTokenIDs: [c.id], replacement: revised)],
                          for: id, runID: run)
    }
    #expect(!fired)
    let expected = [a, b, revised, d]
    coordinator.selectedSessionID = nil
    coordinator.trimTranscripts(memoryPressure: true)
    #expect(coordinator.activeSession?.transcriptTokens == expected)
    #expect(observationFires(reading: search) { coordinator.updateTitle("Plan", for: id) })
    #expect(observationFires(reading: search) { coordinator.updateAttendees("Guest", for: id) })
    #expect(observationFires(reading: search) { coordinator.updateManualNotes("Planning", for: id) })
    await coordinator.stopMeeting(expectedRunID: run)
    #expect(coordinator.timelineMeetingSummaries.first?.status != .recording)
    for _ in 0..<200 where coordinator.timelineMeetingSummaries.first?.status != .completed {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(coordinator.timelineMeetingSummaries.first?.status == .completed)
    #expect(try await store.loadTranscript(for: id) == expected)
  }
  #endif

  @Test func telemetryUpdatesNeverInvalidateCoordinatorReaders() async {
    let (coordinator, root) = await makeCoordinator()
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(!coordinator.isLoadingSessions)

    var telemetryChanges = 0
    let telemetrySink = coordinator.liveTelemetry.objectWillChange.sink { _ in telemetryChanges += 1 }
    defer { telemetrySink.cancel() }

    let coordinatorFired = observationFires(reading: {
      _ = coordinator.sessions
      _ = coordinator.activeSessionID
      _ = coordinator.statusMessage
      _ = coordinator.contextCards
      _ = coordinator.overlayMinimizedSessionID
      _ = coordinator.isMicrophoneMuted
      _ = coordinator.captureWarning
    }) {
      for step in 0..<30 {
        coordinator.liveTelemetry.setAudioLevel(Float(step) / 30, for: .microphone)
        coordinator.liveTelemetry.setPreview("word \(step)", for: .systemAudio)
      }
      coordinator.liveTelemetry.reset()
    }

    #expect(telemetryChanges > 0)
    #expect(!coordinatorFired)
  }

  @Test func repeatedValuesPublishNothingAndLevelsAreClamped() {
    let telemetry = MeetingLiveTelemetry()
    var changes = 0
    let sink = telemetry.objectWillChange.sink { _ in changes += 1 }
    defer { sink.cancel() }

    telemetry.setPreview("hello", for: .microphone)
    telemetry.setPreview("hello", for: .microphone)
    telemetry.setPreview("", for: .systemAudio)  // nothing to remove
    #expect(changes == 1)
    #expect(telemetry.transcriptPreviews == [.microphone: "hello"])

    telemetry.setAudioLevel(4, for: .microphone)
    telemetry.setAudioLevel(1, for: .microphone)
    telemetry.setAudioLevel(-2, for: .systemAudio)
    #expect(changes == 3)
    #expect(telemetry.audioLevels == [.microphone: 1, .systemAudio: 0])
    #expect(telemetry.peakAudioLevel == 1)

    telemetry.setPreview("", for: .microphone)
    #expect(telemetry.transcriptPreviews.isEmpty)
    telemetry.reset()
    telemetry.reset()
    #expect(changes == 5)
    #expect(telemetry.audioLevels.isEmpty)
    #expect(telemetry.peakAudioLevel == 0)
  }

  @Test func overlayPanelsAreNotCreatedBeforeTheFirstMeeting() async {
    let (coordinator, root) = await makeCoordinator()
    defer { try? FileManager.default.removeItem(at: root) }
    let overlay = MeetingOverlayWindowController(coordinator: coordinator)

    #expect(coordinator.activeSessionID == nil)
    #expect(!overlay.hasAllocatedPanels)
    #expect(!overlay.hasMountedContent)
    // Live updates with no meeting on screen still create nothing.
    coordinator.liveTelemetry.setAudioLevel(0.5, for: .microphone)
    coordinator.minimizeMeetingOverlayForCurrentSession()
    coordinator.restoreMeetingOverlayForCurrentSession()
    #expect(!overlay.hasAllocatedPanels)
  }

  /// Regression: a new NSPanel already has a plain content view, which must not be taken for
  /// mounted SwiftUI content. Nothing here orders a window on screen.
  @Test func panelsMountTheirSwiftUIContentOnFirstUseAndUnmountWhenHidden() async {
    let (coordinator, root) = await makeCoordinator()
    defer { try? FileManager.default.removeItem(at: root) }
    let overlay = MeetingOverlayWindowController(coordinator: coordinator)

    overlay.mountCompanionContent()
    #expect(overlay.hasAllocatedPanels)
    #expect(overlay.companionContentIsMounted)
    #expect(!overlay.bubbleContentIsMounted)

    // Minimising: the companion is unmounted and the bubble mounted.
    overlay.hidePanel()
    overlay.mountBubbleContent()
    #expect(!overlay.companionContentIsMounted)
    #expect(overlay.bubbleContentIsMounted)

    // Restoring mounts the companion again; ending the meeting unmounts both.
    overlay.hideBubble()
    overlay.mountCompanionContent()
    #expect(overlay.companionContentIsMounted && !overlay.bubbleContentIsMounted)
    overlay.hidePanel()
    #expect(!overlay.hasMountedContent)
  }
}
