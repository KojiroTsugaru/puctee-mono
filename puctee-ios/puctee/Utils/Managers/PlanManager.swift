//
//  PlanManager.swift
//  puctee
//
//  Created by kj on 5/10/25.
//

import Foundation
import Observation
import SwiftUI
import CoreLocation

/// A plan belongs to exactly one visible group. List order from the API,
/// including the order of page boundaries, has no presentation meaning.
struct PlanSchedule {
  let future: [Plan]
  let inProgress: [Plan]
  let past: [Plan]
  var pending: [Plan] { past.filter(\.hasPendingActions) }
  var history: [Plan] { past.filter { !$0.hasPendingActions } }
  let nextBoundary: Date?

  init(_ plans: [Plan], at now: Date, reminders: Set<Int>) {
    let active = plans.filter(\.canRoute).sorted {
      ($0.startTime, $0.id) < ($1.startTime, $1.id)
    }
    future = active.filter { $0.startTime > now }
    inProgress = active.filter {
      $0.startTime <= now && ($0.arrivalEnabled ?? ($0.status == .ongoing || reminders.contains($0.id)))
    }
    past = plans.filter { !$0.canRoute }.sorted {
      if $0.startTime == $1.startTime { return $0.id < $1.id }
      return $0.startTime > $1.startTime
    }
    let deadlines = inProgress.map { $0.startTime.addingTimeInterval(ArrivalReminder.window) }
    // Give the worker time to settle a missed arrival. Bound automatic
    // retries for older servers and stale historical rows.
    let retry = deadlines.contains { $0 <= now && now.timeIntervalSince($0) < 300 }
      ? now.addingTimeInterval(30) : nil
    nextBoundary = [future.first?.startTime, deadlines.first { $0 > now }, retry].compactMap { $0 }.min()
  }
}

@MainActor @Observable class PlanManager {
  private let account: AccountManager
  private let wsCoordinator: LocationShareWSCoordinator
  private let load: @MainActor ([Plan.Status]) async throws -> [Plan]

  private(set) var hasSnapshot = false
  private(set) var loadFailed = false
  private(set) var loading = false
  private(set) var scheduleTime = Date()
  private var snapshotOwner: Int?
  private var generation = UUID()
  private var request = UUID()

  var myPlans: [Plan] = [] {
    didSet {
      snapshotOwner = account.currentUser?.id
      scheduleTime = .now
      wsCoordinator.updatePlans(myPlans)
    }
  }

  init(accountManager: AccountManager,
       load: @escaping @MainActor ([Plan.Status]) async throws -> [Plan] = {
         try await PlanService.shared.fetchPlans(by: $0)
       }) {
    self.account = accountManager
    self.wsCoordinator = LocationShareWSCoordinator(accountManager: accountManager)
    self.load = load
  }

  func schedule(at date: Date, reminders: Set<Int> = []) -> PlanSchedule {
    PlanSchedule(myPlans, at: date, reminders: reminders)
  }

  /// Derive rows from the current membership snapshot. A proof obligation
  /// does not prevent reuse of a completed meeting point.
  func pastLocations(at now: Date = .now) -> [Plan] {
    guard let viewer = account.currentUser?.id, viewer == snapshotOwner else { return [] }
    var seen = Set<String>()
    return myPlans.filter { plan in
      plan.status == .completed && plan.startTime < now && plan.location.isUsable &&
        plan.participants.contains { $0.id == viewer }
    }.sorted { a, b in
      a.startTime == b.startTime ? a.id < b.id : a.startTime > b.startTime
    }.filter { seen.insert($0.location.pinKey).inserted }
  }

  func reset() {
    generation = UUID()
    request = UUID()
    myPlans = []
    hasSnapshot = false
    loading = false
    loadFailed = false
  }

  func refreshAtBoundary(_ date: Date) async {
    // Cap the sleep so distant starts cannot overflow the system duration.
    do {
      while date > Date() {
        try await Task.sleep(for: .seconds(max(0, min(date.timeIntervalSinceNow, 86400))))
      }
      try Task.checkCancellation()
    } catch { return }
    scheduleTime = .now
    // The view's boundary task ends when scheduleTime changes.
    Task { await fetchPlans() }
  }

  func liveSceneChanged(_ phase: ScenePhase) {
    if phase != .inactive { wsCoordinator.backgroundChanged(phase == .background) }
  }

  func getWebsocket(planId: Int) -> LocationShareWSManager? {
    wsCoordinator.getWebsocket(planId: planId)
  }
  
  func save(_ submission: PlanSubmission) async throws -> Plan {
    let session = generation
    guard let owner = account.currentUser?.id else { throw AuthError.invalidResponse }
    var plan: Plan
    if let id = submission.planID {
      plan = try await PlanService.shared.updatePlan(id: id, updateRequest: submission.update)
      guard plan.id == id else { throw AuthError.invalidResponse }
    } else {
      plan = try await PlanService.shared.createPlan(planRequest: submission.create)
    }
    guard owner == account.currentUser?.id, generation == session else { throw CancellationError() }
    invalidateFetch()
    if let index = myPlans.firstIndex(where: { $0.id == plan.id }) {
      plan.arrivalEnabled = myPlans[index].arrivalEnabled
      myPlans[index] = plan
    } else {
      myPlans.append(plan)
    }
    ArrivalCheckCoordinator.shared.planChanged(plan, account: owner)
    if !hasSnapshot { Task { await fetchPlans() } }
    return plan
  }

  /// Publish all pages atomically. Preserve a valid schedule on refresh failure.
  func fetchPlans() async {
    guard let owner = account.currentUser?.id else { return }
    let token = UUID()
    request = token
    loading = true
    loadFailed = false
    scheduleTime = .now
    defer { if request == token { loading = false } }
    do {
      let plans = try await load([.upcoming, .ongoing, .completed, .cancelled])
      guard request == token, owner == account.currentUser?.id, !Task.isCancelled else { return }
      myPlans = plans
      hasSnapshot = true
      PlanActivityCoordinator.shared.reconcile(plans, recipient: owner)
      ArrivalCheckCoordinator.shared.refresh()
    } catch {
      guard request == token, owner == account.currentUser?.id, !Task.isCancelled else { return }
      loadFailed = true
    }
  }

  private func invalidateFetch() {
    request = UUID()
    loading = false
  }

  func fetchPlan(id: Int) async throws -> Plan {
    guard let owner = account.currentUser?.id else { throw AuthError.invalidResponse }
    let session = generation
    do {
      let plan = try await PlanService.shared.fetchPlan(id: id)
      guard owner == account.currentUser?.id, session == generation, !Task.isCancelled else {
        throw CancellationError()
      }
      guard plan.id == id, plan.access(for: owner, at: .now) != .unavailable else {
        throw AuthError.serverError(404)
      }
      wsCoordinator.updatePlan(plan)
      ArrivalCheckCoordinator.shared.refresh()
      return plan
    } catch AuthError.serverError(let code) where [403, 404].contains(code) {
      if session == generation, owner == account.currentUser?.id, !Task.isCancelled {
        forget(id, owner: owner)
      }
      throw AuthError.serverError(code)
    }
  }

  func deletePlan(id: Int) async throws {
    try await depart(id: id) { try await PlanService.shared.deletePlan(id: id) }
  }

  func leavePlan(id: Int) async throws {
    try await depart(id: id) { try await Invitation.send("\(id)/leave", method: "DELETE") }
  }

  private func depart(id: Int, send: () async throws -> Void) async throws {
    guard let owner = account.currentUser?.id else { throw AuthError.invalidResponse }
    let session = generation
    try await send()
    guard generation == session, owner == account.currentUser?.id else { throw CancellationError() }
    forget(id, owner: owner)
  }

  private func forget(_ id: Int, owner: Int) {
    invalidateFetch()
    myPlans.removeAll { $0.id == id }
    ArrivalCheckCoordinator.shared.deleted(id, account: owner)
  }

  func fetchProof(planId: Int) async throws -> (Penalty.Status, [PenaltyApprovalRequestResponse]) {
    guard let owner = account.currentUser?.id else { throw AuthError.invalidResponse }
    let session = generation
    async let status = PlanService.shared.fetchCurrentUserPenaltyStatus(planId: planId)
    async let requests = PlanService.shared.fetchAllPenaltyApprovalRequests(planId: planId)
    let (record, rows) = try await (status, requests)
    guard owner == account.currentUser?.id, generation == session, !Task.isCancelled else {
      throw CancellationError()
    }
    guard record.userId == owner, record.planId == planId, rows.allSatisfy({ $0.planId == planId }) else {
      throw AuthError.invalidResponse
    }
    return (record.penaltyStatus, rows)
  }

  private(set) var proofRevision = UUID()

  /// Reflect the acknowledged mutation even if the next list read fails.
  func proofChanged(_ proof: PenaltyApprovalRequestResponse, viewer: Int) async {
    guard viewer == account.currentUser?.id else { return }
    if let i = myPlans.firstIndex(where: { $0.id == proof.planId }) {
      if proof.penaltyUserId == viewer {
        switch proof.status {
        case .pending: myPlans[i].viewerPenaltyStatus = .pendingApproval
        case .approved: myPlans[i].viewerPenaltyStatus = .completed
        case .declined: myPlans[i].viewerPenaltyStatus = .required
        }
      }
      if proof.status != .pending { myPlans[i].pendingReviewIds?.removeAll { $0 == proof.id } }
    }
    await refreshProof()
  }

  func blockChanged(peer: Int, blocked: Bool) async {
    wsCoordinator.blockChanged(peer: peer, blocked: blocked)
    if blocked {
      // The summary does not identify each proof author. Withhold actions
      // for shared plans until the server returns the remaining eligible IDs.
      for index in myPlans.indices where myPlans[index].participants.contains(where: { $0.id == peer }) {
        myPlans[index].pendingReviewIds = []
      }
    }
    await refreshProof()
  }

  func refreshProof() async {
    proofRevision = UUID()
    await fetchPlans()
  }
}


// MARK: Environment Key
extension EnvironmentValues {
  var planManager: PlanManager {
    get {
      self[PlanManagerKey.self]
    } set {
      self[PlanManagerKey.self] = newValue
    }
  }
}

@MainActor private struct PlanManagerKey: @preconcurrency EnvironmentKey {
  static let defaultValue: PlanManager = PlanManager(accountManager: AccountManager())
}
