import CoreAudio
import Foundation
@testable import WonderWhisper

/// Plays the part of Core Audio's IO thread: hands buffers to the ring's IOProc.
enum FakeIOThread {
  /// Calls the IOProc with one buffer per entry of `buffers`, each interleaving its channel count.
  static func call(
    _ ring: OpaquePointer,
    buffers: [(samples: [Float], channels: UInt32)],
    hostTime: UInt64?,
    now: UInt64? = nil
  ) {
    let list = AudioBufferList.allocate(maximumBuffers: max(1, buffers.count))
    list.count = buffers.count
    defer {
      for buffer in list { buffer.mData?.deallocate() }
      free(list.unsafeMutablePointer)
    }
    for (index, buffer) in buffers.enumerated() {
      let data = UnsafeMutablePointer<Float>.allocate(capacity: max(1, buffer.samples.count))
      data.initialize(from: buffer.samples, count: buffer.samples.count)
      list[index] = AudioBuffer(
        mNumberChannels: buffer.channels,
        mDataByteSize: UInt32(buffer.samples.count * MemoryLayout<Float>.size),
        mData: data
      )
    }
    call(ring, list: list.unsafeMutablePointer, hostTime: hostTime, now: now)
  }

  static func call(
    _ ring: OpaquePointer,
    list: UnsafeMutablePointer<AudioBufferList>,
    hostTime: UInt64?,
    now: UInt64? = nil
  ) {
    var input = timeStamp(hostTime)
    var current = timeStamp(now)
    var output = AudioTimeStamp()
    _ = HWSystemTapRingIOProc(
      0, &current, list, &input, list, &output, UnsafeMutableRawPointer(ring)
    )
  }

  private static func timeStamp(_ hostTime: UInt64?) -> AudioTimeStamp {
    var time = AudioTimeStamp()
    if let hostTime {
      time.mHostTime = hostTime
      time.mFlags = .hostTimeValid
    }
    return time
  }

  static func ticks(_ seconds: Double) -> UInt64 {
    AudioConvertNanosToHostTime(UInt64((seconds * 1e9).rounded()))
  }
}

/// A Core Audio whose tap, device and format the test controls. Every call is recorded in order.
final class FakeTapHardware: NSObject, HWSystemTapHardware, @unchecked Sendable {
  private struct Listener {
    let property: AudioObjectPropertySelector
    let object: AudioObjectID
    let queue: DispatchQueue
    let block: AudioObjectPropertyListenerBlock
  }

  static let tap: AudioObjectID = 11
  static let device: AudioObjectID = 22

  private let lock = NSLock()
  private var _calls: [String] = []
  private var _sampleRate = 48_000.0
  private var _hasInput = true
  private var _startFailures = 0
  private var _destroyIOProcStatus: OSStatus = noErr
  private var _ring: OpaquePointer?
  private var _onCall: ((String) -> Void)?
  private var _onMissingInput: (() -> Void)?
  private var listeners: [Listener] = []
  private var removedListeners: [Listener] = []

  var calls: [String] { lock.withLock { _calls } }
  /// The ring of the IOProc that is running, else nil.
  var ring: OpaquePointer? { lock.withLock { _ring } }
  /// Zero makes the format invalid.
  var sampleRate: Double {
    get { lock.withLock { _sampleRate } }
    set { lock.withLock { _sampleRate = newValue } }
  }
  var hasInput: Bool {
    get { lock.withLock { _hasInput } }
    set { lock.withLock { _hasInput = newValue } }
  }
  var startFailures: Int {
    get { lock.withLock { _startFailures } }
    set { lock.withLock { _startFailures = newValue } }
  }
  var destroyIOProcStatus: OSStatus {
    get { lock.withLock { _destroyIOProcStatus } }
    set { lock.withLock { _destroyIOProcStatus = newValue } }
  }
  /// Runs inside every recorded call, on the capture's own queue.
  var onCall: ((String) -> Void)? {
    get { lock.withLock { _onCall } }
    set { lock.withLock { _onCall = newValue } }
  }

  func count(_ call: String) -> Int { calls.filter { $0 == call }.count }

  /// Sends a property notification, as Core Audio would, to current listeners.
  func notify(_ property: AudioObjectPropertySelector) {
    send(lock.withLock { listeners }.filter { $0.property == property })
  }

  /// Sends a notification that was already on its way when its listener was removed.
  func notifyRemovedListeners() { send(lock.withLock { removedListeners }) }

  private func send(_ targets: [Listener]) {
    for listener in targets {
      listener.queue.async {
        var address = AudioObjectPropertyAddress()
        listener.block(1, &address)
      }
    }
  }

  private func record(_ call: String) {
    let hook = lock.withLock { () -> ((String) -> Void)? in
      _calls.append(call)
      return _onCall
    }
    hook?(call)
  }

  func createTap(
    forProcessIDs processIDs: [NSNumber],
    tapID: UnsafeMutablePointer<AudioObjectID>
  ) throws {
    record("createTap")
    tapID.pointee = Self.tap
  }

  func createDevice(
    forTap tapID: AudioObjectID,
    deviceID: UnsafeMutablePointer<AudioObjectID>
  ) throws {
    record("createDevice")
    deviceID.pointee = Self.device
  }

  /// How often the device was asked for an input stream.
  let inputChecks = Tally()
  /// Runs after each check found no input stream, on the capture's own queue.
  var onMissingInput: (() -> Void)? {
    get { lock.withLock { _onMissingInput } }
    set { lock.withLock { _onMissingInput = newValue } }
  }

  func deviceHasInputStream(_ deviceID: AudioObjectID) -> Bool {
    let result = hasInput
    inputChecks.add(1)
    if !result { onMissingInput?() }
    return result
  }

  func readFormat(
    _ format: UnsafeMutablePointer<AudioStreamBasicDescription>,
    ofTap tapID: AudioObjectID
  ) -> OSStatus {
    format.pointee = AudioStreamBasicDescription(
      mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
      mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1,
      mBitsPerChannel: 32, mReserved: 0
    )
    return noErr
  }

  func addListener(
    _ listener: @escaping AudioObjectPropertyListenerBlock,
    forProperty property: AudioObjectPropertySelector,
    ofObject objectID: AudioObjectID,
    queue: DispatchQueue
  ) -> OSStatus {
    lock.withLock {
      listeners.append(
        Listener(property: property, object: objectID, queue: queue, block: listener)
      )
    }
    record("listen \(Self.name(property))")
    return noErr
  }

  func removeListener(
    _ listener: @escaping AudioObjectPropertyListenerBlock,
    forProperty property: AudioObjectPropertySelector,
    ofObject objectID: AudioObjectID,
    queue: DispatchQueue
  ) {
    lock.withLock {
      guard let index = listeners.firstIndex(where: {
        $0.property == property && $0.object == objectID
      }) else { return }
      removedListeners.append(listeners.remove(at: index))
    }
    record("unlisten \(Self.name(property))")
  }

  var listenerCount: Int { lock.withLock { listeners.count } }

  func createIOProcID(
    _ ioProcID: UnsafeMutablePointer<AudioDeviceIOProcID?>,
    onDevice deviceID: AudioObjectID,
    ring: OpaquePointer
  ) -> OSStatus {
    ioProcID.pointee = { _, _, _, _, _, _, _ in noErr }
    lock.withLock { _ring = ring }
    record("createIOProc")
    return noErr
  }

  func startIOProcID(
    _ ioProcID: @escaping AudioDeviceIOProcID, onDevice: AudioObjectID
  ) -> OSStatus {
    let fails = lock.withLock { () -> Bool in
      guard _startFailures > 0 else { return false }
      _startFailures -= 1
      return true
    }
    record("start")
    return fails ? kAudioHardwareUnspecifiedError : noErr
  }

  func stopIOProcID(_ ioProcID: @escaping AudioDeviceIOProcID, onDevice: AudioObjectID) {
    record("stop")
  }

  func destroyIOProcID(
    _ ioProcID: @escaping AudioDeviceIOProcID, onDevice: AudioObjectID
  ) -> OSStatus {
    record("destroyIOProc")
    lock.withLock { _ring = nil }
    return destroyIOProcStatus
  }

  func destroyDevice(_ deviceID: AudioObjectID) { record("destroyDevice") }
  func destroyTap(_ tapID: AudioObjectID) { record("destroyTap") }

  private static func name(_ property: AudioObjectPropertySelector) -> String {
    property == kAudioTapPropertyFormat ? "format" : "streams"
  }
}

/// What a tap delivered, in order.
final class TapDeliveries: @unchecked Sendable {
  struct Delivery {
    let samples: [Float]
    let sampleRate: Double
    let hostTime: Double
    let loss: HWSystemTapLoss
  }

  private let lock = NSLock()
  private var deliveries: [Delivery] = []
  var all: [Delivery] { lock.withLock { deliveries } }
  var samples: [Float] { all.flatMap(\.samples) }

  func receive(_ data: Data, _ sampleRate: Double, _ hostTime: Double, _ loss: HWSystemTapLoss) {
    let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    lock.withLock {
      deliveries.append(
        Delivery(samples: samples, sampleRate: sampleRate, hostTime: hostTime, loss: loss)
      )
    }
  }
}

/// A count that any thread may change.
final class Tally: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var value: Int { lock.withLock { count } }
  func add(_ amount: Int) { lock.withLock { count += amount } }
}
