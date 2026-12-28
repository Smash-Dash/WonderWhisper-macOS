import Foundation
import Testing
@testable import WonderWhisper

/// The order in which the providers of a measured model are asked, from the starting order and
/// from how they have answered lately. Times are made up and nothing is sent.
struct ProviderRankingTests {
  private static let start = ["morph/fast", "particle-ai/us/fast", "wafer/fast"]

  private static func ranking() -> ProviderRanking {
    ProviderRanking([
      .init(slug: start[0], usual: 0.449), .init(slug: start[1], usual: 0.486),
      .init(slug: start[2], usual: 0.512)
    ])
  }

  private static func ranking(
    _ results: [(slug: String, seconds: TimeInterval, at: TimeInterval)]
  ) -> ProviderRanking {
    results.reduce(into: ranking()) { $0.add(.init(slug: $1.slug, seconds: $1.seconds, at: $1.at)) }
  }

  @Test func withoutResultsItIsTheStartingOrder() {
    #expect(Self.ranking().order(at: 0) == Self.start)
    #expect(ProviderRanking([]).order(at: 0).isEmpty)
  }

  @Test(arguments: [2.0, 38.9])
  func oneSlowAnswerChangesNothing(seconds: TimeInterval) {
    #expect(Self.ranking([(Self.start[0], seconds, 0)]).order(at: 1) == Self.start)
    let steady = (0..<6).map { (slug: Self.start[0], seconds: 0.45, at: Double($0) * 60) }
    #expect(Self.ranking(steady + [(Self.start[0], seconds, 360)]).order(at: 361) == Self.start)
  }

  /// A provider that turned slow after a good run is left at its third slow answer.
  @Test func aProviderThatStaysSlowIsLeft() {
    var ranking = Self.ranking((0..<6).map { (Self.start[0], 0.45, Double($0) * 60) })
    var firsts: [String] = []
    for index in 0..<4 {
      let now = 360 + Double(index) * 60
      ranking.add(.init(slug: Self.start[0], seconds: 1.0, at: now))
      firsts.append(ranking.order(at: now)[0])
    }
    #expect(firsts == [Self.start[0], Self.start[0], Self.start[1], Self.start[1]])
    #expect(ranking.order(at: 600) == [Self.start[1], Self.start[2], Self.start[0]])
  }

  /// Old results lose weight, so it is tried again, and it is left again if it is still slow.
  @Test func aProviderThatWasSlowIsTriedAgainLater() {
    let slow = (0..<4).map { (slug: Self.start[0], seconds: 1.0, at: Double($0) * 60) }
    let ranking = Self.ranking(slow)
    #expect(ranking.order(at: 200)[0] == Self.start[1])
    #expect(ranking.order(at: 200 + 3 * ProviderRanking.halfLife)[0] == Self.start[0])
    // A clock that was set back must not blow the weights up.
    #expect(ranking.order(at: -86_400)[0] == Self.start[1])
  }

  /// Small differences do not move it: 0.55 s is within a quarter of the next one's 0.486 s.
  @Test func aLittleSlowerKeepsItsPlace() {
    let ranking = Self.ranking((0..<4).map { (Self.start[0], 0.55, Double($0)) })
    #expect(ranking.order(at: 5) == Self.start)
  }

  /// When everything is slow (the network), each is tried and the first is asked again.
  @Test func aSlowNetworkEndsWithTheStartingOrder() {
    var ranking = Self.ranking()
    var firsts: [String] = []
    for index in 0..<9 {
      let first = ranking.order(at: Double(index))[0]
      firsts.append(first)
      ranking.add(.init(slug: first, seconds: 1.6, at: Double(index)))
    }
    #expect(firsts.prefix(6) == [
      Self.start[0], Self.start[0], Self.start[1], Self.start[1], Self.start[2], Self.start[2]
    ])
    #expect(firsts.suffix(3).allSatisfy { $0 == Self.start[0] })
  }

  /// Another kind of sign counts by its weight; one of no known provider, or no number, not at all.
  @Test func signalsCountByTheirWeight() {
    var ranking = Self.ranking()
    for _ in 0..<2 { ranking.add(.init(slug: Self.start[0], seconds: 3, at: 0, weight: 0.4)) }
    #expect(ranking.order(at: 0) == Self.start)
    ranking.add(.init(slug: Self.start[0], seconds: 3, at: 0, weight: 0.4))
    #expect(ranking.order(at: 0)[0] == Self.start[1])

    var untouched = Self.ranking()
    untouched.add(.init(slug: "someone/else", seconds: 0.01, at: 0))
    untouched.add(.init(slug: Self.start[0], seconds: .nan, at: 0))
    untouched.add(.init(slug: Self.start[0], seconds: 9, at: 0, weight: 0))
    #expect(untouched == Self.ranking())
  }

  /// Writing a long answer takes longer, which is not the provider's doing.
  @Test func aLongAnswerIsNotASlowOne() {
    func seconds(_ characters: Int) -> TimeInterval {
      ProviderRanking.Signal(
        slug: "a", firstToken: 0.4, finish: 1.0, characters: characters, at: 0
      ).seconds
    }
    #expect(abs(seconds(400) - 1.0) < 0.000_1)
    #expect(abs(seconds(40) - 1.0) < 0.000_1)
    #expect(abs(seconds(2_400) - 0.5) < 0.000_1)
  }

  // MARK: - What a cleanup shows

  private static func signals(
    _ report: ChatStreamReport, failure: Error? = nil
  ) -> [String: TimeInterval] {
    let signals = MeasuredCleanupProviders.signals(
      report, failure: failure, characters: 100, asked: start, at: 0
    )
    return Dictionary(signals.map { ($0.slug, ($0.seconds * 1_000).rounded() / 1_000) }) { $1 }
  }

  @Test func anAnswerCountsForTheProviderThatGaveIt() {
    var report = ChatStreamReport(firstToken: 0.4, finish: 0.5, waited: 0.5, provider: "Morph")
    #expect(Self.signals(report) == ["morph/fast": 0.5])
    report.provider = nil
    #expect(Self.signals(report) == ["morph/fast": 0.5])
    // Passed over for another one of the list, or for one that is not in it.
    report.provider = "Particle AI"
    #expect(Self.signals(report) == ["morph/fast": 2, "particle-ai/us/fast": 0.5])
    report.provider = "Together"
    #expect(Self.signals(report) == ["morph/fast": 2])
  }

  /// The answer had arrived at 0.31 s; this Mac was busy and read it 0.7 s later.
  @Test func ourOwnDelayDoesNotCountAgainstTheProvider() {
    let report = ChatStreamReport(
      firstToken: 1.01, finish: 1.02, waited: 1.02, firstTokenDelay: 0.7, finishDelay: 0.61,
      provider: "Morph"
    )
    #expect(Self.signals(report) == ["morph/fast": 0.41])
  }

  /// The first request had not answered when the second one did.
  @Test func aLostRaceCountsAgainstTheFirstProvider() {
    let won = ChatStreamReport(
      firstToken: 0.95, hedgeStartedAfter: 0.55, hedgeWon: true, finish: 1.05, waited: 1.05,
      provider: "Particle AI"
    )
    #expect(Self.signals(won) == ["morph/fast": 0.95, "particle-ai/us/fast": 0.5])
    let lost = ChatStreamReport(
      firstToken: 0.7, hedgeStartedAfter: 0.55, hedgeWon: false, finish: 0.8, waited: 0.8,
      provider: "Morph"
    )
    #expect(Self.signals(lost) == ["morph/fast": 0.8])
  }

  /// The second one's answer had arrived at 0.8 s; this Mac read it at 1.5 s. It cannot have
  /// arrived before that request had left.
  @Test func ourOwnDelayDoesNotCountAgainstTheLoserEither() {
    var won = ChatStreamReport(
      firstToken: 1.5, hedgeStartedAfter: 0.55, hedgeWon: true, finish: 1.5, waited: 1.5,
      firstTokenDelay: 0.7, finishDelay: 0.7, provider: "Particle AI"
    )
    #expect(Self.signals(won) == ["morph/fast": 0.8, "particle-ai/us/fast": 0.25])
    won.firstTokenDelay = 1.2
    #expect(Self.signals(won)["morph/fast"] == 0.55)
  }

  /// After a minute without a request, part of the wait is OpenRouter's look at the key. The time
  /// then says nothing about the provider; being passed over, silent or beaten still does.
  @Test func aColdKeyIsNotTheProvidersDoing() {
    var report = ChatStreamReport(firstToken: 0.7, finish: 0.8, waited: 0.8, provider: "Morph")
    report.keyWasCold = true
    #expect(Self.signals(report).isEmpty)
    report.provider = "Together"
    #expect(Self.signals(report) == ["morph/fast": MeasuredCleanupProviders.unavailableSeconds])

    let beaten = ChatStreamReport(
      firstToken: 1.3, hedgeStartedAfter: 0.85, hedgeWon: true, finish: 1.4, waited: 1.4,
      provider: "Particle AI", keyWasCold: true
    )
    #expect(Self.signals(beaten) == ["morph/fast": 1])
    let silent = ChatStreamReport(waited: 10, keyWasCold: true)
    #expect(Self.signals(silent, failure: ChatStreamError.noFirstToken) == ["morph/fast": 10])
  }

  /// The second one won and then broke off: the first one lost the race, but the silence after
  /// it is not its own. When neither began, both were silent.
  @Test func aStallCountsAgainstWhoeverStalled() {
    let broken = ChatStreamReport(
      firstToken: 0.95, hedgeStartedAfter: 0.55, hedgeWon: true, waited: 10.55
    )
    #expect(Self.signals(broken, failure: ChatStreamError.stalled)
      == ["morph/fast": 0.95, "particle-ai/us/fast": 10])
    let first = ChatStreamReport(firstToken: 0.7, hedgeStartedAfter: 0.55, waited: 10)
    #expect(Self.signals(first, failure: ChatStreamError.stalled) == ["morph/fast": 10])
    let silent = ChatStreamReport(hedgeStartedAfter: 0.55, waited: 10.55)
    #expect(Self.signals(silent, failure: ChatStreamError.noFirstToken)
      == ["morph/fast": 10.55, "particle-ai/us/fast": 10])
  }

  /// Silence says something about the provider. A cancelled dictation, a lost connection and a
  /// refused key do not.
  @Test func onlySilenceCountsAmongTheFailures() {
    let report = ChatStreamReport(waited: 10)
    #expect(Self.signals(report, failure: ChatStreamError.noFirstToken) == ["morph/fast": 10])
    #expect(Self.signals(report, failure: ChatStreamError.stalled) == ["morph/fast": 10])
    for failure: Error in [CancellationError(), URLError(.notConnectedToInternet),
                           ProviderError.http(status: 401, body: "")] {
      #expect(Self.signals(report, failure: failure).isEmpty)
    }
  }

  @Test func theNameInAnAnswerIsMatchedToItsSlug() {
    #expect(MeasuredCleanupProviders.isProvider("particle-ai/us/fast", named: "Particle AI"))
    #expect(MeasuredCleanupProviders.isProvider("morph/fast", named: "Morph"))
    #expect(!MeasuredCleanupProviders.isProvider("morph/fast", named: "Modal"))
  }
}
