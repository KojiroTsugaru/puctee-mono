import Foundation
import CoreLocation
import Testing
import SwiftUI
import UserNotifications
@testable import puctee

#if targetEnvironment(simulator)
struct TestEnvironmentTests {
  @Test func testHostUsesJourneyServer() {
    #expect(Env.localJourney)
    #expect(Env.API.baseURL == "http://127.0.0.1:18765/api/")
  }
}
#endif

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
  @MainActor @Test func cannotOpenAnotherMembersWindow() {
    let account = AccountManager()
    account.currentUser = User(id: 77, email: "", displayName: "Visitor", username: "visitor")
    let now = Date()
    let plan = Plan(hostId: 1, id: 81, title: "Garden", startTime: now + 240, status: .upcoming,
                    location: Location(name: "Gate", latitude: 0, longitude: 0),
                    createdAt: now, updatedAt: nil,
                    participants: [1, 2].map { User(id: $0, email: "", displayName: "Peer", username: "peer") },
                    penalties: nil)
    let coordinator = LocationShareWSCoordinator(accountManager: account)
    coordinator.updatePlans([plan])
    let opensForOutsider = coordinator.getWebsocket(planId: plan.id) != nil
    #expect(!opensForOutsider)
    coordinator.updatePlans([])
  }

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
  @Test func onlyTheExactInviteURLCanCarryACredential() throws {
    let value = String(repeating: "a", count: 32)
    for address in ["puctee://invite?old=1", "puctee://user@invite", "puctee://invite:80",
                    "puctee://invite/join", "puctee://invite/", "puctee://invite?"] {
      let url = try #require(URL(string: address + "#" + value))
      #expect(Invitation.token(from: url) == nil)
    }
  }

  @Test func onlyCredentialLinksOpenPreview() {
    let token = String(repeating: "a", count: 32)
    #expect(Invitation.token(from: URL(string: "puctee://invite#\(token)")!) == token)
    for link in ["puctee://plan/10/invite", "puctee://invite#123", "other://invite#\(token)"] {
      #expect(Invitation.token(from: URL(string: link)!) == nil)
    }
  }
}

private final class StationaryLocationManager: CLLocationManager {
  override var authorizationStatus: CLAuthorizationStatus { .authorizedWhenInUse }
  var precision: CLAccuracyAuthorization = .fullAccuracy
  override var accuracyAuthorization: CLAccuracyAuthorization { precision }
  var purpose: String?
  override func requestTemporaryFullAccuracyAuthorization(withPurposeKey purposeKey: String,
                                                          completion: ((Error?) -> Void)? = nil) {
    purpose = purposeKey
    completion?(nil)
  }
  var starts = 0
  var stopped = false
  override func startUpdatingLocation() { starts += 1 }
  override func stopUpdatingLocation() { stopped = true }

  func send(age: TimeInterval, accuracy: Double) {
    let fix = CLLocation(coordinate: .init(latitude: 37, longitude: -122), altitude: 0,
                         horizontalAccuracy: accuracy, verticalAccuracy: 1,
                         timestamp: Date().addingTimeInterval(-age))
    delegate?.locationManager?(self, didUpdateLocations: [fix])
  }
}

@MainActor
struct CheckInConsentTests {
  #if targetEnvironment(simulator) && CHECK_IN_GPS_TEST
  // Enable CHECK_IN_GPS_TEST only on a simulator with location permission and a GPS feed.
  @Test
  func systemLocationCallbackAfterConfirmation() async throws {
    let plan = ArrivalReminder(planId: 328, userId: 887, title: "Location probe",
                               startTime: Date().addingTimeInterval(-10))
    var submitted = 0
    let checks = ArrivalCheckCoordinator(loadReminders: { [plan] }, submit: { _, point in
      _ = try #require(point)
      submitted += 1
      return LocationCheckResponse(isArrived: true, distance: 0, prevTrustLevel: 60, newTrustLevel: 68)
    })
    defer { checks.accountChanged(nil) }
    checks.accountChanged(plan.userId)
    checks.sceneChanged(.active)
    for _ in 0..<100 where checks.prompts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    try #require(checks.prompts == [plan])
    checks.respond(to: plan, confirm: true)
    for _ in 0..<170 where !checks.checking.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    #expect(checks.retryReasons[plan.planId] == nil)
    #expect(checks.notice == nil)
    #expect(submitted == 1)
  }
  #endif

  @Test func backgroundCancelsCheckWithoutPublishingDuringSceneUpdate() async throws {
    let plan = ArrivalReminder(planId: 327, userId: 886, title: "Lunch",
                               startTime: Date().addingTimeInterval(-5))
    let checks = ArrivalCheckCoordinator(loadReminders: { [plan] }, locate: { _ in
      try await Task.sleep(for: .seconds(5))
      return LocationCheckRequest(latitude: 0, longitude: 0)
    }, submit: { _, _ in
      Issue.record("Cancelled check-in was submitted")
      throw CancellationError()
    })
    defer { checks.accountChanged(nil) }
    checks.accountChanged(plan.userId)
    checks.sceneChanged(.active)
    for _ in 0..<50 where checks.prompts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    checks.respond(to: plan, confirm: true)
    try #require(checks.checking[plan.planId] == plan)
    var publications = 0
    let observer = checks.objectWillChange.sink { publications += 1 }
    checks.sceneChanged(.background)
    #expect(publications == 0)
    observer.cancel()
    for _ in 0..<50 where !checks.checking.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(checks.checking.isEmpty)
    checks.sceneChanged(.active)
    for _ in 0..<50 where checks.prompts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(checks.prompts == [plan])
  }

  @Test func approximateAccessRequestsPrecisionBeforeReading() async throws {
    let plan = ArrivalReminder(planId: 324, userId: 883, title: "Lunch",
                               startTime: Date().addingTimeInterval(-5))
    let manager = StationaryLocationManager()
    manager.precision = .reducedAccuracy
    await #expect(throws: CheckInLocation.Failure.reducedAccuracy) {
      try await CheckInLocation(manager: manager).read(for: plan)
    }
    #expect(manager.purpose == "ArrivalCheckIn" && manager.starts == 0)
  }

  @Test func rejectsPreStartReadingAndAcceptsRecentInWindowReading() async throws {
    let plan = ArrivalReminder(planId: 325, userId: 884, title: "Lunch",
                               startTime: Date().addingTimeInterval(-2))
    let manager = StationaryLocationManager()
    let read = Task { try await CheckInLocation(manager: manager).read(for: plan) }
    for _ in 0..<50 where manager.starts == 0 { try await Task.sleep(for: .milliseconds(10)) }
    manager.send(age: 3, accuracy: 10)
    try await Task.sleep(for: .milliseconds(20))
    #expect(!manager.stopped)
    manager.send(age: 1, accuracy: 10)
    let point = try await read.value
    #expect(point.latitude == 37 && manager.stopped)
  }

  @Test(arguments: [true, false])
  func deadlineDistinguishesStaleFromMissingSamples(stale: Bool) async throws {
    let plan = ArrivalReminder(planId: 330, userId: 890, title: "Station", startTime: Date() - 59.2)
    let manager = StationaryLocationManager()
    let read = Task { try await CheckInLocation(manager: manager).read(for: plan) }
    for _ in 0..<50 where manager.starts == 0 { try await Task.sleep(for: .milliseconds(10)) }
    if stale { manager.send(age: 15, accuracy: 5) }
    await #expect(throws: stale ? CheckInLocation.Failure.stale : .noUpdates) { try await read.value }
    #expect(manager.stopped && manager.starts == 1)
  }

  @Test func reportsBestAccuracyWhenNoReadingQualifies() async throws {
    let plan = ArrivalReminder(planId: 326, userId: 885, title: "Lunch",
                               startTime: Date().addingTimeInterval(-59.5))
    let manager = StationaryLocationManager()
    let read = Task { try await CheckInLocation(manager: manager).read(for: plan) }
    for _ in 0..<50 where manager.starts == 0 { try await Task.sleep(for: .milliseconds(10)) }
    manager.send(age: 0, accuracy: 140)
    manager.send(age: 0, accuracy: 300)
    await #expect(throws: CheckInLocation.Failure.inaccurate(140)) { try await read.value }
  }

  @Test func stationaryDeviceWaitsForFreshFixAndSubmitsBeforeExpiry() async throws {
    let plan = ArrivalReminder(planId: 321, userId: 880, title: "Lunch",
                               startTime: Date().addingTimeInterval(-5))
    let manager = StationaryLocationManager()
    var submissions = 0
    let checks = ArrivalCheckCoordinator(loadReminders: { [plan] }, locate: { reminder in
      try await CheckInLocation(manager: manager).read(for: reminder)
    }, submit: { id, point in
      #expect(plan.contains(Date()))
      #expect(id == plan.planId && point?.latitude == 37 && point?.longitude == -122)
      submissions += 1
      return LocationCheckResponse(isArrived: true, distance: 0, prevTrustLevel: 60, newTrustLevel: 68)
    })
    defer { checks.accountChanged(nil) }
    checks.accountChanged(plan.userId)
    checks.sceneChanged(.active)
    for _ in 0..<50 where checks.prompts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(manager.starts == 0)
    checks.respond(to: plan, confirm: true)
    #expect(checks.checking[plan.planId] == plan)
    for _ in 0..<50 where manager.starts == 0 { try await Task.sleep(for: .milliseconds(10)) }
    manager.send(age: 30, accuracy: 5)
    manager.send(age: 0, accuracy: 500)
    manager.delegate?.locationManager?(manager, didFailWithError: CLError(.locationUnknown))
    try await Task.sleep(for: .milliseconds(30))
    #expect(submissions == 0 && !manager.stopped)
    manager.send(age: 0, accuracy: 10)
    for _ in 0..<50 where !checks.checking.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(manager.stopped && submissions == 1)
    #expect(checks.checking.isEmpty && checks.prompts.isEmpty)
  }

  @Test func timeoutOffersExplicitRetryWithoutEmptySubmission() async throws {
    let plan = ArrivalReminder(planId: 322, userId: 881, title: "Lunch",
                               startTime: Date().addingTimeInterval(-5))
    var attempts = 0
    var submissions = 0
    let checks = ArrivalCheckCoordinator(loadReminders: { [plan] }, locate: { _ in
      attempts += 1
      if attempts == 1 { throw LocationManager.LocationError.timeout }
      return LocationCheckRequest(latitude: 0, longitude: 0)
    }, submit: { _, point in
      #expect(point != nil)
      submissions += 1
      return LocationCheckResponse(isArrived: true, distance: 0, prevTrustLevel: 60, newTrustLevel: 68)
    })
    defer { checks.accountChanged(nil) }
    checks.accountChanged(plan.userId)
    checks.sceneChanged(.active)
    for _ in 0..<50 where checks.prompts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    checks.respond(to: plan, confirm: true)
    for _ in 0..<50 where checks.retryReasons.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    try #require(checks.retryReasons[plan.planId] != nil)
    #expect(submissions == 0 && attempts == 1 && checks.checking.isEmpty)
    checks.respond(to: plan, confirm: true)
    for _ in 0..<50 where submissions == 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(attempts == 2 && submissions == 1 && checks.retryReasons.isEmpty)
  }

  @Test func deniedLocationShowsSettingsGuidanceWithoutSubmitting() async throws {
    let plan = ArrivalReminder(planId: 313, userId: 876, title: "Lunch",
                               startTime: Date().addingTimeInterval(-10))
    var loads = 0
    let checks = ArrivalCheckCoordinator(loadReminders: { loads += 1; return [plan] }, locate: { _ in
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
    for _ in 0..<50 where checks.notice == nil { try await Task.sleep(for: .milliseconds(10)) }
    let notice = try #require(checks.notice)
    #expect(notice.text.contains("Settings"))
    // Dismissing iOS permission UI makes the scene active, which reloads the schedule.
    checks.sceneChanged(.inactive)
    checks.sceneChanged(.active)
    checks.refresh()
    for _ in 0..<50 where loads < 2 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(loads == 2)
    #expect(checks.prompts.isEmpty)
    checks.dismissNotice(UUID())
    await Task.yield()
    #expect(checks.notice?.id == notice.id)
    checks.dismissNotice(notice.id)
    #expect(checks.notice?.id == notice.id)
    for _ in 0..<50 where checks.notice != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(checks.notice == nil)
    checks.sceneChanged(.background)
    checks.sceneChanged(.active)
    for _ in 0..<50 where loads < 3 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(loads == 3)
    #expect(checks.prompts.isEmpty)

    // An explicit inbox retry can still open Settings. Only returning from
    // that trip should offer fresh consent, never submit a reading on its own.
    checks.reopen(plan)
    for _ in 0..<50 where checks.prompts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    try #require(checks.prompts == [plan])
    checks.respond(to: plan, confirm: true)
    for _ in 0..<50 where checks.notice == nil { try await Task.sleep(for: .milliseconds(10)) }
    let next = try #require(checks.notice)
    checks.dismissNotice(next.id, openingSettings: true)
    checks.refresh()
    for _ in 0..<50 where loads < 5 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(loads == 5 && checks.prompts.isEmpty)
    checks.sceneChanged(.background)
    checks.sceneChanged(.active)
    for _ in 0..<50 where checks.prompts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(checks.prompts == [plan] && checks.notice == nil)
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

struct PassageAppearanceTests {
  @MainActor @Test func launchScreenUsesTheTicketPalette() throws {
    let launch = try #require(Bundle.main.object(forInfoDictionaryKey: "UILaunchScreen") as? [String: Any])
    #expect(launch["UIColorName"] as? String == "PassageCanvas")
    #expect(launch["UIImageName"] as? String == "PassageMark")
    for scheme in [ColorScheme.light, .dark] {
      let renderer = ImageRenderer(content: PassageLaunch()
        .frame(width: 393, height: 852).environment(\.colorScheme, scheme))
      let image = try #require(renderer.uiImage)
      #expect(image.size == CGSize(width: 393, height: 852))
      #if compiler(>=6.2)
      let data = try #require(image.pngData())
      Attachment.record(data, named: scheme == .light ? "launch-light.png" : "launch-dark.png")
      #endif
    }
  }

  @Test func ticketAndPrimaryActionResolveInBothAppearances() throws {
    let colors: [(String, Int, Int)] = [
      ("AccentColor", 0xA34326, 0xFFAC86), ("PassageOnAccent", 0xFFFFFF, 0x19191A),
      ("PassageTicket", 0xFFFDFA, 0x302E2B), ("PassageCanvas", 0xF7F2E9, 0x201F1C),
      ("PassageInk", 0x2B302E, 0xFFF9F1), ("PassageSecondary", 0x615F59, 0xD0C8BD)
    ]
    for (name, light, dark) in colors {
      let color = try #require(UIColor(named: name))
      for style in [UIUserInterfaceStyle.light, .dark] {
        let resolved = color.resolvedColor(with: .init(userInterfaceStyle: style))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #expect(resolved.getRed(&r, green: &g, blue: &b, alpha: &a))
        let rgb = [r, g, b].reduce(0) { $0 * 256 + Int(($1 * 255).rounded()) }
        #expect(rgb == (style == .light ? light : dark))
        #expect(a == 1)
      }
    }
  }

  @MainActor @Test func secondaryActionsUseTheTicketsAppearance() throws {
    // A dark sheet can be hosted by a light scene and vice versa. Inspect
    // a solid foreground sample, independent of fonts or translated labels.
    for style in [PassageButtonStyle.Kind.quiet, .secondary] {
      for scheme in [ColorScheme.light, .dark] {
        let action = Button {} label: { Rectangle().frame(width: 16, height: 16) }
          .buttonStyle(PassageButtonStyle(style)).frame(width: 100, height: 60)
          .background(Color.passageTicket)
          .environment(\.colorScheme, scheme)
        let image = try #require(ImageRenderer(content: action).cgImage)
        let sample = try #require(image.cropping(to: CGRect(x: 50, y: 30, width: 1, height: 1)))
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { bytes in
          let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                               bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
          context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        let expected: [Int] = scheme == .dark ? [255, 172, 134] : [163, 67, 38]
        let actual = rgba.prefix(3).map(Int.init)
        #expect(zip(actual, expected).allSatisfy { abs($0 - $1) <= 2 },
                "\(style) in \(scheme) produced \(actual), expected \(expected)")
      }
    }
  }

  @Test func displayDateUsesLocaleAndTimePreference() {
    let date = Date(timeIntervalSince1970: 1_748_955_600)
    #expect(formattedDateText(from: date) == date.formatted(date: .abbreviated, time: .shortened))

    let utc = TimeZone(secondsFromGMT: 0)!
    let instant = DateComponents(calendar: .init(identifier: .gregorian), timeZone: utc,
                                 year: 2027, month: 1, day: 9, hour: 16, minute: 30).date!
    func display(_ locale: String) -> String {
      formattedDateText(from: instant, locale: Locale(identifier: locale), timeZone: utc)
    }
    #expect(display("en_US").contains("Jan 9, 2027"))
    #expect(display("en_US").contains("4:30"))
    #expect(display("en_GB").contains("16:30"))
    #expect(display("ja_JP").contains("2027年1月9日"))
    #expect(display("ja_JP").contains("16:30"))
  }
}


struct PlanListCompatibilityTests {
  @Test func viewerFieldsPreserveExistingPlanAndRosterDecoding() throws {
    let json = #"""
      [{
        "id": 7, "host_id": 1, "title": "Meetup", "status": "completed",
        "start_time": "2026-01-02T12:00:00Z", "created_at": "2026-01-01T12:00:00Z",
        "updated_at": null,
        "participants": [{"id": 1, "username": "alex", "display_name": "Alex", "email": ""}],
        "locations": [{"id": 2, "name": "Park", "latitude": 0, "longitude": 0}],
        "penalties": [{"id": 3, "plan_id": 7, "user_id": 1, "content": "Coffee"}],
        "arrival_enabled": false, "viewer_penalty_status": "exempted", "pending_review_ids": [5, 6]
      }]
      """#
    let decoder = SnakeCaseJSONDecoder()
    let responses = try decoder.decode([PlanResponse].self, from: Data(json.utf8))
    let plan = try Plan(from: #require(responses.first))
    #expect(plan.id == 7 && plan.hostId == 1 && plan.status == .completed)
    #expect(plan.title == "Meetup" && plan.location.name == "Park")
    #expect(plan.startTime.timeIntervalSince(plan.createdAt) == 86400)
    #expect(plan.participants.map(\.username) == ["alex"] && plan.participants.first?.email == "")
    #expect(plan.penalties?.first?.content == "Coffee")
    #expect(plan.viewerPenaltyStatus == .exempted && plan.pendingReviewIds == [5, 6])
    #expect(plan.arrivalEnabled == false)
    var older = try #require((JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])?.first)
    for key in ["viewer_penalty_status", "pending_review_ids", "arrival_enabled"] { older[key] = nil }
    let response = try decoder.decode(PlanResponse.self, from: JSONSerialization.data(withJSONObject: older))
    let legacy = try Plan(from: response)
    #expect(legacy.viewerPenaltyStatus == nil && legacy.pendingReviewIds == nil && legacy.arrivalEnabled == nil)
    older["locations"] = []
    let missingPin = try decoder.decode(PlanResponse.self, from: JSONSerialization.data(withJSONObject: older))
    #expect(throws: AuthError.self) { try Plan(from: missingPin) }
  }
}
