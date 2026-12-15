import Foundation

/// Remembers one meeting's speaker directory and transcript blocks between renders, so a view
/// that re-renders for something else (a live preview, a webhook status, a focus change) does not
/// regroup every token of an hour-long meeting.
///
/// The revision changes even for same-length corrections. Keeping it instead of the
/// token array lets the recorder append in place while the companion is visible.
@MainActor
final class MeetingTranscriptBlockCache {
  private struct DirectoryKey: Equatable {
    let sessionID: UUID
    let tokenRevision: UUID
    let tokenCount: Int
    let names: [String: String]
    let merges: [String: String]
    let attendees: [String]
    let userName: String?
  }

  private struct BlocksKey: Equatable {
    let sessionID: UUID
    let tokenRevision: UUID
    let tokenCount: Int
    let speakers: MeetingSpeakerDirectory
  }

  private var directoryKey: DirectoryKey?
  private var directory: MeetingSpeakerDirectory?

  private var blocksKey: BlocksKey?
  private var cachedBlocks: [MeetingTranscriptBlock] = []
  /// How many times the blocks were actually computed; tests read it.
  private(set) var blockComputations = 0

  /// `session.speakerDirectory`, rebuilt only when its inputs change.
  func speakerDirectory(
    for session: MeetingSession,
    userName: String? = MeetingSpeakerDirectory.currentUserName()
  ) -> MeetingSpeakerDirectory {
    let key = DirectoryKey(
      sessionID: session.id,
      tokenRevision: session.tokenRevision,
      tokenCount: session.transcriptTokens.count,
      names: session.speakerNames,
      merges: session.speakerMerges,
      attendees: session.attendees,
      userName: userName
    )
    if let directory, key == directoryKey {
      return directory
    }
    let fresh = MeetingSpeakerDirectory(session: session, userName: userName)
    directoryKey = key
    directory = fresh
    return fresh
  }

  /// `MeetingTranscriptFormatter.blocks(tokens:speakers:)`, recomputed only when the session,
  /// its tokens or its speaker directory change.
  func blocks(
    for session: MeetingSession,
    speakers: MeetingSpeakerDirectory
  ) -> [MeetingTranscriptBlock] {
    let key = BlocksKey(
      sessionID: session.id, tokenRevision: session.tokenRevision,
      tokenCount: session.transcriptTokens.count, speakers: speakers
    )
    if key == blocksKey {
      return cachedBlocks
    }
    let fresh = MeetingTranscriptFormatter.blocks(tokens: session.transcriptTokens, speakers: speakers)
    blocksKey = key
    cachedBlocks = fresh
    blockComputations += 1
    return fresh
  }
}
