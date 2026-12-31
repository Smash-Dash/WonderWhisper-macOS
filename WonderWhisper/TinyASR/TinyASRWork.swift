import Foundation

/// Runs the library's long computations in order on a queue of its own, so they hold up neither
/// the main thread, nor the audio callback, nor the threads Swift's tasks share. The queue's
/// priority is what the library asks for on a Mac: it keeps the work on the performance cores.
struct TinyASRWork: Sendable {
  private let queue = DispatchQueue(label: "WonderWhisper.TinyASR", qos: .userInitiated)

  func run<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result { try work() }) }
    }
  }

  func post(_ work: @escaping @Sendable () -> Void) { queue.async(execute: work) }
}
