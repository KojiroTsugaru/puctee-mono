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

  @Test func foregroundRequiresTap() {
    var events = ArrivalEvents()
    let plan = ArrivalReminder(planId: 10, userId: 2, title: "Lunch", startTime: start)
    _ = events.changed(.active, at: start.addingTimeInterval(-5))
    _ = events.changed(.inactive, at: start)
    _ = events.changed(.active, at: start.addingTimeInterval(1))
    let foreground = events.consume([plan], userId: 2, now: start.addingTimeInterval(2))
    #expect(foreground.isEmpty)
    events.taps = [plan]
    let tapped = events.consume([plan], userId: 2, now: start.addingTimeInterval(3))
    #expect(tapped.count == 1 && !tapped[0].replayOnly)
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
    #expect(reopened.count == 1)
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
    #expect(expired.count == 1 && expired[0].replayOnly)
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
