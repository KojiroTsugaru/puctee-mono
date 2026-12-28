import Foundation
import Testing
import SwiftUI
import UserNotifications
@testable import puctee

struct ArrivalReminderTests {
  private let start = Date(timeIntervalSince1970: 2_000_000_000)

  @Test func windowIsHalfOpen() {
    let plan = ArrivalReminder(planId: 10, userId: 2, title: "Lunch", startTime: start)
    #expect(!plan.contains(start.addingTimeInterval(-0.01)))
    #expect(plan.contains(start))
    #expect(plan.contains(start.addingTimeInterval(59.999)))
    #expect(!plan.contains(start.addingTimeInterval(60)))
  }

  @Test func notificationRoundTrip() throws {
    let plan = ArrivalReminder(planId: 10, userId: 2, title: "Lunch", startTime: start)
    let request = try plan.request()
    #expect(request.identifier == Env.name + ".arrival-2-10")
    #expect(request.content.categoryIdentifier == ArrivalReminder.category)
    #expect(request.content.sound != nil)
    #expect(ArrivalReminder.decode(request) == plan)
    let stale = UNNotificationRequest(identifier: "other.arrival-2-10",
                                      content: request.content, trigger: request.trigger)
    #expect(ArrivalReminder.decode(stale) == nil)
    let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
    #expect(!trigger.repeats)
    #expect(trigger.nextTriggerDate() == start)
  }

  @Test func reschedulingPreservesOnlySameAccountAndPlanIdentifier() {
    let plan = ArrivalReminder(planId: 10, userId: 2, title: "Lunch", startTime: start)
    let edited = ArrivalReminder(planId: 10, userId: 2, title: "Dinner", startTime: start.addingTimeInterval(3600))
    let other = ArrivalReminder(planId: 10, userId: 1, title: "Lunch", startTime: start)
    let overlap = ArrivalReminder(planId: 11, userId: 2, title: "Lunch", startTime: start)
    #expect(plan.identifier == edited.identifier)
    #expect(plan != edited)
    #expect(plan.identifier != other.identifier)
    #expect(plan.identifier != overlap.identifier)
  }

  @Test func foregroundOffersConfirmation() {
    var events = ArrivalEvents()
    let plan = ArrivalReminder(planId: 10, userId: 2, title: "Lunch", startTime: start)
    _ = events.changed(.active, at: start.addingTimeInterval(-5))
    _ = events.changed(.inactive, at: start)
    _ = events.changed(.active, at: start.addingTimeInterval(1))
    let foreground = events.consume([plan], userId: 2, now: start.addingTimeInterval(2))
    #expect(foreground.count == 1)
    events.taps = [plan]
    let tapped = events.consume([plan], userId: 2, now: start.addingTimeInterval(3))
    #expect(tapped.isEmpty)
  }

  @Test func openingAndTapCoalesceAcrossOverlaps() {
    var events = ArrivalEvents()
    let first = ArrivalReminder(planId: 1, userId: 2, title: "Lunch", startTime: start)
    let second = ArrivalReminder(planId: 2, userId: 2, title: "Coffee", startTime: start)
    let other = ArrivalReminder(planId: 3, userId: 3, title: "Dinner", startTime: start)
    events.taps = [first, first, other]
    _ = events.changed(.active, at: start)
    let actions = events.consume([first, second, other], userId: 2, now: start)
    #expect(actions.map { $0.reminder.planId } == [1, 2])
    let next = events.consume([first, second], userId: 2, now: start)
    #expect(next.isEmpty)
    _ = events.changed(.background, at: start)
    _ = events.changed(.active, at: start.addingTimeInterval(2))
    let reopened = events.consume([second], userId: 2, now: start.addingTimeInterval(3))
    #expect(reopened.isEmpty)
  }

  @Test func expiredAndRescheduledTapsDoNotRequestGPS() {
    var events = ArrivalEvents()
    let plan = ArrivalReminder(planId: 1, userId: 2, title: "Lunch", startTime: start)
    let moved = ArrivalReminder(planId: 1, userId: 2, title: "Dinner", startTime: start.addingTimeInterval(3600))
    events.taps = [plan]
    let stale = events.consume([moved], userId: 2, now: start)
    #expect(stale.isEmpty)
    events.taps = [plan]
    let expired = events.consume([], userId: 2, now: plan.deadline)
    #expect(expired.isEmpty)
  }

  @Test func interruptedSubmissionSurvivesRelaunchAndReplaysWithoutGPS() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let plan = ArrivalReminder(planId: 1, userId: 2, title: "Lunch", startTime: start)
    let original = UnconfirmedArrivals(defaults: defaults, userId: 2)
    original.record(plan)
    original.record(plan)
    let restored = UnconfirmedArrivals(defaults: defaults, userId: 2)
    #expect(restored.reminders == [plan])
    #expect(UnconfirmedArrivals(defaults: defaults, userId: 3).reminders.isEmpty)

    var events = ArrivalEvents()
    _ = events.changed(.active, at: start)
    let replay = events.consume([], userId: 2, now: start, unconfirmed: restored.reminders)
    #expect(replay.count == 1 && replay[0].replayOnly)
    #expect(events.consume([], userId: 2, now: start, unconfirmed: restored.reminders).isEmpty)
    restored.remove(plan.planId)
    #expect(original.reminders.isEmpty)
  }

  @Test func interruptedCheckCoalescesWithTapAndOpening() {
    var events = ArrivalEvents()
    let plan = ArrivalReminder(planId: 1, userId: 2, title: "Lunch", startTime: start)
    events.taps = [plan]
    _ = events.changed(.active, at: start)
    let actions = events.consume([plan], userId: 2, now: start, unconfirmed: [plan])
    #expect(actions.count == 1 && !actions[0].replayOnly)
  }
}

struct LiveMapTests {
  @Test func filtersAndExpiresSnapshots() throws {
    let json = #"[{"plan_id":1,"user_id":2,"display_name":"Test","latitude":1,"longitude":2,"expires_at":105.5}]"#
    let rows = try JSONDecoder().decode([LocationShare].self, from: Data(json.utf8))
    let now = Date(timeIntervalSince1970: 100)
    #expect(LocationShareWSManager.markers(rows, plan: 1, viewer: 3, now: now)[2] != nil)
    #expect(LocationShareWSManager.markers(rows, plan: 2, viewer: 3, now: now).isEmpty)
    #expect(LocationShareWSManager.markers(rows, plan: 1, viewer: 2, now: now).isEmpty)
    #expect(LocationShareWSManager.markers(rows, plan: 1, viewer: 3, now: now.addingTimeInterval(6)).isEmpty)
  }
}

struct SharedInvitationTests {
  @Test func onlyCredentialLinksOpenPreview() {
    let token = String(repeating: "a", count: 32)
    #expect(Invitation.token(from: URL(string: "puctee://invite#\(token)")!) == token)
    for link in ["puctee://plan/10/invite", "puctee://invite#123", "other://invite#\(token)"] {
      #expect(Invitation.token(from: URL(string: link)!) == nil)
    }
  }
}

@MainActor
struct CheckInConsentTests {
  @Test func deniedLocationShowsSettingsGuidanceWithoutSubmitting() async throws {
    let plan = ArrivalReminder(planId: 313, userId: 876, title: "Lunch",
                               startTime: Date().addingTimeInterval(-10))
    let checks = ArrivalCheckCoordinator(loadReminders: { [plan] }, locate: { _ in
      throw LocationManager.LocationError.notAuthorized
    }, submit: { _, _ in
      Issue.record("Check-in submitted without location permission")
      throw CancellationError()
    })
    defer { checks.accountChanged(nil) }
    checks.accountChanged(plan.userId)
    checks.sceneChanged(.active)
    for _ in 0..<50 where checks.prompts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    try #require(checks.prompts == [plan])
    checks.respond(to: plan, confirm: true)
    for _ in 0..<50 where checks.message == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(checks.message?.contains("Settings") == true)
  }

  @Test(arguments: [true, false])
  func directLaunchAndTapRequireConfirmation(tap: Bool) async throws {
    let plan = ArrivalReminder(planId: 312, userId: 875, title: "Coffee",
                               startTime: Date().addingTimeInterval(-10))
    var calls: [String] = []
    let checks = ArrivalCheckCoordinator(loadReminders: { [plan] }, locate: { _ in
      calls.append("location")
      return LocationCheckRequest(latitude: 0, longitude: 0)
    }, submit: { id, location in
      #expect(id == plan.planId)
      #expect(location?.latitude == 0)
      calls.append("post")
      try await Task.sleep(for: .milliseconds(300))
      return LocationCheckResponse(isArrived: true, distance: 0, prevTrustLevel: 60, newTrustLevel: 68)
    })
    defer { checks.accountChanged(nil) }
    checks.accountChanged(plan.userId)
    if tap { checks.tapped(plan) }
    checks.sceneChanged(.active)
    for _ in 0..<50 where checks.prompts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(checks.prompts == [plan])
    #expect(calls.isEmpty)
    checks.respond(to: plan, confirm: true)
    checks.respond(to: plan, confirm: true)
    checks.tapped(plan)
    for _ in 0..<50 where calls.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(calls == ["location", "post"])
    #expect(checks.prompts.isEmpty)
  }

  @Test func editEncodesPenaltyRemoval() throws {
    let update = PlanUpdateRequest(title: "Lunch", status: nil, start_time: nil, penalty: nil, location: nil)
    let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(update)) as? [String: Any]
    #expect(body?["penalty"] is NSNull)
    #expect(body?["participants"] == nil)
  }
}
