import SwiftUI
import CoreLocation
import Testing
@testable import puctee

@MainActor struct PlanEditorTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000.1)

  private func draft() -> PlanEditorViewModel {
    let editor = PlanEditorViewModel(now: now)
    editor.location = .init(name: " Station ", latitude: -1, longitude: 1)
    editor.titleText = " Walk "
    return editor
  }

  private func saved(_ id: Int, after: TimeInterval = 3600) -> Plan {
    Plan(hostId: 1, id: id, title: "Walk", startTime: now.addingTimeInterval(after), status: .upcoming,
         location: .init(name: "Station", latitude: -1, longitude: 1), createdAt: now, updatedAt: nil,
         participants: [User(id: 1, email: "", displayName: "Alex", username: "alex")],
         penalties: [.init(id: 1, content: "Coffee")])
  }

  @Test func editsToTheSamePlanMustRefreshTheVisibleTicket() {
    let original = saved(17)
    let edited = Plan(hostId: 1, id: 17, title: "Longer walk", startTime: original.startTime, status: .upcoming,
                      location: original.location, createdAt: now, updatedAt: nil,
                      participants: original.participants, penalties: original.penalties)
    #expect(original.id == edited.id && original.title != edited.title)
    #expect([original] != [edited])
    var actionChanged = original
    actionChanged.arrivalEnabled = false
    #expect(original != actionChanged)
  }

  @Test func invalidCoordinatesCannotBeSubmitted() {
    let editor = draft()
    for value: CLLocationCoordinate2D? in [nil, .init(latitude: 91, longitude: -1),
                                          .init(latitude: 0, longitude: -.infinity),
                                          .init(latitude: .nan, longitude: 0)] {
      editor.location = value.map { Location(name: "Point", latitude: $0.latitude, longitude: $0.longitude) }
      #expect(editor.payload(at: now) == nil)
      #expect(editor.locationError != nil)
    }
  }

  @Test func blankFieldsAndStartsWithinCurrentServerSecondAreRejected() throws {
    let editor = draft()
    editor.location = .init(name: "  ", latitude: -1, longitude: 1)
    editor.titleText = " \n"
    editor.startTime = now.addingTimeInterval(0.5)
    #expect(editor.payload(at: now) == nil)
    #expect(editor.locationError != nil && editor.titleError != nil && editor.dateError != nil)
    editor.location = .init(name: " West gate ", latitude: -1, longitude: 1)
    editor.titleText = " Walk "
    editor.penaltyText = " \n"
    editor.startTime = now.addingTimeInterval(-0.5)
    #expect(editor.payload(at: now) == nil)
    editor.startTime = now.addingTimeInterval(1)
    let request = try #require(editor.payload(at: now))
    #expect(request.title == "Walk" && request.penalty == nil)
    #expect(request.location.name == "West gate" && request.location.latitude == -1)
    #expect(request.start.timeIntervalSince1970 == 1_800_000_001)
    #expect(editor.locationError == nil && editor.titleError == nil && editor.dateError == nil)
  }

  @Test func midnightAndTimeZoneChangesKeepTheSameInstant() throws {
    let formatter = ISO8601DateFormatter()
    for instant in ["2027-04-02T00:00:00+09:00", "2027-03-14T03:01:00-07:00",
                    "2027-11-07T01:30:00-08:00"] {
      let date = try #require(formatter.date(from: instant))
      let editor = draft()
      editor.startTime = date
      let request = try #require(editor.payload(at: now))
      let encoded = try #require(request.update.start_time)
      #expect(formatter.date(from: encoded) == date)
      #expect(request.create.start_time == date)
      let local = try #require(TimeZone(identifier: "Asia/Tokyo"))
      let pacific = try #require(TimeZone(identifier: "America/Los_Angeles"))
      #expect(formattedDateText(from: date, timeZone: local) != formattedDateText(from: date, timeZone: pacific))
    }
  }

  @Test func lostResponseReusesRequestIDAndConfirmsTheReturnedPlan() async throws {
    let editor = draft()
    var attempts: [UUID] = []
    var result: Plan?
    let manager = PlanManager(accountManager: AccountManager())
    manager.myPlans = [saved(1, after: 20)]
    await editor.save(at: now) { request in
      attempts.append(request.create.request_id)
      await editor.save(at: now) { _ in
        Issue.record("Duplicate write")
        return saved(88)
      } created: { _ in Issue.record("Duplicate confirmation") }
      throw URLError(.networkConnectionLost)
    } created: { _ in Issue.record("No server acknowledgement yet") }
    #expect(editor.saveError != nil && !editor.busy && editor.titleText == " Walk ")
    await editor.save(at: now) { request in
      attempts.append(request.create.request_id)
      manager.myPlans.append(saved(49))
      return saved(49)
    } created: { result = $0 }
    #expect(attempts.count == 2 && Set(attempts).count == 1)
    #expect(result?.id == 49 && manager.schedule(at: now).future.first?.id == 1)
    #expect(editor.saveError == nil && editor.saved)
    await editor.save(at: now) { _ in
      Issue.record("Already saved")
      return saved(60)
    } created: { _ in Issue.record("Repeated confirmation") }
  }

  @Test func editingAnExistingPlanNeverCelebratesAndRemovesPenalty() async throws {
    let editor = PlanEditorViewModel(plan: saved(8))
    #expect(editor.penaltyText == "Coffee" && editor.location?.name == "Station")
    editor.penaltyText = ""
    editor.titleText = "Changed"
    let request = try #require(editor.payload(at: now))
    let fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request.update)) as? [String: Any])
    #expect(fields["penalty"] is NSNull && fields["participants"] == nil)
    #expect(request.planID == 8 && request.title == "Changed")
    await editor.save(at: now) { _ in saved(8) } created: { _ in Issue.record("Edit created another plan") }
    #expect(editor.saved)
  }
}
