import Testing
import SwiftUI
@testable import puctee

@MainActor
struct ScheduleTests {
  private let clock = Date(timeIntervalSince1970: 3_800_000_000)

  private func plan(_ id: Int, _ offset: TimeInterval, status: Plan.Status = .upcoming,
                    name: String = "Park", participants: [User] = []) -> Plan {
    Plan(hostId: 1, id: id, title: "Meetup \(id)", startTime: clock.addingTimeInterval(offset),
         status: status, location: .init(name: name, latitude: -5, longitude: -10),
         createdAt: clock, updatedAt: nil, participants: participants, penalties: nil)
  }

  @Test func previewAndBothMapsProvidersUseTheSameSavedPin() throws {
    let meetup = plan(9, 230)
    let pin = meetup.location.coordinate
    let preview = MeetingPointPreview(coordinate: pin)
    #expect(preview.region.center.latitude == pin.latitude)
    #expect(preview.region.center.longitude == pin.longitude)
    let route = DrivingDirections(coordinate: pin)
    var probed = false
    let google = try #require(route.destination {
      probed = $0.scheme == "comgooglemaps"
      return true
    })
    let apple = try #require(route.destination { _ in false })
    #expect(probed && google.scheme == "comgooglemaps")
    #expect(apple.host == "maps.apple.com" && apple.scheme == "https")
    for (url, key, mode) in [(google, "directionsmode", "driving"), (apple, "dirflg", "d")] {
      let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
      #expect(items.count == 2)
      #expect(items.first { $0.name == "daddr" }?.value == "-5.0,-10.0")
      #expect(items.first { $0.name == key }?.value == mode)
    }
    #expect(meetup.canRoute)
    #expect(!plan(4, 0, status: .completed).canRoute)
    #expect(!plan(5, 0, status: .cancelled).canRoute)
  }

  @Test func newOrEditedMeetupAlwaysLeadsWithTheNearestStart() {
    let manager = PlanManager(accountManager: AccountManager())
    manager.myPlans = (1...51).reversed().map { plan($0, TimeInterval($0 * 100)) }
    manager.myPlans.append(plan(53, 50))
    manager.myPlans[0] = plan(51, 50, name: "West Gate")
    let future = manager.schedule(at: clock).future
    #expect(future.prefix(4).map(\.id) == [51, 53, 1, 2])
    #expect(future.first?.location.name == "West Gate")
    #expect(Set(future.map(\.id)).count == 52)
  }

  @Test func overlappingStartsStayVisibleUntilSettled() {
    let manager = PlanManager(accountManager: AccountManager())
    #expect(manager.schedule(at: clock).future.isEmpty)
    var starting = plan(5, 0)
    starting.arrivalEnabled = true
    manager.myPlans = [starting]
    let before = manager.schedule(at: clock.addingTimeInterval(-1))
    #expect(before.future.map(\.id) == [5])
    #expect(before.nextBoundary == clock)
    #expect(manager.schedule(at: clock).inProgress.map(\.id) == [5])
    let second = plan(2, -10, status: .ongoing)
    var historic = plan(3, -999, status: .ongoing)
    historic.arrivalEnabled = false
    manager.myPlans += [historic, second, plan(8, 120)]
    let checkedIn = manager.schedule(at: clock)
    #expect(checkedIn.inProgress.map(\.id) == [2, 5])
    #expect(checkedIn.nextBoundary == clock.addingTimeInterval(50))
    #expect(checkedIn.future.map(\.id) == [8])
    let late = manager.schedule(at: clock.addingTimeInterval(61))
    #expect(late.inProgress.map(\.id) == [2, 5])
    #expect(late.past.isEmpty)
    manager.myPlans = [plan(5, 0, status: .completed), plan(2, -10, status: .cancelled)]
    let settled = manager.schedule(at: clock.addingTimeInterval(61))
    #expect(settled.inProgress.isEmpty && settled.future.isEmpty)
    #expect(settled.past.map(\.id) == [5, 2])
  }

  @Test func onlyLegacyStartedPlansWithEvidenceUseInProgress() {
    let manager = PlanManager(accountManager: AccountManager())
    var disabled = plan(3, 0)
    disabled.arrivalEnabled = false
    manager.myPlans = [plan(1, 0), plan(2, -10, status: .ongoing), disabled]
    #expect(manager.schedule(at: clock).inProgress.map(\.id) == [2])
    #expect(manager.schedule(at: clock, reminders: [1, 3]).inProgress.map(\.id) == [2, 1])
  }

  @Test func pastPrioritizesActionsOncePerMeetup() {
    let manager = PlanManager(accountManager: AccountManager())
    var proof = plan(1, -252, status: .completed)
    proof.viewerPenaltyStatus = .required
    proof.pendingReviewIds = [1, 2]
    var review = plan(3, -10, status: .completed)
    review.pendingReviewIds = [5]
    var waiting = plan(2, -10, status: .completed)
    waiting.viewerPenaltyStatus = .pendingApproval
    var cancelled = plan(4, -1, status: .cancelled)
    cancelled.viewerPenaltyStatus = .required
    manager.myPlans = [proof, plan(6, -50, status: .completed), review, cancelled, waiting]
    let result = manager.schedule(at: clock)
    #expect(result.pending.map(\.id) == [2, 3, 1])
    #expect(result.history.map(\.id) == [4, 6])
    #expect(result.past.map(\.id) == [4, 2, 3, 6, 1])
    #expect(result.pending.last?.pendingReviewIds == [1, 2])
  }

  @Test func retryAndLongLabelsRemainReadableAtSmallWidths() async throws {
    let owner = AccountManager()
    owner.currentUser = User(id: 3, email: "", displayName: "A", username: "a")
    let manager = PlanManager(accountManager: owner) { _ in throw URLError(.timedOut) }
    await manager.fetchPlans()
    try recordScreen(ScrollView {
      HomePlanListTabView(selectedTab: .constant(.upcoming)).padding()
    }
    .environment(\.planManager, manager)
    .environment(\.locale, Locale(identifier: "ja"))
    .environment(\.dynamicTypeSize, .accessibility1)
    .background(Color.passageCanvas), named: "schedule-retry-ja", scheme: .dark,
                     size: CGSize(width: 320, height: 650))
    let group = (1...7).map { User(id: $0, email: "", displayName: "Sam", username: "s\($0)") }
    let longName = "West Gate by the information desk on the ground floor"
    let meet = plan(8, 100, name: longName, participants: group)
    #expect(meet.location.name == longName)
    try recordScreen(NavigationStack {
      ScrollView { PlanTicket(plan: meet, opensDetail: true).padding() }
        .background(Color.passageCanvas)
    }
    .environment(\.dynamicTypeSize, .accessibility1), named: "schedule-long-en", scheme: .light,
                     size: CGSize(width: 320, height: 850))
    var due = plan(2, -100, status: .completed, participants: group)
    due.viewerPenaltyStatus = .required
    due.pendingReviewIds = [10, 11]
    let history = PlanManager(accountManager: owner) { _ in
      [due, plan(3, -80, status: .cancelled), plan(4, -70, status: .completed)]
    }
    await history.fetchPlans()
    try recordScreen(NavigationStack {
      ScrollView { HomePlanListTabView(selectedTab: .constant(.past)).padding() }
        .background(Color.passageCanvas)
    }.environment(\.planManager, history), named: "schedule-past-en", scheme: .light)
  }

  @Test func aNewRequestCannotBeOverwrittenByAnOlderOne() async {
    let owner = AccountManager()
    owner.currentUser = User(id: 3, email: "", displayName: "A", username: "a")
    var first: CheckedContinuation<[Plan], Never>?
    var attempt = 0
    let manager = PlanManager(accountManager: owner) { _ in
      attempt += 1
      if attempt == 1 { return await withCheckedContinuation { first = $0 } }
      return [plan(5, 0, name: "Changed")]
    }
    let old = Task { await manager.fetchPlans() }
    while first == nil { await Task.yield() }
    #expect(manager.loading && !manager.hasSnapshot)
    await manager.fetchPlans()
    first?.resume(returning: [plan(5, 20, name: "Outdated")])
    await old.value
    #expect(manager.myPlans.first?.location.name == "Changed")
    #expect(manager.myPlans.first?.startTime == clock)
    #expect(!manager.loading && !manager.loadFailed)
  }

  @Test func failedRefreshKeepsSnapshotAndIgnoresLateLogoutResponse() async {
    let owner = AccountManager()
    owner.currentUser = User(id: 3, email: "", displayName: "A", username: "a")
    var attempt = 0
    let manager = PlanManager(accountManager: owner) { statuses in
      attempt += 1
      #expect(Set(statuses) == [.upcoming, .ongoing, .completed, .cancelled])
      if attempt == 1 || attempt == 3 { throw URLError(.notConnectedToInternet) }
      if attempt == 4 { owner.currentUser = nil }
      return [plan(attempt, 200)]
    }
    #expect(!manager.hasSnapshot && !manager.loadFailed)
    await manager.fetchPlans()
    #expect(!manager.hasSnapshot && manager.loadFailed)
    await manager.fetchPlans()
    #expect(manager.hasSnapshot && !manager.loadFailed)
    await manager.fetchPlans()
    #expect(manager.myPlans.map(\.id) == [2] && manager.loadFailed)
    manager.reset()
    await manager.fetchPlans()
    #expect(manager.myPlans.isEmpty && !manager.loadFailed && !manager.hasSnapshot)
  }
}
