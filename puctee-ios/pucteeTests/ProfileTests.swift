import SwiftUI
import Testing
@testable import puctee

@MainActor
struct ProfileTests {
  @Test func bothProfileDecodersAcceptRedactedPublicData() throws {
    let json = Data(#"{"id":1,"email":"","display_name":"Alex","username":"alex","profile_image_url":null,"is_active":true}"#.utf8)
    let decoder = SnakeCaseJSONDecoder()
    let short = try decoder.decode(User.self, from: json)
    #expect(short.email == "" && short.username == "alex")
    let full = try decoder.decode(UserAll.self, from: json)
    #expect(User(from: full) == short)
    #expect(User(from: full).email.isEmpty && full.isActive)
  }

  private func stats(_ trust: Double = 82, _ streak: Int = 3, late: Int = 2, total: Int = 8) -> TrustStats {
    .init(totalPlans: total, latePlans: late, onTimeStreak: streak,
          bestOnTimeStreak: streak, lastArrivalStatus: nil, trustLevel: trust)
  }

  @Test func presentationUsesWholePercentagesWithoutRescalingTrust() {
    let summary = stats().presentation
    #expect(summary.trust == 82 && summary.streak == 3 && summary.late == 25)
    #expect(stats(81.5, 0, late: 0, total: 0).presentation.trust == 82)
    #expect(stats(60, 0, late: 0, total: 0).presentation.late == 0)
    #expect(stats(late: 1, total: 8).presentation.late == 13)
    #expect(stats(late: 1, total: 3).presentation.late == 33)
  }

  @Test func aNewResultSupersedesAnInFlightHomeRead() async {
    let account = AccountManager()
    account.currentUser = User(id: 1, email: "", displayName: "Alex", username: "alex")
    var delayed: CheckedContinuation<TrustStats, Never>?
    var calls = 0
    let manager = TrustStatsManager {
      calls += 1
      if calls == 1 { return await withCheckedContinuation { delayed = $0 } }
      return stats()
    }
    let first = Task { await manager.fetchTrustStats(for: account) }
    while delayed == nil { await Task.yield() }
    await manager.fetchTrustStats(for: account)
    #expect(manager.state(for: 1) == .loading && calls == 1)
    await manager.fetchTrustStats(for: account, refresh: true)
    delayed?.resume(returning: stats(77))
    await first.value
    #expect(manager.state(for: 1) == .loaded(stats()) && calls == 2)
  }

  @Test func missingStatsRetryAndNewOutcomeRespectTheOwner() async throws {
    let account = AccountManager()
    let me = User(id: 1, email: "", displayName: "Alex", username: "alex")
    let other = User(id: 2, email: "", displayName: "Kai", username: "kai")
    account.currentUser = me
    var calls = 0
    let manager = TrustStatsManager {
      calls += 1
      if calls == 1 { throw URLError(.timedOut) }
      return calls == 2 ? stats() : stats(87, 4, late: 2, total: 9)
    }
    #expect(manager.state(for: me.id) == .idle)
    await manager.fetchTrustStats(for: account)
    #expect(manager.state(for: me.id) == .failed)
    try recordScreen(UserProfileTrustStatsView()
      .environment(\.accountManager, account).environment(\.trustStatsManager, manager)
      .environment(\.locale, Locale(identifier: "ja"))
      .environment(\.dynamicTypeSize, .xxxLarge)
      .padding().background(Color.passageCanvas), named: "metrics-retry", scheme: .dark)
    await manager.fetchTrustStats(for: account, refresh: true)
    await manager.fetchTrustStats(for: account)
    #expect(calls == 2 && manager.state(for: me.id) == .loaded(stats()))
    #expect(manager.state(for: other.id) == .idle)
    await manager.fetchTrustStats(for: account, refresh: true)
    #expect(manager.state(for: me.id) == .loaded(stats(87, 4, late: 2, total: 9)))
    account.currentUser = nil
    await manager.fetchTrustStats(for: account, refresh: true)
    #expect(calls == 3 && manager.state(for: nil) == .idle)
    #expect(UserProfileType.me(openPast: {}).user(in: account) == nil)
    #expect(!UserProfileType.other(user: me).isOwner)
    account.currentUser = other
    #expect(manager.state(for: other.id) == .idle)
    let delayed = TrustStatsManager {
      account.currentUser = me
      return stats()
    }
    await delayed.fetchTrustStats(for: account)
    #expect(delayed.state(for: other.id) == .idle && delayed.state(for: me.id) == .idle)
  }
}
