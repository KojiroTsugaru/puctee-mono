import CoreLocation
import SwiftUI
import Testing
@testable import puctee

@MainActor struct LocationPickerTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private let viewer = User(id: 10, email: "", displayName: "Kai", username: "kai")
  private let other = User(id: 11, email: "", displayName: "Sam", username: "sam")

  private func visit(_ id: Int, _ seconds: TimeInterval, _ name: String, _ lat: Double,
                     _ status: Plan.Status = .completed, member: Bool = true) -> Plan {
    Plan(hostId: 10, id: id, title: "Visit \(id)", startTime: now.addingTimeInterval(seconds),
         status: status, location: .init(name: name, latitude: lat, longitude: -0.00000012),
         createdAt: now, updatedAt: nil, participants: member ? [viewer] : [other], penalties: nil)
  }

  @Test func historyPrefersNewestCompletedVisit() throws {
    let account = AccountManager()
    account.currentUser = viewer
    let manager = PlanManager(accountManager: account)
    var latest = visit(3, -18, "下北沢駅", 1.12345642)
    latest.viewerPenaltyStatus = .required
    manager.myPlans = [
      visit(1, -80, "South entrance", 1.12345641),
      visit(2, -55, "下北沢駅", 1.12345675),
      visit(4, -2, "Cancelled", 1.12345642, .cancelled), latest
    ]
    let rows = manager.pastLocations(at: now)
    #expect(rows.count == 2)
    #expect(rows.map(\.id) == [3, 2])
    let first = try #require(rows.first)
    #expect(first.title == "Visit 3" && first.startTime == latest.startTime)
    #expect(first.location.name == "下北沢駅")
    #expect(first.location.latitude == latest.location.latitude)
    #expect(first.location.longitude == latest.location.longitude)
  }

  @Test func coordinateKeyMatchesSixDecimalPreviewRounding() {
    // Includes exact half cases, a binary value just below half and signed zero.
    let point = Location(name: "A", latitude: 1.0078125, longitude: -1.0078125)
    let neighbor = Location(name: "B", latitude: 1.007813, longitude: -1.007813)
    #expect(point.pinKey == neighbor.pinKey)
    let origin = Location(name: "C", latitude: -0.0, longitude: 0.0)
    let near = Location(name: "D", latitude: 0.0, longitude: 0.0000005)
    #expect(origin.pinKey == near.pinKey)
    #expect(point != neighbor)
  }

  @Test func onlyValidCompletedMembershipsSurviveDeletionAndAccountChanges() {
    let account = AccountManager()
    account.currentUser = viewer
    let manager = PlanManager(accountManager: account)
    #expect(manager.pastLocations(at: now).isEmpty)
    manager.myPlans = [
      visit(8, -100, "Gate", 0), visit(2, -100, "Gate", 1),
      visit(3, 30, "Future", 0.3), visit(4, 0, "Current", 0.4),
      visit(5, -40, "Ongoing", 0.5, .ongoing), visit(6, -10, "Invalid", 91),
      visit(7, -1, "Unrelated", 0.7, member: false), visit(9, -2, "  ", 0.9),
      visit(10, -3, "Upcoming", 10, .upcoming), visit(11, -4, "Invalid", .nan)
    ]
    #expect(manager.pastLocations(at: now).map(\.id) == [2, 8])
    manager.myPlans.removeAll { $0.id == 2 }
    #expect(manager.pastLocations(at: now).map(\.id) == [8])
    account.currentUser = other
    #expect(manager.pastLocations(at: now).isEmpty)
    manager.reset()
    manager.myPlans = [visit(7, -10, "New account only", 0.7, member: false)]
    #expect(manager.pastLocations(at: now).map(\.id) == [7])
    account.currentUser = nil
    #expect(manager.pastLocations(at: now).isEmpty)
  }

  @Test func noPermissionTimeoutOrLateFixCanPickAPlace() async {
    let empty = MeetingPointDraft(location: nil)
    let fallback = empty.camera.id
    var reads = 0
    for status in [CLAuthorizationStatus.notDetermined, .denied, .restricted] {
      await empty.centerIfAllowed(status: status) {
        reads += 1
        return .init(latitude: 1, longitude: 1)
      }
      #expect(empty.camera.id == fallback && empty.pin == nil)
    }
    #expect(reads == 0)
    await empty.centerIfAllowed(status: .authorizedWhenInUse) {
      reads += 1
      throw LocationManager.LocationError.timeout
    }
    #expect(reads == 1 && empty.camera.id == fallback && empty.value == nil)
    await empty.centerIfAllowed(status: .authorizedAlways) {
      .init(latitude: -3, longitude: 3)
    }
    #expect(empty.camera.region.center.latitude == -3 && empty.value == nil && empty.pin == nil)
    let target = visit(3, -1, "Gate", 4).location
    await empty.centerIfAllowed(status: .authorizedWhenInUse) {
      empty.select(target)
      return .init(latitude: -1, longitude: -2)
    }
    #expect(empty.camera.region.center.latitude == target.latitude && empty.value == target)
    await empty.centerIfAllowed(status: .authorizedAlways) {
      Issue.record("A selected destination needs no GPS")
      throw CancellationError()
    }
    let manual = MeetingPointDraft(location: nil)
    let before = manual.camera.id
    await manual.centerIfAllowed(status: .authorizedWhenInUse) {
      manual.beganGesture()
      return .init(latitude: -1, longitude: -2)
    }
    #expect(manual.camera.id == before && manual.pin == nil)
  }

  @Test func oneDraftPreservesThePinThroughEditingEncodingAndBothRoutes() throws {
    let saved = visit(3, -18, "下北沢駅", 1.12345642)
    let draft = MeetingPointDraft(location: nil)
    let editor = PlanEditorViewModel(now: now)
    draft.select(saved.location)
    #expect(editor.location == nil)
    #expect(draft.camera.region.center.latitude == saved.location.latitude)
    #expect(draft.value == saved.location)
    draft.zoom(0.5)
    #expect(draft.value == saved.location)
    draft.name = "  改札前 "
    #expect(draft.value != saved.location)
    let value = try #require(draft.value)
    #expect(value.name == "改札前")
    editor.titleText = "Lunch"
    editor.location = value
    let request = try #require(editor.payload(at: now))
    for place in [request.create.location, request.update.location] {
      let savedPayload = try #require(place)
      #expect(savedPayload.latitude == saved.location.latitude && savedPayload.longitude == saved.location.longitude)
      #expect(savedPayload.name == "改札前")
    }
    let reopened = MeetingPointDraft(location: value)
    #expect(reopened.value == value)
    for installed in [false, true] {
      let url = try #require(DrivingDirections(coordinate: value.coordinate).destination { _ in installed })
      let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
      let pair = query.first { $0.name == "daddr" }?.value?.split(separator: ",").compactMap { Double($0) }
      #expect(pair == [saved.location.latitude, saved.location.longitude])
    }
    reopened.name = " \n"
    #expect(reopened.value == nil)
    reopened.select(saved.location)
    reopened.move(to: .init(latitude: -1, longitude: -2))
    #expect(reopened.value != saved.location && reopened.value?.name == saved.location.name)
    #expect(editor.location == value)
  }
}
