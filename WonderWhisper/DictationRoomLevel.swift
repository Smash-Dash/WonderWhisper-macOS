import Foundation

/// How loud the room of a recording is without a voice, learnt from its 20 ms frames as they
/// arrive. Nothing is forgotten: the quietest frames count for the whole recording, however long
/// ago they were.
struct DictationRoomLevel: Equatable, Sendable {
  typealias Frame = DictationReleaseTail.Frame

  /// Frames (200 ms) without a break that make a room: a dip between two sounds and a soft
  /// consonant are shorter.
  static let steadyFrames = 10
  /// Frames (100 ms) that make a voice.
  static let voiceFrames = 5
  /// How far below the voice a room is, in dB, and the loudest one there can be, in dBFS.
  static let belowVoice: Float = 20
  static let loudest: Float = -45
  /// Frames this quiet, together or apart, that are the room showing through (60 ms). One or two
  /// are a dropout.
  static let lowFrames = 3
  /// A room this many dB above those frames is not one: something quieter lies under it.
  static let agreement: Float = 6

  private(set) var frameCount = 0
  /// The quietest frames so far, up to `lowFrames`, the quietest first.
  private var lowest: [Float] = []
  /// The last frames without a gap between them, up to `steadyFrames`.
  private var recent: [Float] = []
  private var lastStart: TimeInterval?
  /// The quietest `steadyFrames` in a row, by the loudest of them.
  private var steady: Float?
  /// The loudest `voiceFrames` in a row, by the quietest of them.
  private var voice: Float?

  init(_ frames: [Frame] = []) {
    frames.forEach { note($0) }
  }

  mutating func note(_ frame: Frame) {
    frameCount += 1
    // Exact zeros (a device's first buffer) carry no room level.
    guard frame.levelDBFS.isFinite, frame.levelDBFS > -150 else {
      recent = []
      lastStart = nil
      return
    }
    if let lastStart {
      let spacing = frame.start - lastStart
      if spacing < DictationReleaseTail.frameSeconds - DictationReleaseTail.timestampTolerance
        || spacing > DictationReleaseTail.maximumFrameSpacing { recent = [] }
    }
    lastStart = frame.start
    recent.append(frame.levelDBFS)
    if recent.count > Self.steadyFrames { recent.removeFirst() }

    lowest.append(frame.levelDBFS)
    lowest.sort()
    if lowest.count > Self.lowFrames { lowest.removeLast() }
    if recent.count == Self.steadyFrames, let level = recent.max() {
      steady = min(steady ?? level, level)
    }
    if recent.count >= Self.voiceFrames, let level = recent.suffix(Self.voiceFrames).min() {
      voice = max(voice ?? level, level)
    }
  }

  /// The noise floor to tell speech from the room by. One or two frames far below everything
  /// else are left out only once the recording shows its room beyond doubt; until then the
  /// quietest frame of all is the floor, which can only keep a recording running for longer.
  var floor: Float? {
    guard frameCount >= DictationReleaseTail.floorFrames else { return nil }
    return isShown ? lowest.last : lowest.first
  }

  /// The level of the room, if the recording proves it: 200 ms of it, far below the voice, and
  /// nothing quieter anywhere. Never the voice itself, so what is no louder than this holds none.
  var proven: Float? {
    guard isShown, let steady, agrees(with: steady) else { return nil }
    return steady
  }

  /// Whether nothing heard so far is far below `room`.
  func agrees(with room: Float) -> Bool {
    guard let low = lowest.last else { return true }
    return low >= room - Self.agreement
  }

  private var isShown: Bool {
    guard let steady, let voice, lowest.count == Self.lowFrames else { return false }
    return steady <= Self.loudest && voice >= steady + Self.belowVoice
  }
}
