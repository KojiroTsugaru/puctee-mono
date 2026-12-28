import SwiftUI
import Testing
@testable import puctee

@MainActor
struct ArrivalResultTests {
  private let owner = 456
  private let missed = LocationCheckResponse(isArrived: false, distance: nil, prevTrustLevel: 60, newTrustLevel: 52)
  private let success = LocationCheckResponse(isArrived: true, distance: 0.1, prevTrustLevel: 60, newTrustLevel: 68)

  private func reminder(id: Int = 1, offset: TimeInterval = -65) -> ArrivalReminder {
    ArrivalReminder(planId: id, userId: owner, title: "Coffee", startTime: Date().addingTimeInterval(offset))
  }

  private func eventually(_ predicate: () -> Bool) async throws {
    for _ in 0..<100 where !predicate() { try await Task.sleep(for: .milliseconds(10)) }
    try #require(predicate())
  }

  @Test func expiredTapWaitsForAuthenticationAndSettlementWithoutPostingEvenAnInterruptedRequest() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let expired = reminder()
    let history = UnconfirmedArrivals(defaults: defaults, userId: owner)
    history.record(expired)
    var gps = 0, posts = 0, gets = 0, snapshots = 0
    let modal = ModalCoordinator(deepLink: DeepLinkHandler())
    let coordinator = ArrivalCheckCoordinator(loadReminders: {
      snapshots += 1
      return []
    }, locate: { _ in
      gps += 1
      throw CancellationError()
    }, submit: { _, _ in
      posts += 1
      return missed
    }, loadResult: { id in
      #expect(id == expired.planId)
      gets += 1
      return gets == 1 ? nil : missed
    }, modal: modal, defaults: defaults)
    defer { coordinator.accountChanged(nil) }
    let initial = coordinator.resultRevision
    coordinator.tapped(expired)
    coordinator.tapped(expired)
    coordinator.sceneChanged(.active)
    #expect(gets == 0 && modal.current == nil)
    coordinator.accountChanged(owner)
    try await eventually { coordinator.reading?.status == .pending }
    #expect(gets == 1 && gps == 0 && posts == 0)
    #expect(modal.current == nil && coordinator.resultRevision == initial)
    // Resuming the app while the pending page is open is still a read.
    coordinator.sceneChanged(.background)
    coordinator.sceneChanged(.active)
    try await eventually { snapshots == 2 }
    try await Task.sleep(for: .milliseconds(30))
    #expect(coordinator.reading?.status == .pending && posts == 0 && gps == 0)
    coordinator.openResult(expired)
    coordinator.openResult(expired)
    try await eventually { modal.current == .arrival(expired, missed) }
    let loaded = coordinator.resultRevision
    #expect(loaded != initial && history.reminders.isEmpty)
    #expect(gets == 2 && gps == 0 && posts == 0)
    coordinator.openResult(expired)
    #expect(coordinator.reading == nil && loaded == coordinator.resultRevision)
    modal.dismissCurrent()
    coordinator.sceneChanged(.background)
    coordinator.tapped(expired)
    coordinator.sceneChanged(.active)
    try await eventually { modal.current == .arrival(expired, missed) }
    #expect(coordinator.resultRevision != loaded)
    #expect(gets == 3 && gps == 0 && posts == 0 && coordinator.prompts.isEmpty)
    coordinator.accountChanged(owner + 1)
    #expect(!coordinator.presenting && modal.current == nil)
  }

  @Test func movedAndWrongAccountRemindersCannotLoadOldResults() async throws {
    let moved = reminder(offset: 1800)
    var gets = 0
    let coordinator = ArrivalCheckCoordinator(loadReminders: { [moved] }, loadResult: { _ in
      gets += 1
      return missed
    }, modal: ModalCoordinator(deepLink: DeepLinkHandler()))
    defer { coordinator.accountChanged(nil) }
    coordinator.accountChanged(owner)
    coordinator.tapped(reminder())
    coordinator.tapped(ArrivalReminder(planId: 2, userId: owner + 1, title: "Tea", startTime: Date() - 80))
    coordinator.sceneChanged(.active)
    coordinator.openResult(moved)
    try await eventually { coordinator.scheduledPlanIDs == [moved.planId] }
    #expect(!coordinator.presenting && gets == 0)
  }

  @Test func signOutAndDeletionInvalidateSuspendedReadsAndUnavailableIsTerminal() async throws {
    let expired = reminder()
    let modal = ModalCoordinator(deepLink: DeepLinkHandler())
    var reads = 0
    var resumes: CheckedContinuation<LocationCheckResponse?, Never>?
    let coordinator = ArrivalCheckCoordinator(loadReminders: { [] }, loadResult: { _ in
      reads += 1
      if reads == 1 { throw AuthError.serverError(404) }
      return await withCheckedContinuation { resumes = $0 }
    }, modal: modal)
    defer { coordinator.accountChanged(nil) }
    let initial = coordinator.resultRevision
    coordinator.accountChanged(owner)
    coordinator.sceneChanged(.active)
    coordinator.openResult(expired)
    try await eventually { coordinator.reading?.status == .unavailable }
    coordinator.closeResult()
    for logout in [false, true] {
      coordinator.openResult(expired)
      try await eventually { resumes != nil }
      if logout { coordinator.accountChanged(owner + 1) }
      else { coordinator.deleted(expired.planId, account: owner) }
      resumes?.resume(returning: missed)
      resumes = nil
      try await Task.sleep(for: .milliseconds(30))
      #expect(coordinator.resultRevision == initial)
      #expect(!coordinator.presenting && modal.current == nil)
    }
    #expect(reads == 3)
  }

  @Test func declinedAndExpiredPromptsNeverAttemptLocationOrSubmission() async throws {
    let first = reminder(id: 70, offset: -2)
    let other = reminder(id: 71, offset: -59.4)
    var gps = 0, posts = 0
    let coordinator = ArrivalCheckCoordinator(loadReminders: { [first, other] }, locate: { _ in
      gps += 1
      throw CancellationError()
    }, submit: { _, _ in
      posts += 1
      return success
    }, modal: ModalCoordinator(deepLink: DeepLinkHandler()))
    defer { coordinator.accountChanged(nil) }
    coordinator.accountChanged(owner)
    coordinator.sceneChanged(.active)
    coordinator.tapped(first)
    try await eventually { coordinator.prompts.count == 2 }
    coordinator.respond(to: first, confirm: false)
    coordinator.respond(to: first, confirm: true)
    coordinator.tapped(first)
    #expect(coordinator.prompts == [other])
    try await eventually { coordinator.prompts.isEmpty }
    coordinator.respond(to: other, confirm: true)
    #expect(!coordinator.presenting && gps == 0 && posts == 0)
  }

  @Test func confirmedSubmissionInterruptedByBackgroundReplaysWithNoSecondFix() async throws {
    let active = reminder(id: 77, offset: -5)
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let history = UnconfirmedArrivals(defaults: defaults, userId: owner)
    var gps = 0
    var withPoint = [Bool]()
    let modal = ModalCoordinator(deepLink: DeepLinkHandler())
    let coordinator = ArrivalCheckCoordinator(loadReminders: { withPoint.isEmpty ? [active] : [] }, locate: { _ in
      gps += 1
      return LocationCheckRequest(latitude: 0, longitude: 0)
    }, submit: { id, point in
      #expect(id == active.planId)
      withPoint.append(point != nil)
      if point != nil { try await Task.sleep(for: .seconds(10)) }
      return success
    }, modal: modal, defaults: defaults)
    defer { coordinator.accountChanged(nil) }
    coordinator.accountChanged(owner)
    coordinator.sceneChanged(.active)
    try await eventually { coordinator.prompts == [active] }
    #expect(history.reminders.isEmpty)
    coordinator.respond(to: active, confirm: true)
    try await eventually { withPoint.count == 1 }
    coordinator.sceneChanged(.background)
    try await eventually { coordinator.checking.isEmpty }
    #expect(history.reminders == [active] && modal.current == nil)
    coordinator.sceneChanged(.active)
    try await eventually { modal.current == .arrival(active, success) }
    #expect(gps == 1 && withPoint == [true, false])
    #expect(history.reminders.isEmpty)
    history.record(active)
    coordinator.accountChanged(owner + 1)
    #expect(history.reminders.isEmpty && modal.current == nil)
  }

  @Test func aLateAcknowledgementCannotPresentOverTheNextAccount() async throws {
    let active = reminder(id: 192, offset: -1)
    var posts = 0
    var gps = 0
    var response: CheckedContinuation<LocationCheckResponse, Never>?
    let modal = ModalCoordinator(deepLink: DeepLinkHandler())
    let coordinator = ArrivalCheckCoordinator(loadReminders: { [active] }, locate: { _ in
      gps += 1
      return LocationCheckRequest(latitude: 0, longitude: 0)
    }, submit: { _, _ in
      posts += 1
      return await withCheckedContinuation { response = $0 }
    }, modal: modal)
    defer { coordinator.accountChanged(nil) }
    let revision = coordinator.resultRevision
    coordinator.accountChanged(owner)
    coordinator.sceneChanged(.active)
    try await eventually { coordinator.prompts == [active] }
    coordinator.respond(to: active, confirm: true)
    try await eventually { response != nil }
    try recordScreen(GlobalModalHost().environmentObject(coordinator).environmentObject(modal),
                     named: "arrival-progress", scheme: .light)
    coordinator.accountChanged(owner + 1)
    response?.resume(returning: success)
    try await Task.sleep(for: .milliseconds(30))
    #expect(posts == 1 && gps == 1 && modal.current == nil)
    #expect(!coordinator.presenting && coordinator.resultRevision == revision)
  }

  @Test func reviewsPreemptResultsWithoutDuplicateRefreshOrDroppingOtherResults() {
    let modal = ModalCoordinator(deepLink: DeepLinkHandler())
    let first = reminder(), second = reminder(id: 2)
    #expect(modal.enqueue(.arrival(first, success)))
    #expect(modal.enqueue(.arrival(second, missed)))
    #expect(modal.enqueue(.penaltyApprovalRequest(requestId: 9)))
    #expect(!modal.enqueue(.arrival(first, success)))
    #expect(modal.enqueue(.penaltyApprovalRequest(requestId: 10)))
    #expect(modal.current == .penaltyApprovalRequest(requestId: 9))
    modal.dismissCurrent()
    #expect(modal.current == .penaltyApprovalRequest(requestId: 10))
    modal.dismissCurrent()
    #expect(modal.current == .arrival(first, success))
    modal.clearArrivals(planId: first.planId)
    #expect(modal.current == .arrival(second, missed))
    modal.clearSession()
    #expect(modal.current == nil)
  }

  @Test func recordedDistancesAndRetryFitBothAppearances() async throws {
    let active = reminder(offset: -5)
    let late = LocationCheckResponse(isArrived: false, distance: 0.35, prevTrustLevel: 74, newTrustLevel: 68)
    try recordScreen(ArrivalPagerView(reminder: active, result: success, onDone: {}),
                     named: "arrival-on-time", scheme: .light)
    try recordScreen(ArrivalPagerView(reminder: active, result: late, onDone: {})
      .environment(\.locale, Locale(identifier: "ja")).environment(\.dynamicTypeSize, .xxxLarge),
                     named: "arrival-away-ja", scheme: .dark)
    let coordinator = ArrivalCheckCoordinator(loadReminders: { [active] }, locate: { _ in
      throw CheckInLocation.Failure.inaccurate(175)
    }, modal: ModalCoordinator(deepLink: DeepLinkHandler()))
    defer { coordinator.accountChanged(nil) }
    coordinator.accountChanged(owner)
    coordinator.sceneChanged(.active)
    try await eventually { coordinator.prompts == [active] }
    coordinator.respond(to: active, confirm: true)
    try await eventually { coordinator.retryReasons[active.planId] != nil }
    #expect(coordinator.retryReasons[active.planId]?.contains("175") == true)
    try recordScreen(ArrivalPrompt(reminder: active).environmentObject(coordinator),
                     named: "arrival-retry", scheme: .light)
  }
}
