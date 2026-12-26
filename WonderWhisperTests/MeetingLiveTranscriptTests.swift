import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
@testable import WonderWhisper

/// Runs the real computation after an optional delay or behind a gate the test opens, and
/// records what it was given. It ignores cancellation while held, like a computation that is
/// already past its last check.
private final class ScriptedTranscriptWorker: @unchecked Sendable {
  private let lock = NSLock()
  private let delay: Duration
  private var isHeld: Bool
  private var held: [CheckedContinuation<Void, Never>] = []
  private var running = 0
  private var _mostAtOnce = 0
  private var _startedCounts: [Int] = []
  private var _ranOnMainThread = false

  init(delay: Duration = .zero, isHeld: Bool = false) {
    self.delay = delay
    self.isHeld = isHeld
  }

  /// The token count of every sample, in the order the computations started.
  var startedCounts: [Int] { lock.withLock { _startedCounts } }
  var mostAtOnce: Int { lock.withLock { _mostAtOnce } }
  var ranOnMainThread: Bool { lock.withLock { _ranOnMainThread } }

  func hold() { lock.withLock { isHeld = true } }

  var isWaiting: Bool { lock.withLock { !held.isEmpty } }

  /// Let just this sample return. The next one must wait for another append.
  func releaseOne() {
    let next = lock.withLock { held.removeFirst() }
    next.resume()
  }

  func release() {
    let waiting = lock.withLock {
      isHeld = false
      defer { held = [] }
      return held
    }
    waiting.forEach { $0.resume() }
  }

  func run(_ snapshot: MeetingTranscriptSnapshot) async -> MeetingTranscriptDisplay? {
    begin(snapshot.key.tokenCount)
    await withCheckedContinuation { continuation in
      let waits = lock.withLock {
        if isHeld { held.append(continuation) }
        return isHeld
      }
      if !waits { continuation.resume() }
    }
    if delay > .zero { try? await Task.sleep(for: delay) }
    // Computed outside the task's cancellation, so only the model decides what is published.
    let result = await Task.detached { MeetingTranscriptDisplay(snapshot) }.value
    lock.withLock { running -= 1 }
    return result
  }

  private func begin(_ count: Int) {
    lock.withLock {
      running += 1
      _mostAtOnce = max(_mostAtOnce, running)
      _startedCounts.append(count)
      if Thread.isMainThread { _ranOnMainThread = true }
    }
  }
}

/// A meeting changed the way the coordinator changes it, and the model that shows it.
@MainActor
private final class LiveTranscriptFixture {
  var session: MeetingSession
  let worker: ScriptedTranscriptWorker
  private(set) var model: MeetingLiveTranscript!
  /// Every display published, in order.
  private(set) var published: [MeetingTranscriptDisplay] = []

  init(interval: Duration, worker: ScriptedTranscriptWorker, tokens: Int = 0) {
    session = MeetingSession(title: "Sync", attendees: ["Priya", "Sam"])
    self.worker = worker
    model = MeetingLiveTranscript(
      interval: interval,
      worker: { await worker.run($0) },
      readSession: { [weak self] id in self?.session.id == id ? self?.session : nil }
    )
    for _ in 0..<tokens { append() }
    model.follow(session.id)
    observe()
  }

  private func observe() {
    withObservationTracking { _ = model.display } onChange: { [weak self] in
      Task { @MainActor in
        guard let self else { return }
        self.observe()
        if let display = self.model.display, display != self.published.last {
          self.published.append(display)
        }
      }
    }
  }

  static func token(_ index: Int, at time: TimeInterval? = nil) -> MeetingTranscriptToken {
    let start = time ?? Double(index)
    return MeetingTranscriptToken(
      source: index.isMultiple(of: 2) ? .microphone : .systemAudio,
      startTime: start, endTime: start + 0.4, text: " word\(index)",
      speaker: index.isMultiple(of: 2) ? nil : "\(index % 4)"
    )
  }

  func append() { receive([Self.token(session.transcriptTokens.count)]) }

  func receive(_ batch: [MeetingTranscriptToken]) {
    let isAppend = session.appendTranscriptBatch(batch)
    model.tokensReceived(for: session.id, isAppend: isAppend)
  }

  func replace(_ edit: (inout MeetingSession) -> Void) {
    let old = session
    edit(&session)
    model.sessionReplaced(old, with: session)
  }

  /// What a reader of the authoritative session gets.
  var exact: [MeetingTranscriptBlock] {
    MeetingTranscriptFormatter.blocks(
      tokens: session.transcriptTokens, speakers: session.speakerDirectory
    )
  }

  /// The display matches the session in full, and `published` has caught up with it.
  var isExact: Bool {
    model.display?.key == MeetingTranscriptKey(session: session) && model.display?.blocks == exact
      && model.display?.speakers == session.speakerDirectory && published.last == model.display
  }
}

@MainActor
private func eventually(_ condition: () -> Bool) async -> Bool {
  for _ in 0..<1_000 {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return condition()
}

/// One at a time, so these tests add little load to the timing tests that run beside them.
@MainActor
@Suite(.serialized)
struct MeetingLiveTranscriptTests {
  /// Longer than any test waits, so a computation can only come from a prompt start.
  private static let never = Duration.seconds(600)

  // MARK: - Progress under load

  @Test func tokensFasterThanTheWorkerStillShowProgressAndStopIsExact() async throws {
    let worker = ScriptedTranscriptWorker(isHeld: true)
    defer { worker.release() }
    let fixture = LiveTranscriptFixture(interval: .milliseconds(10), worker: worker, tokens: 1)
    fixture.model.subscribe(UUID())
    // Overtake every sample, even if the main actor and worker run at very different speeds.
    for count in 1...8 {
      try #require(await eventually { worker.isWaiting })
      #expect(worker.startedCounts.last == count)
      fixture.append()
      worker.releaseOne()
      try #require(await eventually { fixture.published.last?.key.tokenCount == count })
    }
    #expect(fixture.published.count == 8)
    let counts = fixture.published.map(\.key.tokenCount)
    #expect(zip(counts, counts.dropFirst()).allSatisfy { $0 < $1 })
    #expect(worker.mostAtOnce == 1)
    #expect(!worker.ranOnMainThread)

    fixture.model.refreshNow()
    worker.release()
    #expect(await eventually { fixture.isExact })
  }

  @Test func theDirectoryAndBlocksAlwaysComeFromTheSameSample() async {
    let worker = ScriptedTranscriptWorker(delay: .milliseconds(5))
    let fixture = LiveTranscriptFixture(interval: .milliseconds(5), worker: worker)
    fixture.model.subscribe(UUID())
    for _ in 0..<40 {
      fixture.append()
      try? await Task.sleep(for: .milliseconds(3))
    }
    fixture.model.refreshNow()
    #expect(await eventually { fixture.isExact })
    for display in fixture.published {
      let tokens = Array(fixture.session.transcriptTokens.prefix(display.key.tokenCount))
      let speakers = MeetingSpeakerDirectory(tokens: tokens, attendees: ["Priya", "Sam"])
      #expect(display.speakers == speakers)
      #expect(display.blocks == MeetingTranscriptFormatter.blocks(tokens: tokens, speakers: speakers))
    }
  }

  @Test func rebuildsAreLimitedToOnePerInterval() async {
    let interval = Duration.milliseconds(200)
    let fixture = LiveTranscriptFixture(interval: interval, worker: ScriptedTranscriptWorker(), tokens: 1)
    let start = ContinuousClock.now
    fixture.model.subscribe(UUID())
    for step in 0..<100 {
      // Invalidation does not lift the limit.
      if step.isMultiple(of: 10) { fixture.replace { $0.speakerNames["microphone"] = "Name \(step)" } }
      fixture.append()
      try? await Task.sleep(for: .milliseconds(8))
    }
    let allowed = Int(start.duration(to: .now) / interval) + 1
    #expect(fixture.model.computations <= allowed)
    #expect(fixture.model.computations >= 2)
    // The last change is never lost, without anyone asking for it.
    #expect(await eventually { fixture.isExact })
  }

  @Test func stopDoesNotWaitForTheInterval() async {
    let worker = ScriptedTranscriptWorker()
    let fixture = LiveTranscriptFixture(interval: Self.never, worker: worker, tokens: 3)
    fixture.model.subscribe(UUID())
    #expect(await eventually { fixture.isExact })
    fixture.append()
    try? await Task.sleep(for: .milliseconds(50))
    #expect(!fixture.isExact)
    // Also when a computation is running, and when a correction lands behind it.
    worker.hold()
    fixture.model.refreshNow()
    #expect(await eventually { worker.startedCounts == [3, 4] })
    fixture.append()
    fixture.model.refreshNow()
    fixture.replace { $0.transcriptTokens[0] = LiveTranscriptFixture.token(90, at: 0) }
    worker.release()
    #expect(await eventually { fixture.isExact })
    #expect(worker.startedCounts == [3, 4, 5])
  }

  // MARK: - Subscribers

  @Test func twoSubscribersShareOneComputationPerSample() async {
    let worker = ScriptedTranscriptWorker()
    let fixture = LiveTranscriptFixture(interval: .milliseconds(20), worker: worker, tokens: 4)
    let companion = UUID(), page = UUID()
    fixture.model.subscribe(companion)
    fixture.model.subscribe(page)
    #expect(await eventually { fixture.isExact })
    #expect(worker.startedCounts == [4])
    fixture.append()
    #expect(await eventually { fixture.isExact })
    #expect(worker.startedCounts == [4, 5])
    // One leaving changes nothing for the other.
    fixture.model.unsubscribe(companion)
    fixture.append()
    #expect(await eventually { fixture.isExact })
    #expect(worker.startedCounts == [4, 5, 6])
  }

  @Test func nothingIsComputedWithoutASubscriber() async {
    let worker = ScriptedTranscriptWorker()
    let fixture = LiveTranscriptFixture(interval: .milliseconds(5), worker: worker, tokens: 5)
    fixture.model.refreshNow()
    fixture.replace { $0.speakerNames["microphone"] = "Dana" }
    try? await Task.sleep(for: .milliseconds(60))
    #expect(worker.startedCounts.isEmpty)
  }

  @Test func aTimerArmedBeforeTheTabWasHiddenDoesNotFire() async {
    let fixture = LiveTranscriptFixture(
      interval: .milliseconds(500), worker: ScriptedTranscriptWorker(), tokens: 1
    )
    let tab = UUID()
    fixture.model.subscribe(tab)
    // On a stalled machine the interval may already be over, so the append computes at once
    // instead of arming the timer. Try again until one arms it.
    var computations: Int
    repeat {
      #expect(await eventually { fixture.isExact })
      computations = fixture.model.computations
      fixture.append()
    } while fixture.model.computations != computations
    fixture.model.unsubscribe(tab)
    try? await Task.sleep(for: .milliseconds(700))
    #expect(fixture.model.computations == computations)
  }

  @Test func leavingAndRejoiningDropsTheOldResultAndStartsAtOnce() async {
    let worker = ScriptedTranscriptWorker(isHeld: true)
    let fixture = LiveTranscriptFixture(interval: Self.never, worker: worker, tokens: 2)
    let tab = UUID()
    fixture.model.subscribe(tab)
    #expect(await eventually { worker.startedCounts == [2] })
    fixture.model.unsubscribe(tab)
    fixture.append()
    fixture.model.subscribe(tab)
    // The first computation still runs, so the second waits rather than overlapping it.
    try? await Task.sleep(for: .milliseconds(30))
    #expect(worker.startedCounts == [2])
    worker.release()
    #expect(await eventually { fixture.isExact })
    #expect(worker.startedCounts == [2, 3])
    #expect(worker.mostAtOnce == 1)
    #expect(fixture.published.map(\.key.tokenCount) == [3])
  }

  // MARK: - Invalidation

  @Test(arguments: ["correction", "late insert", "rename", "merge", "attendees", "user name"])
  func aChangeThatIsNotAnAppendDropsTheRunningResult(_ change: String) async {
    let worker = ScriptedTranscriptWorker(isHeld: true)
    let fixture = LiveTranscriptFixture(interval: .milliseconds(1), worker: worker, tokens: 6)
    fixture.model.subscribe(UUID())
    #expect(await eventually { worker.startedCounts == [6] })
    let outdated = MeetingTranscriptKey(session: fixture.session)
    switch change {
    case "correction":
      // Same count, same ids elsewhere: only the revision tells.
      fixture.replace { $0.transcriptTokens[2] = LiveTranscriptFixture.token(80, at: 2) }
    case "late insert":
      fixture.receive([LiveTranscriptFixture.token(81, at: 1.5)])
    case "rename":
      fixture.replace { $0.speakerNames["systemAudio:1"] = "Priya" }
    case "merge":
      fixture.replace { $0.speakerMerges["systemAudio:3"] = "systemAudio:1" }
    case "attendees":
      fixture.replace { $0.attendees = ["Priya"] }
    default:
      fixture.model.inputsChanged()
    }
    worker.release()
    #expect(await eventually { fixture.isExact && !fixture.published.isEmpty })
    #expect(worker.startedCounts.count == 2)
    if change != "user name" { #expect(!fixture.published.map(\.key).contains(outdated)) }
    #expect(fixture.published.count == 1)
  }

  @Test func anAppendKeepsTheRunningResultAndNotesCostNothing() async {
    let worker = ScriptedTranscriptWorker(isHeld: true)
    let fixture = LiveTranscriptFixture(interval: .milliseconds(1), worker: worker, tokens: 2)
    fixture.model.subscribe(UUID())
    #expect(await eventually { worker.startedCounts == [2] })
    fixture.append()
    worker.release()
    #expect(await eventually { fixture.isExact && fixture.published.count == 2 })
    #expect(fixture.published.map(\.key.tokenCount) == [2, 3])

    fixture.replace { $0.manualNotesMarkdown = "Budget" }
    fixture.replace { $0.title = "Budget sync" }
    try? await Task.sleep(for: .milliseconds(40))
    #expect(worker.startedCounts == [2, 3])
  }

  @Test func appendTranscriptBatchReportsWhetherItOnlyAppended() {
    var session = MeetingSession(title: "Sync")
    func token(_ time: Double) -> MeetingTranscriptToken { LiveTranscriptFixture.token(0, at: time) }
    let batches = [
      [token(1), token(4)],
      [token(4)],  // a tie goes after
      [],
      [token(3), token(9)],
      [token(12), token(10)]  // disorder within the batch
    ]
    let appended = batches.map { session.appendTranscriptBatch($0) }
    #expect(appended == [true, true, true, false, true])
    #expect(session.transcriptTokens.map(\.startTime) == [1, 3, 4, 4, 9, 10, 12])
  }

  @Test func anotherMeetingOrANewRunNeverShowsTheOldResult() async {
    let worker = ScriptedTranscriptWorker(isHeld: true)
    let fixture = LiveTranscriptFixture(interval: Self.never, worker: worker, tokens: 2)
    let first = fixture.session
    fixture.model.subscribe(UUID())
    #expect(await eventually { worker.startedCounts == [2] })

    fixture.session = MeetingSession(title: "Next", transcriptTokens: (0..<5).map {
      LiveTranscriptFixture.token($0)
    })
    fixture.model.follow(fixture.session.id)
    worker.release()
    #expect(await eventually { fixture.isExact })
    #expect(fixture.published.map(\.key.sessionID) == [fixture.session.id])
    #expect(fixture.model.display(for: first.id) == nil)

    // The same meeting resumed: a result from before the resume is dropped too.
    worker.hold()
    fixture.append()
    fixture.model.refreshNow()
    #expect(await eventually { worker.startedCounts == [2, 5, 6] })
    fixture.model.follow(fixture.session.id)
    #expect(fixture.model.display == nil)
    fixture.append()
    worker.release()
    #expect(await eventually { fixture.isExact })
    #expect(fixture.published.map(\.key.tokenCount) == [5, 7])
    #expect(worker.mostAtOnce == 1)
  }

  @Test func aDiscardedMeetingShowsAndComputesNothing() async {
    let worker = ScriptedTranscriptWorker(isHeld: true)
    let fixture = LiveTranscriptFixture(interval: .milliseconds(1), worker: worker, tokens: 2)
    fixture.model.subscribe(UUID())
    #expect(await eventually { worker.startedCounts == [2] })
    fixture.model.unfollow()
    worker.release()
    fixture.append()
    try? await Task.sleep(for: .milliseconds(40))
    #expect(fixture.published.isEmpty)
    #expect(fixture.model.display == nil && fixture.model.sessionID == nil)
    #expect(worker.startedCounts == [2])
  }

  @Test func aFinishedMeetingGetsItsExactDisplayThenIsLetGo() async {
    let worker = ScriptedTranscriptWorker()
    let fixture = LiveTranscriptFixture(interval: Self.never, worker: worker, tokens: 2)
    let page = UUID()
    fixture.model.subscribe(page)
    #expect(await eventually { fixture.isExact })
    fixture.append()
    fixture.replace { $0.status = .completed }
    #expect(await eventually { fixture.isExact })
    fixture.model.unsubscribe(page)
    #expect(fixture.model.display == nil && fixture.model.sessionID == nil)
  }

  // MARK: - Copy on write

  /// A sample still held when the next tokens arrive would make the recorder copy the whole
  /// transcript for every batch.
  @Test func theSampleIsReleasedBeforeItsDisplayIsPublished() async {
    let fixture = LiveTranscriptFixture(
      interval: Self.never, worker: ScriptedTranscriptWorker(), tokens: 0
    )
    let model = MeetingLiveTranscript(interval: Self.never, readSession: { [weak fixture] _ in
      fixture?.session
    })
    fixture.session.transcriptTokens = (0..<4_000).map { LiveTranscriptFixture.token($0) }
    // Grow once, so the next appends fit the spare capacity.
    fixture.append()
    model.follow(fixture.session.id)
    func address() -> UnsafeRawPointer? {
      fixture.session.transcriptTokens.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) }
    }
    let before = address()
    model.subscribe(UUID())
    #expect(await eventually { model.display != nil })
    fixture.append()
    #expect(address() == before)
    // The control: a held sample does force the copy.
    let held = MeetingTranscriptSnapshot(session: fixture.session)
    fixture.append()
    #expect(address() != before)
    #expect(held.tokens.count == 4_002)
  }

  // MARK: - The finished meeting's cache

  @Test func theCacheAdoptsAnExactLiveDisplayWithoutRegrouping() throws {
    var session = MeetingSession(title: "Sync", transcriptTokens: (0..<6).map {
      LiveTranscriptFixture.token($0)
    })
    let display = try #require(MeetingTranscriptDisplay(MeetingTranscriptSnapshot(session: session)))
    let cache = MeetingTranscriptBlockCache()
    #expect(cache.latest(for: session.id) == nil)
    cache.adopt(display)
    let speakers = cache.speakerDirectory(for: session)
    #expect(speakers == session.speakerDirectory)
    #expect(cache.blocks(for: session, speakers: speakers) == display.blocks)
    #expect(cache.blockComputations == 0)
    #expect(cache.latest(for: session.id)?.blocks == display.blocks)
    #expect(cache.latest(for: UUID()) == nil)
    // An adopted display that is no longer exact is not used.
    session.transcriptTokens.append(LiveTranscriptFixture.token(6))
    #expect(cache.blocks(for: session, speakers: cache.speakerDirectory(for: session)).count == 7)
    #expect(cache.blockComputations == 1)
  }
}

#if DEBUG
/// The coordinator reports its changes to the shared display, and the two real views read it.
@MainActor
@Suite(.serialized)
struct MeetingLiveTranscriptWiringTests {
  private struct Recording {
    let coordinator: MeetingCoordinator
    let root: URL
    let id: UUID
    let run: UUID

    @MainActor var live: MeetingLiveTranscript { coordinator.liveTranscript }
    @MainActor var session: MeetingSession? { coordinator.sessions.first { $0.id == id } }
    @MainActor var isExact: Bool {
      guard let session else { return false }
      return live.display?.key == MeetingTranscriptKey(session: session)
        && live.display?.blocks == MeetingTranscriptFormatter.blocks(
          tokens: session.transcriptTokens, speakers: session.speakerDirectory
        )
    }
  }

  private func record() async throws -> Recording {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = MeetingSessionStore(rootDirectory: root)
    let coordinator = MeetingCoordinator(store: store)
    try #require(await eventually { !coordinator.isLoadingSessions })
    let session = MeetingSession(title: "Planning", recordingStartedAt: Date())
    let run = UUID()
    try await store.beginRecording(session, runID: run, resuming: false)
    coordinator.startSimulatedRecording(session, runID: run)
    return Recording(coordinator: coordinator, root: root, id: session.id, run: run)
  }

  private func token(_ index: Int, at time: Double? = nil) -> MeetingTranscriptToken {
    LiveTranscriptFixture.token(index, at: time)
  }

  @Test func everyCoordinatorChangeReachesTheDisplayAndNotesDoNot() async throws {
    let recording = try await record()
    defer { try? FileManager.default.removeItem(at: recording.root) }
    let coordinator = recording.coordinator, id = recording.id, run = recording.run
    recording.live.subscribe(UUID())

    coordinator.receive(tokens: (0..<6).map { token($0) }, for: id, runID: run)
    #expect(await eventually { recording.isExact })
    let late = token(20, at: 1.5)
    coordinator.receive(tokens: [late], for: id, runID: run)
    #expect(await eventually { recording.isExact })
    coordinator.receive(
      corrections: [.init(replacedTokenIDs: [late.id], replacement: token(22, at: 1.5))],
      for: id, runID: run
    )
    #expect(await eventually { recording.isExact })
    #expect(recording.live.display?.blocks.contains { $0.text.contains("word22") } == true)

    let one = MeetingSpeakerKey(token: token(1)), three = MeetingSpeakerKey(token: token(3))
    coordinator.renameSpeaker(one, to: "Priya", in: id)
    #expect(await eventually { recording.isExact })
    #expect(recording.live.display?.speakers.name(for: one) == "Priya")
    coordinator.mergeSpeaker(three, into: one, in: id)
    #expect(await eventually { recording.isExact })
    #expect(recording.live.display?.speakers.name(for: three) == "Priya")
    // Setting the same name again still reports it. A different one would leak into other tests.
    let beforeName = recording.live.computations
    coordinator.userName = coordinator.userName
    #expect(await eventually { recording.live.computations == beforeName + 1 })
    #expect(await eventually { recording.isExact })

    let computations = recording.live.computations
    coordinator.updateManualNotes("Budget", for: id)
    coordinator.updateTitle("Budget sync", for: id)
    // Tokens of a run that is over are refused before they reach the display.
    coordinator.receive(tokens: [token(40)], for: id, runID: UUID())
    try await Task.sleep(for: .milliseconds(1_200))
    #expect(recording.live.computations == computations)
  }

  @Test func stoppingEndsOnTheExactTranscript() async throws {
    let recording = try await record()
    defer { try? FileManager.default.removeItem(at: recording.root) }
    let coordinator = recording.coordinator
    let savedNotes = coordinator.generateMeetingNotes
    let savedExport = coordinator.automaticallyExportToObsidian
    defer {
      coordinator.generateMeetingNotes = savedNotes
      coordinator.automaticallyExportToObsidian = savedExport
    }
    coordinator.generateMeetingNotes = false
    coordinator.automaticallyExportToObsidian = false
    let page = UUID()
    recording.live.subscribe(page)
    for index in 0..<30 {
      coordinator.receive(tokens: [token(index)], for: recording.id, runID: recording.run)
    }
    await coordinator.stopMeeting(expectedRunID: recording.run)
    #expect(await eventually { recording.session?.status == .completed && recording.isExact })
    #expect(recording.live.display?.key.tokenCount == 30)
    recording.live.unsubscribe(page)
    #expect(recording.live.sessionID == nil && recording.live.display == nil)
  }

  @Test func discardingLetsGoOfTheTranscript() async throws {
    let recording = try await record()
    defer { try? FileManager.default.removeItem(at: recording.root) }
    recording.live.subscribe(UUID())
    recording.coordinator.receive(tokens: [token(0)], for: recording.id, runID: recording.run)
    #expect(await eventually { recording.isExact })
    await recording.coordinator.discardMeeting(sessionID: recording.id, runID: recording.run)
    #expect(recording.live.sessionID == nil && recording.live.display == nil)
  }

  /// The real companion and meeting page, laid out in windows that are never shown.
  @Test func theCompanionAndThePageShareTheWorkAndHiddenOnesDoNone() async throws {
    let recording = try await record()
    defer { try? FileManager.default.removeItem(at: recording.root) }
    let coordinator = recording.coordinator
    let overlayWasEnabled = coordinator.meetingOverlayEnabled
    coordinator.meetingOverlayEnabled = false
    defer { coordinator.meetingOverlayEnabled = overlayWasEnabled }
    coordinator.receive(tokens: (0..<8).map { token($0) }, for: recording.id, runID: recording.run)

    let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
    let overlay = MeetingOverlayWindowController(coordinator: coordinator)
    #expect(recording.live.computations == 0)
    overlay.mountCompanionContent()
    let panel = try #require(NSApp.windows.first { !existing.contains(ObjectIdentifier($0)) })
    panel.contentView?.layoutSubtreeIfNeeded()
    #expect(await eventually { recording.isExact })
    #expect(recording.live.computations == 1)

    let window = NSWindow(
      contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 700),
      styleMask: [.borderless], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: MeetingDetailPage(
      coordinator: coordinator, sessionID: recording.id, backTitle: "Meetings", onBack: {}
    ))
    window.contentView?.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
    // Joining costs nothing: the page shows the display that is already there.
    #expect(recording.live.computations == 1)
    coordinator.receive(tokens: [token(8)], for: recording.id, runID: recording.run)
    #expect(await eventually { recording.isExact })
    #expect(recording.live.computations == 2)

    // The companion goes: the page alone keeps it working.
    overlay.hidePanel()
    coordinator.receive(tokens: [token(9)], for: recording.id, runID: recording.run)
    #expect(await eventually { recording.isExact })
    #expect(recording.live.computations == 3)

    // Both gone: nothing is computed.
    window.contentView = NSView()
    try await Task.sleep(for: .milliseconds(100))
    coordinator.receive(tokens: [token(10)], for: recording.id, runID: recording.run)
    try await Task.sleep(for: .milliseconds(1_300))
    #expect(recording.live.computations == 3)
    #expect(!recording.isExact)
    window.close()
  }
}
#endif
