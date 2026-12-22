import Foundation

/// Remembers a finished meeting's speaker directory and transcript blocks between renders, so a
/// page that re-renders for something else (a webhook status, a focus change) does not regroup
/// every token of an hour-long meeting. A live meeting is shown through `MeetingLiveTranscript`,
/// whose last display is adopted here so that finishing regroups nothing.
///
/// The revision changes even for same-length corrections.
@MainActor
final class MeetingTranscriptBlockCache {
  private struct BlocksKey: Equatable {
    let sessionID: UUID
    let tokenRevision: UUID
    let tokenCount: Int
    let speakers: MeetingSpeakerDirectory
  }

  private var directoryKey: MeetingTranscriptKey?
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
    let key = MeetingTranscriptKey(session: session, userName: userName)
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

  /// Takes over a display computed elsewhere. It is reused only while it matches the session.
  func adopt(_ display: MeetingTranscriptDisplay) {
    directoryKey = display.key
    directory = display.speakers
    blocksKey = BlocksKey(
      sessionID: display.key.sessionID, tokenRevision: display.key.tokenRevision,
      tokenCount: display.key.tokenCount, speakers: display.speakers
    )
    cachedBlocks = display.blocks
  }

  /// What was last shown of the meeting, however old, to bridge the wait for a first live display.
  func latest(
    for sessionID: UUID
  ) -> (speakers: MeetingSpeakerDirectory, blocks: [MeetingTranscriptBlock])? {
    guard let directory, directoryKey?.sessionID == sessionID,
          blocksKey?.sessionID == sessionID else { return nil }
    return (directory, cachedBlocks)
  }
}
