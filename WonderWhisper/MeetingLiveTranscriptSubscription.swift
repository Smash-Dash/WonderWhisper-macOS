import SwiftUI

/// Keeps the shared live transcript working while this view shows it, and only then.
private struct MeetingLiveTranscriptSubscription: ViewModifier {
  let transcript: MeetingLiveTranscript
  let isReading: Bool
  @State private var subscriber = UUID()

  func body(content: Content) -> some View {
    content
      .onAppear { if isReading { transcript.subscribe(subscriber) } }
      .onChange(of: isReading) { _, isReading in
        if isReading {
          transcript.subscribe(subscriber)
        } else {
          transcript.unsubscribe(subscriber)
        }
      }
      .onDisappear { transcript.unsubscribe(subscriber) }
  }
}

extension View {
  /// Subscribes to `transcript` while the view is on screen and `isReading`.
  func readsLiveTranscript(
    _ transcript: MeetingLiveTranscript, when isReading: Bool = true
  ) -> some View {
    modifier(MeetingLiveTranscriptSubscription(transcript: transcript, isReading: isReading))
  }
}
