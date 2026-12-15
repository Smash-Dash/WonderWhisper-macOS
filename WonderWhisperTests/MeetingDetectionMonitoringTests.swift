import Foundation
import Testing
@testable import WonderWhisper

/// The CoreAudio audio-activity listeners run only while automatic meeting detection is on,
/// follow the Settings switch live, and the legacy Obsidian keys migrate once.
@Suite(.serialized)
@MainActor
struct MeetingDetectionMonitoringTests {
  @MainActor
  final class RecordingMonitor: MeetingAudioActivityMonitoring {
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var onChange: (() -> Void)?

    func startMonitoring(onChange: @escaping () -> Void) {
      starts += 1
      self.onChange = onChange
    }

    func stopMonitoring() {
      stops += 1
      onChange = nil
    }
  }

  @MainActor
  private final class Clock: MeetingCoordinator.DetectionEnvironment {
    var now: TimeInterval = 0
    var checks: [TimeInterval] = []
    var deadlines: [(TimeInterval, @MainActor () -> Void)] = []

    func currentCandidate() -> MeetingDetectionCandidate? {
      checks.append(now)
      return nil
    }

    func schedule(after interval: TimeInterval, fire: @escaping @MainActor () -> Void) {
      deadlines.append((now + interval, fire))
    }

    func advance(to time: TimeInterval) {
      now = time
      let due = deadlines.filter { $0.0 <= time }
      deadlines.removeAll { $0.0 <= time }
      for (_, fire) in due { fire() }
    }
  }

  @Test func activityChecksImmediatelyAndReplacesTheIdleHeartbeat() async throws {
    let original = AppConfig.defaults.object(forKey: Self.autoDetectionKey)
    defer { AppConfig.defaults.set(original, forKey: Self.autoDetectionKey) }
    AppConfig.defaults.set(true, forKey: Self.autoDetectionKey)
    let clock = Clock()
    let monitor = RecordingMonitor()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let coordinator = MeetingCoordinator(
      store: MeetingSessionStore(rootDirectory: root), audioActivityMonitor: monitor,
      detectionEnvironment: clock
    )
    defer { coordinator.automaticDetectionEnabled = false }
    for _ in 0..<500 where clock.checks.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    #expect(clock.checks == [0])
    clock.advance(to: 2)
    monitor.onChange?()
    for _ in 0..<100 where clock.checks.count < 2 { await Task.yield() }
    #expect(clock.checks == [0, 2])
    clock.advance(to: 5)
    await Task.yield()
    #expect(clock.checks == [0, 2])
    clock.advance(to: 7)
    for _ in 0..<100 where clock.checks.count < 3 { await Task.yield() }
    #expect(clock.checks == [0, 2, 7])
    #expect(MeetingDetectionPolicy.suspiciousPollInterval == 3)
    #expect(MeetingDetectionPolicy.activeMeetingPollInterval == 5)
    #expect(MeetingDetectionPolicy.eventConfirmationDelay == 1)
  }

  private static let autoDetectionKey = "meeting.autoDetection.enabled"

  private func makeCoordinator(
    autoDetection: Bool,
    monitor: RecordingMonitor
  ) -> (MeetingCoordinator, URL) {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("MeetingDetectionMonitoringTests-\(UUID().uuidString)")
    AppConfig.defaults.set(autoDetection, forKey: Self.autoDetectionKey)
    let coordinator = MeetingCoordinator(
      store: MeetingSessionStore(rootDirectory: directory),
      audioActivityMonitor: monitor
    )
    return (coordinator, directory)
  }

  @Test func listenersStayOffWhenAutomaticDetectionIsOff() {
    let original = AppConfig.defaults.object(forKey: Self.autoDetectionKey)
    defer { AppConfig.defaults.set(original, forKey: Self.autoDetectionKey) }
    let monitor = RecordingMonitor()
    let (coordinator, directory) = makeCoordinator(autoDetection: false, monitor: monitor)
    defer { try? FileManager.default.removeItem(at: directory) }

    #expect(!coordinator.automaticDetectionEnabled)
    #expect(monitor.starts == 0)
    #expect(!coordinator.isMonitoringAudioActivity)
  }

  @Test func listenersStartAtLaunchWhenAutomaticDetectionIsOn() {
    let original = AppConfig.defaults.object(forKey: Self.autoDetectionKey)
    defer { AppConfig.defaults.set(original, forKey: Self.autoDetectionKey) }
    let monitor = RecordingMonitor()
    let (coordinator, directory) = makeCoordinator(autoDetection: true, monitor: monitor)
    defer { try? FileManager.default.removeItem(at: directory) }

    #expect(monitor.starts == 1)
    #expect(monitor.stops == 0)
    #expect(coordinator.isMonitoringAudioActivity)
  }

  @Test func togglingAutomaticDetectionStartsAndStopsListenersLive() {
    let original = AppConfig.defaults.object(forKey: Self.autoDetectionKey)
    defer { AppConfig.defaults.set(original, forKey: Self.autoDetectionKey) }
    let monitor = RecordingMonitor()
    let (coordinator, directory) = makeCoordinator(autoDetection: false, monitor: monitor)
    defer { try? FileManager.default.removeItem(at: directory) }

    coordinator.automaticDetectionEnabled = true
    #expect(monitor.starts == 1)
    #expect(monitor.onChange != nil)
    #expect(coordinator.isMonitoringAudioActivity)

    // Re-setting the same value does not restart the listeners.
    coordinator.automaticDetectionEnabled = true
    #expect(monitor.starts == 1)

    coordinator.automaticDetectionEnabled = false
    #expect(monitor.stops == 1)
    #expect(monitor.onChange == nil)
    #expect(!coordinator.isMonitoringAudioActivity)

    coordinator.automaticDetectionEnabled = true
    #expect(monitor.starts == 2)
  }

  @Test func obsidianLegacyMigrationRunsOnce() throws {
    let suiteName = "MeetingDetectionMonitoringTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("Vault-\(UUID().uuidString)/Meetings", isDirectory: true)
    defaults.set(folder.path, forKey: "meeting.obsidian.folder")

    #expect(MeetingObsidianPreferences.exportFolderPath(defaults: defaults) == folder.path)
    #expect(defaults.object(forKey: "meeting.obsidian.folder") == nil)
    #expect(defaults.bool(forKey: MeetingObsidianPreferences.migrationDoneKey))

    // After the first run a legacy value is no longer read or removed: the sentinel short-
    // circuits every later call, so launches do no removeObject work.
    defaults.set("/legacy/written/later", forKey: "meeting.vaultRoot")
    defaults.removeObject(forKey: MeetingObsidianPreferences.exportFolderKey)
    #expect(MeetingObsidianPreferences.exportFolderPath(defaults: defaults) == nil)
    #expect(defaults.string(forKey: "meeting.vaultRoot") == "/legacy/written/later")
  }

  @Test func obsidianMigrationWithNothingToMigrateStillMarksItDone() throws {
    let suiteName = "MeetingDetectionMonitoringTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    #expect(MeetingObsidianPreferences.vaultRootPath(defaults: defaults) == nil)
    #expect(defaults.bool(forKey: MeetingObsidianPreferences.migrationDoneKey))
  }

  @Test func obsidianMigrationMarkerStaysOnEachMac() {
    #expect(SettingsSyncRegistry.excluded[MeetingObsidianPreferences.migrationDoneKey] != nil)
    #expect(!SettingsSyncRegistry.isSynced(MeetingObsidianPreferences.migrationDoneKey))
  }
}
