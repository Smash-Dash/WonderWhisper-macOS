import Foundation
import CoreGraphics
import ScreenCaptureKit
import OSLog
import CoreImage
import CoreMedia
import Vision

struct ScreenCaptureSnapshot: Sendable {
  enum Method: String, Codable, Sendable {
    case window = "Image-Window"
    case display = "Image-Display"
  }

  let data: Data
  let mimeType: String
  let width: Int
  let height: Int
  let method: Method
}

final class ScreenCaptureService: NSObject {
  private static let signposter = OSSignposter(logger: AppLog.screen)
  /// Setting up Core Image is costly, so one context serves every stream-frame conversion.
  private static let ciContext = CIContext()
  private let sampleQueue = DispatchQueue(label: "ScreenCaptureService.Sample", qos: .userInitiated)

  /// Longest edge of a capture, in pixels. An ordinary window keeps every Retina pixel; a
  /// window that fills a 5K display is scaled down so text recognition stays quick.
  static let maximumPixelEdge: CGFloat = 2_560

  /// One frame of `target` alone, as an image ready for text recognition: no other window, no
  /// overlay and no desktop. Nil when that exact window cannot be found or captured, or when
  /// the task was cancelled; nothing else is ever captured in its place.
  func captureWindow(_ target: ScreenContextWindowKey) async -> CGImage? {
    if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }

    do {
      let sid = Self.signposter.makeSignpostID()
      let state = Self.signposter.beginInterval("SCShareableContent.windows", id: sid)
      let windows = try await SCShareableContent.excludingDesktopWindows(
        true, onScreenWindowsOnly: true
      ).windows
      Self.signposter.endInterval("SCShareableContent.windows", state)
      try Task.checkCancellation()

      let candidates = windows.map {
        WindowIdentity(windowID: $0.windowID, processIdentifier: $0.owningApplication?.processID)
      }
      guard let index = Self.matchingWindow(target, in: candidates) else {
        AppLog.screen.log("Screen context: the target window is not available; nothing captured")
        return nil
      }
      return try await capture(windows[index])
    } catch is CancellationError {
      return nil
    } catch {
      AppLog.screen.error("Window capture failed: \(error.localizedDescription)")
      return nil
    }
  }

  struct WindowIdentity: Equatable {
    var windowID: CGWindowID
    var processIdentifier: pid_t?
  }

  /// The one window with the target's number and owner. WonderWhisper's own windows (the
  /// recording bar, the live transcript) never match.
  static func matchingWindow(
    _ target: ScreenContextWindowKey, in windows: [WindowIdentity],
    ownProcessIdentifier: pid_t = ProcessInfo.processInfo.processIdentifier
  ) -> Int? {
    guard target.processIdentifier != ownProcessIdentifier else { return nil }
    return windows.firstIndex {
      Int($0.windowID) == target.windowNumber && $0.processIdentifier == target.processIdentifier
    }
  }

  /// The capture size in pixels for a window of `size` points on a display with `scale` pixels
  /// per point, scaled down evenly when its longest edge would pass `maximumPixelEdge`.
  static func pixelSize(forPoints size: CGSize, scale: CGFloat) -> (width: Int, height: Int)? {
    guard size.width > 0, size.height > 0, scale > 0 else { return nil }
    let longest = max(size.width, size.height) * scale
    let factor = scale * min(1, maximumPixelEdge / longest)
    return (
      max(1, Int((size.width * factor).rounded())), max(1, Int((size.height * factor).rounded()))
    )
  }
}

// MARK: - Private helpers
private extension ScreenCaptureService {
  /// A single screenshot of `window`. If the screenshot call fails, one stream frame of the same
  /// window is taken instead.
  func capture(_ window: SCWindow) async throws -> CGImage? {
    let filter = SCContentFilter(desktopIndependentWindow: window)
    guard let size = Self.pixelSize(
      forPoints: filter.contentRect.size, scale: CGFloat(filter.pointPixelScale)
    ) else { return nil }
    let config = SCStreamConfiguration()
    config.width = size.width
    config.height = size.height
    config.pixelFormat = kCVPixelFormatType_32BGRA
    config.captureResolution = .best
    config.ignoreShadowsSingleWindow = true
    config.showsCursor = false

    do {
      let sid = Self.signposter.makeSignpostID()
      let state = Self.signposter.beginInterval("SCScreenshotManager.captureImage", id: sid)
      defer { Self.signposter.endInterval("SCScreenshotManager.captureImage", state) }
      return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    } catch {
      try Task.checkCancellation()
      AppLog.screen.warning(
        "Screenshot capture failed; taking a stream frame instead: \(error.localizedDescription)"
      )
    }

    config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
    config.queueDepth = 1
    return try await captureStreamFrame(filter: filter, configuration: config)
  }

  /// Fallback: starts a stream, takes its first frame and stops it.
  func captureStreamFrame(filter: SCContentFilter,
                          configuration: SCStreamConfiguration) async throws -> CGImage? {
    let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
    let sampleWaiter = ScreenSampleWaiter()

    let output = OneShotOutput { sample in
      sampleWaiter.finish(with: sample)
    }

    try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: sampleQueue)
    do {
      try await stream.startCapture()
    } catch {
      try? stream.removeStreamOutput(output, type: .screen)
      throw error
    }

    let sample = await withTaskCancellationHandler(operation: {
      await sampleWaiter.wait(timeout: 0.6)
    }, onCancel: {
      sampleWaiter.finish(with: nil)
    })

    try? await stream.stopCapture()
    try? stream.removeStreamOutput(output, type: .screen)

    guard let sample else {
      AppLog.screen.error("Timed out waiting for screen sample")
      return nil
    }
    guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else {
      AppLog.screen.error("Failed to read pixel buffer from sample")
      return nil
    }

    let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
    guard let cgImage = Self.ciContext.createCGImage(ciImage, from: ciImage.extent) else {
      AppLog.screen.error("Failed to build CGImage from pixel buffer")
      return nil
    }
    return cgImage
  }
}

extension ScreenCaptureService {
  /// Recognizes the text in `image`. Cancelling the calling task cancels the recognition
  /// request itself, so an abandoned capture stops using the CPU and the Neural Engine.
  func recognizeText(in image: CGImage,
                     preferAccurate: Bool,
                     customWords: [String] = []) async -> String? {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = preferAccurate ? .accurate : .fast
    request.usesLanguageCorrection = true
    request.recognitionLanguages = Self.preferredOCRRecognitionLanguages()
    request.customWords = Self.normalizedOCRCustomWords(customWords)
    request.automaticallyDetectsLanguage = true
    request.revision = VNRecognizeTextRequestRevision3

    let work = Task.detached(priority: .userInitiated) { () -> String? in
      guard !Task.isCancelled else { return nil }
      let handler = VNImageRequestHandler(cgImage: image, options: [:])
      do {
        try handler.perform([request])
        guard !Task.isCancelled, let observations = request.results else { return nil }

        let blocks: [ScreenTextBlock] = observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return ScreenTextBlock(text: trimmed, boundingBox: observation.boundingBox)
        }

        let formatter = StructuredScreenTextBuilder(blocks: blocks)
        return formatter.build()
      } catch {
        if !Task.isCancelled {
          AppLog.screen.error("Text recognition failed: \(error.localizedDescription)")
        }
        return nil
      }
    }
    return await withTaskCancellationHandler {
      await work.value
    } onCancel: {
      work.cancel()
      request.cancel()
    }
  }

  private static func preferredOCRRecognitionLanguages() -> [String] {
    var languages = Locale.preferredLanguages.filter { $0.lowercased().hasPrefix("en") }
    if !languages.contains("en-US") {
      languages.append("en-US")
    }
    return Array(languages.prefix(3))
  }

  private static func normalizedOCRCustomWords(_ words: [String]) -> [String] {
    var result: [String] = []
    var seen = Set<String>()
    for word in words {
      let normalized = word
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .collapsingWhitespace()
      guard normalized.count >= 2, normalized.count <= 80 else { continue }
      let key = normalized.lowercased()
      guard seen.insert(key).inserted else { continue }
      result.append(normalized)
      if result.count >= 120 { break }
    }
    return result
  }
}

struct ScreenTextBlock {
  let text: String
  let boundingBox: CGRect
}

struct StructuredScreenTextBuilder {
  private let blocks: [ScreenTextBlock]

  init(blocks: [ScreenTextBlock]) {
    self.blocks = blocks
  }

  func build() -> String? {
    let lines = normalize(blocks: blocks)
    guard !lines.isEmpty else { return nil }
    let paragraphs = buildParagraphs(from: lines)
    guard !paragraphs.isEmpty else { return nil }

    // Only what is on the screen: a summary line added here would be read back as screen text
    // by the term extractor.
    return paragraphs.joined(separator: "\n\n")
  }

  private func normalize(blocks: [ScreenTextBlock]) -> [ScreenTextLine] {
    return blocks.compactMap { block in
      let trimmed = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return nil }
      return ScreenTextLine(text: trimmed, boundingBox: block.boundingBox)
    }.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
  }

  private func buildParagraphs(from lines: [ScreenTextLine]) -> [String] {
    guard !lines.isEmpty else { return [] }
    let heights = lines.map { max($0.height, 0.005) }
    let medianHeight = heights.medianValue ?? 0.02
    let paragraphGap = medianHeight * 1.8
    let columnThreshold: CGFloat = 0.33

    var groups: [[ScreenTextLine]] = []
    var current: [ScreenTextLine] = []
    var previous: ScreenTextLine?

    for line in lines {
      defer { previous = line }
      guard let prev = previous else {
        current.append(line)
        continue
      }

      let gap = max(0, prev.minY - line.maxY)
      let headingBreak = line.isHeading && !prev.isHeading
      let columnBreak = abs(prev.minX - line.minX) > columnThreshold &&
        prev.listContent == nil && line.listContent == nil
      if (gap > paragraphGap || headingBreak || columnBreak), !current.isEmpty {
        groups.append(current)
        current = []
      }

      current.append(line)
    }

    if !current.isEmpty { groups.append(current) }
    return groups.compactMap { renderParagraph(from: $0) }
  }

  private func renderParagraph(from lines: [ScreenTextLine]) -> String? {
    let meaningful = lines.filter { !$0.trimmed.isEmpty }
    guard !meaningful.isEmpty else { return nil }

    var working = meaningful
    var heading: String? = nil
    if let first = working.first, first.isHeading {
      heading = first.trimmed
      working.removeFirst()
    }

    var sections: [String] = []
    var plainAccumulator = ""
    var bulletAccumulator: [String] = []

    func flushPlain() {
      let collapsed = plainAccumulator.collapsingWhitespace()
      if !collapsed.isEmpty {
        sections.append(collapsed)
      }
      plainAccumulator = ""
    }

    func flushBullets() {
      guard !bulletAccumulator.isEmpty else { return }
      let bulletSection = bulletAccumulator.joined(separator: "\n")
      sections.append(bulletSection)
      bulletAccumulator.removeAll()
    }

    for line in working {
      if let bullet = line.listContent {
        flushPlain()
        bulletAccumulator.append("• \(bullet.body)")
        continue
      }

      flushBullets()
      let text = line.trimmed
      guard !text.isEmpty else { continue }
      if plainAccumulator.isEmpty {
        plainAccumulator = text
      } else if plainAccumulator.hasSuffix("-") {
        plainAccumulator.removeLast()
        plainAccumulator += text
      } else if [",", ".", ":", ";"].contains(text.first) {
        plainAccumulator += text
      } else {
        plainAccumulator += " " + text
      }
    }

    flushPlain()
    flushBullets()

    if let heading { sections.insert(heading, at: 0) }
    let display = sections.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return display.isEmpty ? nil : display
  }
}

private struct ScreenTextLine {
  let text: String
  let boundingBox: CGRect

  var trimmed: String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var minX: CGFloat { boundingBox.minX }
  var minY: CGFloat { boundingBox.minY }
  var maxY: CGFloat { boundingBox.maxY }
  var height: CGFloat { max(boundingBox.height, 0) }

  var isHeading: Bool {
    guard listContent == nil else { return false }
    let value = trimmed
    guard value.count >= 3, value.count <= 70 else { return false }
    if value.hasSuffix(":") { return true }
    let letters = value.filter { $0.isLetter }
    guard !letters.isEmpty else { return false }
    let upperCount = letters.filter { $0.isUppercase }.count
    return Double(upperCount) / Double(letters.count) > 0.75
  }

  var listContent: (marker: String, body: String)? {
    let value = trimmed
    guard !value.isEmpty else { return nil }
    let bulletChars: Set<Character> = ["-", "–", "—", "•", "*", "·", "▪", "◦"]
    if let first = value.first, bulletChars.contains(first) {
      let remainder = value.dropFirst().trimmingCharacters(in: .whitespaces)
      guard !remainder.isEmpty else { return nil }
      return (String(first), remainder)
    }

    var idx = value.startIndex
    var prefix = ""
    while idx < value.endIndex, value[idx].isNumber {
      prefix.append(value[idx])
      idx = value.index(after: idx)
    }
    if !prefix.isEmpty, idx < value.endIndex, [".", ")", "]"].contains(value[idx]) {
      let marker = prefix + String(value[idx])
      idx = value.index(after: idx)
      // "1. Item" and "1.Item" are list items; "1.2 GB", "2.0.1" and "1.x" are numbers.
      if idx < value.endIndex, value[idx].isNumber || value[idx].isLowercase { return nil }
      let remainder = value[idx...].trimmingCharacters(in: .whitespaces)
      guard !remainder.isEmpty else { return nil }
      return (marker, remainder)
    }

    idx = value.startIndex
    if idx < value.endIndex, value[idx].isLetter {
      let letter = value[idx]
      let next = value.index(after: idx)
      if next < value.endIndex, [".", ")"].contains(value[next]) {
        let marker = "\(letter)\(value[next])"
        let remainderIndex = value.index(after: next)
        // "a. Item" is a list item; "e.g.", "U.S." and "p.m." are abbreviations.
        guard remainderIndex < value.endIndex, value[remainderIndex].isWhitespace else { return nil }
        let remainder = value[remainderIndex...].trimmingCharacters(in: .whitespaces)
        guard !remainder.isEmpty else { return nil }
        return (marker, remainder)
      }
    }

    return nil
  }
}

private extension Array where Element == CGFloat {
  var medianValue: CGFloat? {
    guard !isEmpty else { return nil }
    let sorted = self.sorted()
    if sorted.count % 2 == 1 {
      return sorted[sorted.count / 2]
    }
    let upperIndex = sorted.count / 2
    return (sorted[upperIndex - 1] + sorted[upperIndex]) / 2.0
  }
}

private extension String {
  func collapsingWhitespace() -> String {
    let pieces = components(separatedBy: CharacterSet.whitespacesAndNewlines).filter { !$0.isEmpty }
    return pieces.joined(separator: " ")
  }
}

private final class OneShotOutput: NSObject, SCStreamOutput {
  let handler: (CMSampleBuffer) -> Void

  init(handler: @escaping (CMSampleBuffer) -> Void) {
    self.handler = handler
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
    guard outputType == .screen, CMSampleBufferIsValid(sampleBuffer) else { return }
    handler(sampleBuffer)
  }
}

private final class ScreenSampleWaiter: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<CMSampleBuffer?, Never>?
  private var completed = false
  private var sample: CMSampleBuffer?

  func wait(timeout: TimeInterval) async -> CMSampleBuffer? {
    await withCheckedContinuation { continuation in
      var shouldResumeImmediately = false
      var sampleToResume: CMSampleBuffer?

      lock.lock()
      if completed {
        shouldResumeImmediately = true
        sampleToResume = sample
      } else {
        self.continuation = continuation
      }
      lock.unlock()

      if shouldResumeImmediately {
        continuation.resume(returning: sampleToResume)
        return
      }

      DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) { [weak self] in
        self?.finish(with: nil)
      }
    }
  }

  func finish(with sample: CMSampleBuffer?) {
    lock.lock()
    guard !completed else {
      lock.unlock()
      return
    }
    completed = true
    self.sample = sample
    let continuation = continuation
    self.continuation = nil
    lock.unlock()

    continuation?.resume(returning: sample)
  }
}
