import CoreGraphics
import Foundation
import Testing
@testable import WonderWhisper

/// The capture is of the one window that was in front at key-down, at a size text recognition
/// can read, and its terms are cached for that window only.
struct ScreenWindowCaptureTests {
  private typealias Terms = ScreenContextPreprocessingResult
  private typealias Identity = ScreenCaptureService.WindowIdentity

  private static func key(pid: pid_t = 501, window: Int) -> ScreenContextWindowKey {
    ScreenContextWindowKey(
      processIdentifier: pid, windowNumber: window, title: "Compose",
      bounds: CGRect(x: 2_000, y: 100, width: 420, height: 300)
    )
  }

  // MARK: - Which window

  /// A small composer on one display and the same app's large window on another.
  @Test func theSmallComposerIsMatchedNeverTheLargeWindow() {
    let windows = [
      Identity(windowID: 10, processIdentifier: 501), Identity(windowID: 77, processIdentifier: 900),
      Identity(windowID: 11, processIdentifier: 501)
    ]
    #expect(ScreenCaptureService.matchingWindow(Self.key(window: 11), in: windows) == 2)
    #expect(ScreenCaptureService.matchingWindow(Self.key(window: 10), in: windows) == 0)
  }

  @Test func aTargetThatIsGoneMatchesNothing() {
    let windows = [
      Identity(windowID: 10, processIdentifier: 501), Identity(windowID: 12, processIdentifier: 900),
      Identity(windowID: 13, processIdentifier: nil)
    ]
    #expect(ScreenCaptureService.matchingWindow(Self.key(window: 11), in: windows) == nil)
    // The number exists but belongs to another app, or to nobody known.
    #expect(ScreenCaptureService.matchingWindow(Self.key(window: 12), in: windows) == nil)
    #expect(ScreenCaptureService.matchingWindow(Self.key(window: 13), in: windows) == nil)
    #expect(ScreenCaptureService.matchingWindow(Self.key(window: 11), in: []) == nil)
  }

  @Test func ownWindowsAreNeverCaptured() {
    let windows = [Identity(windowID: 11, processIdentifier: 501)]
    #expect(ScreenCaptureService.matchingWindow(
      Self.key(window: 11), in: windows, ownProcessIdentifier: 501
    ) == nil)

    func target(pid: pid_t, bundle: String?) -> ContextTarget {
      ContextTarget(
        processIdentifier: pid, appName: nil, bundleID: bundle, window: nil, sessionEpoch: 1
      )
    }
    let own = target(pid: ProcessInfo.processInfo.processIdentifier, bundle: nil)
    #expect(own.isOwnApp && own.pasteProcessIdentifier == nil)
    let other = target(pid: 90_001, bundle: "test.other")
    #expect(!other.isOwnApp && other.pasteProcessIdentifier == 90_001)
  }

  // MARK: - How large

  @Test func theCaptureKeepsRetinaPixelsUpToTheCap() throws {
    func size(_ width: CGFloat, _ height: CGFloat, _ scale: CGFloat) -> [Int]? {
      ScreenCaptureService.pixelSize(forPoints: CGSize(width: width, height: height), scale: scale)
        .map { [$0.width, $0.height] }
    }
    #expect(size(1_200, 800, 1) == [1_200, 800])
    #expect(size(1_200, 800, 2) == [2_400, 1_600])
    #expect(size(1_280, 720, 2) == [2_560, 1_440])
    // Filling a 5K display: 5,120 × 2,880 pixels, cut to half with its shape kept.
    #expect(size(2_560, 1_440, 2) == [2_560, 1_440])
    // Tall windows are capped on their height.
    #expect(size(1_000, 2_000, 2) == [1_280, 2_560])
    #expect(size(5_000, 1, 1) == [2_560, 1])
    #expect(size(0, 800, 2) == nil)
    #expect(size(800, 600, 0) == nil)
  }

  // MARK: - What is cached

  private static let local = Terms(terms: ["Tamsin"], method: .localKeywords)
  private static let refined = Terms(terms: ["Tamsin Okafor"], method: .appleIntelligence)

  /// Runs the pipeline; `duringRefinement` runs once the local terms are out.
  private static func run(
    window: ScreenContextWindowKey = key(window: 11),
    cache: ScreenContextTermsCache,
    isUnchanged: Bool = true,
    isAllowed: () -> Bool = { true },
    duringRecognition: () -> Void = {},
    duringRefinement: () async -> Void = {}
  ) async -> Terms? {
    await ScreenContextService.screenContextTerms(
      for: window, cache: cache, isAllowed: isAllowed,
      capture: { () -> (image: Int, isUnchanged: Bool)? in (1, isUnchanged) },
      recognize: { _ in
        duringRecognition()
        return "Tamsin Okafor"
      },
      preprocess: { _, onLocalTerms in
        onLocalTerms(local)
        await duringRefinement()
        return Task.isCancelled ? local : refined
      },
      onLocalTerms: { _ in }
    )
  }

  private static func cancelCurrentTask() { withUnsafeCurrentTask { $0?.cancel() } }

  @Test func localTermsStayCachedWhenTheRefinementIsCancelled() async {
    let clock = ScreenContextTwoTierTests.Clock()
    let cache = ScreenContextTermsCache(clock: { clock.now })
    let window = Self.key(window: 11)
    let seenDuringRefinement = await Task { () -> Terms? in
      var seen: Terms?
      _ = await Self.run(cache: cache, duringRefinement: {
        seen = cache.result(for: window)
        Self.cancelCurrentTask()
      })
      return seen
    }.value
    // Scheduling the next dictation can outlast the real 15 s cache lifetime.
    clock.advance(14)
    #expect(seenDuringRefinement == Self.local)
    #expect(cache.result(for: window) == Self.local)
    // The next dictation into that window gets them without capturing again.
    let next = await Self.run(cache: cache, duringRecognition: { Issue.record("captured again") })
    #expect(next == Self.local)
    // Another window of the same app does not.
    #expect(await Self.run(window: Self.key(window: 10), cache: cache) == Self.refined)
  }

  @Test func refinedTermsReplaceTheLocalOnes() async {
    let clock = ScreenContextTwoTierTests.Clock()
    let cache = ScreenContextTermsCache(clock: { clock.now })
    #expect(await Self.run(cache: cache) == Self.refined)
    clock.advance(14)
    #expect(cache.result(for: Self.key(window: 11)) == Self.refined)
    clock.advance(1)
    #expect(cache.result(for: Self.key(window: 11)) == nil)
  }

  @Test func aCaptureCancelledBeforeItsTermsIsNotCached() async {
    let cache = ScreenContextTermsCache()
    let result = await Task {
      await Self.run(cache: cache, duringRecognition: Self.cancelCurrentTask)
    }.value
    #expect(result == nil)
    #expect(cache.result(for: Self.key(window: 11)) == nil)
  }

  /// The window shows something else by now (another tab): its terms are used, not kept.
  @Test func aWindowThatChangedIsNotCached() async {
    let cache = ScreenContextTermsCache()
    #expect(await Self.run(cache: cache, isUnchanged: false) == Self.refined)
    #expect(cache.result(for: Self.key(window: 11)) == nil)
  }

  /// The focus moved to a password field while the picture was taken: it is never read.
  @Test func aCaptureBlockedAfterwardsIsNeitherReadNorCached() async {
    let cache = ScreenContextTermsCache()
    var checks = 0
    let result = await Self.run(
      cache: cache,
      isAllowed: {
        checks += 1
        return checks == 1
      },
      duringRecognition: { Issue.record("a blocked picture was read") }
    )
    #expect(result == nil)
    #expect(checks == 2)
    #expect(cache.result(for: Self.key(window: 11)) == nil)
  }
}
