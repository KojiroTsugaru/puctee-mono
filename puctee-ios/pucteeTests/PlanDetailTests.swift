import SwiftUI
import Testing
@testable import puctee

@MainActor
struct PlanDetailTests {
  @Test func deleteCannotReportSuccessAfterSignOut() async {
    let manager = PlanManager(accountManager: AccountManager())
    await #expect(throws: AuthError.self) {
      try await manager.deletePlan(id: 99)
    }
  }

  private let start = Date(timeIntervalSince1970: 3_700_000_000)

  private func meeting(_ host: Int? = 1, _ status: Plan.Status = .upcoming, name: String = "West",
                       pin: Double = -5, roster: [Int] = [1, 2]) -> Plan {
    Plan(hostId: host, id: 15, title: "Walk", startTime: start, status: status,
         location: Location(name: name, latitude: pin, longitude: -8),
         createdAt: start, updatedAt: nil,
         participants: roster.map { User(id: $0, email: "", displayName: "Guest", username: "guest\($0)") },
         penalties: nil)
  }

  @Test func editingAndDepartureRequireCurrentFutureMembership() {
    let now = start.addingTimeInterval(-1)
    #expect(meeting().access(for: 1, at: now) == .host)
    #expect(meeting().access(for: 2, at: now) == .guest)
    #expect(meeting().access(for: nil, at: now) == .unavailable)
    #expect(meeting().access(for: 4, at: now) == .unavailable)
    #expect(meeting(1, roster: [2]).access(for: 1, at: now) == .unavailable)
    #expect(meeting(nil).access(for: 1, at: now) == .guest)
    for status in [Plan.Status.ongoing, .completed, .cancelled] {
      #expect(meeting(1, status).access(for: 1, at: now) == .readOnly)
      #expect(meeting(1, status).access(for: 2, at: now) == .readOnly)
    }
    #expect(meeting().access(for: 1, at: start) == .readOnly)
    #expect(meeting().access(for: 2, at: start) == .readOnly)
  }

  @Test func bothEntriesRequireAnAuthorizedPinAndUseTheLatestRoster() async {
    for detail in [PlanDetailModel(plan: meeting()), PlanDetailModel(id: 15)] {
      #expect(detail.plan == nil && detail.loading)
      await detail.load(viewer: 1) { id in
        #expect(id == 15 && detail.loading)
        return meeting()
      }
      #expect(detail.plan?.location.name == "West" && !detail.loading)
      await detail.load(viewer: 1) { _ in meeting(1, name: "East", pin: -7, roster: [1]) }
      #expect(detail.plan?.location.name == "East")
      #expect(detail.plan?.location.coordinate.latitude == -7)
      #expect(detail.plan?.participants.map(\.id) == [1])
      await detail.load(viewer: 1) { _ in throw URLError(.timedOut) }
      #expect(detail.plan == nil && detail.problem == .network)
      await detail.load(viewer: 1) { _ in meeting() }
      #expect(detail.plan != nil && detail.problem == nil)
      await detail.load(viewer: 1) { _ in meeting(2, roster: [2]) }
      #expect(detail.plan == nil && detail.problem == .unavailable)
      await detail.load(viewer: 1) { _ in throw AuthError.serverError(404) }
      #expect(detail.plan == nil && detail.problem == .unavailable)
    }
    let invalid = PlanDetailModel(id: nil)
    await invalid.load(viewer: 1) { _ in
      Issue.record("An invalid destination must not make a request")
      return meeting()
    }
    #expect(invalid.problem == .unavailable && invalid.plan == nil)
  }

  @Test func anExplicitOriginIsAValidPin() throws {
    let preview = MeetingPointPreview(coordinate: .init(latitude: 0, longitude: 0))
    #expect(preview.region.center.latitude == 0 && preview.region.center.longitude == 0)
    let route = DrivingDirections(coordinate: preview.coordinate)
    #expect(route.destination { _ in false } != nil)
    try recordScreen(preview.padding().background(Color.passageCanvas),
                     named: "origin-map", scheme: .light)
  }

  @Test func missingPinCannotCreateADirectionsAction() async throws {
    let invalid = PlanResponse(hostId: 1, title: "Coffee", startTime: start, id: 15,
                               status: "upcoming", createdAt: start, updatedAt: nil,
                               participants: meeting().participants, locations: [], penalties: nil)
    let model = PlanDetailModel(plan: meeting())
    await model.load(viewer: 1) { _ in try Plan(from: invalid) }
    #expect(model.plan == nil && model.problem == .unavailable)
    #expect(DrivingDirections(coordinate: .init(latitude: 91, longitude: 0)).destination { _ in
      Issue.record("No Maps check should occur for an invalid destination")
      return false
    } == nil)
  }
}
