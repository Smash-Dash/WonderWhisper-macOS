import Foundation

/// Everything a transcript's speaker directory and blocks are computed from. Equal keys give
/// equal results. The token revision is only ever compared for equality: it has no order.
struct MeetingTranscriptKey: Equatable, Sendable {
  let sessionID: UUID
  let tokenRevision: UUID
  let tokenCount: Int
  let names: [String: String]
  let merges: [String: String]
  let attendees: [String]
  let userName: String?

  init(
    session: MeetingSession,
    userName: String? = MeetingSpeakerDirectory.currentUserName()
  ) {
    sessionID = session.id
    tokenRevision = session.tokenRevision
    tokenCount = session.transcriptTokens.count
    names = session.speakerNames
    merges = session.speakerMerges
    attendees = session.attendees
    self.userName = userName
  }
}

/// One immutable sample of a live meeting, taken when a computation is dispatched. It shares the
/// recorder's token buffer, so it must be let go as soon as the display is computed.
struct MeetingTranscriptSnapshot: Sendable {
  let key: MeetingTranscriptKey
  let tokens: [MeetingTranscriptToken]

  init(session: MeetingSession) {
    key = MeetingTranscriptKey(session: session)
    tokens = session.transcriptTokens
  }
}

/// A transcript ready to show: who is who and the grouped blocks, always from the same sample.
struct MeetingTranscriptDisplay: Equatable, Sendable {
  let key: MeetingTranscriptKey
  let speakers: MeetingSpeakerDirectory
  let blocks: [MeetingTranscriptBlock]

  /// Nil when the surrounding task was cancelled, so an outdated computation stops early.
  init?(_ snapshot: MeetingTranscriptSnapshot) {
    guard !Task.isCancelled else { return nil }
    key = snapshot.key
    speakers = MeetingSpeakerDirectory(
      tokens: snapshot.tokens,
      names: snapshot.key.names,
      merges: snapshot.key.merges,
      attendees: snapshot.key.attendees,
      userName: snapshot.key.userName
    )
    guard !Task.isCancelled else { return nil }
    blocks = MeetingTranscriptFormatter.blocks(tokens: snapshot.tokens, speakers: speakers)
  }
}
