import Foundation
import Observation

/// The deletion the Timeline asks about. Getting it ready can wait for the disk, so a later click
/// on Delete wins: the answer to an earlier one never takes the place of its question.
@MainActor
@Observable
final class TimelineDeletionQuestion {
  var pending: TimelineEntryDeletion?
  @ObservationIgnored private var asking: Task<Void, Never>?

  @discardableResult
  func ask(
    _ question: @escaping @MainActor () async -> TimelineEntryDeletion
  ) -> Task<Void, Never> {
    asking?.cancel()
    let task = Task {
      let answer = await question()
      guard !Task.isCancelled else { return }
      pending = answer
    }
    asking = task
    return task
  }
}
