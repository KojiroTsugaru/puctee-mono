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

@Observable class PlanManager {
  private let account: AccountManager
  private let wsCoordinator: LocationShareWSCoordinator
  private let load: @MainActor ([Plan.Status]) async throws -> [Plan]

  private(set) var hasSnapshot = false
  private(set) var loadFailed = false
  private(set) var loading = false
  private(set) var scheduleTime = Date()
  private var generation = UUID()
  private var request = UUID()

  var myPlans: [Plan] = [] {
    didSet {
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

  @MainActor func reset() {
    generation = UUID()
    request = UUID()
    myPlans = []
    hasSnapshot = false
    loading = false
    loadFailed = false
  }

  @MainActor func refreshAtBoundary(_ date: Date) async {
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

  func getWebsocket(planId: Int) -> LocationShareWSManager? {
    wsCoordinator.getWebsocket(planId: planId)
  }
  
  /// create
  @MainActor func createPlan(
    requestId: UUID,
    title: String,
    penaltyContent: String?,
    start_time: Date,
    locationName: String,
    coordinates: CLLocationCoordinate2D
  ) async throws {
    let location = LocationCreate(name: locationName,
                                  latitude: coordinates.latitude,
                                  longitude: coordinates.longitude)
    var penalty: PenaltyCreate? {
      guard let content = penaltyContent else { return nil }
      return PenaltyCreate(content: content)
    }
    
    let request = CreatePlanRequest(
      request_id: requestId,
      title: title,
      penalty: penalty,
      start_time: start_time,
      location: location)
    let session = generation
    guard let owner = account.currentUser?.id else { throw AuthError.invalidResponse }
    let plan = try await PlanService.shared.createPlan(planRequest: request)
    
    guard owner == account.currentUser?.id, generation == session else { throw AuthError.invalidResponse }
    invalidateFetch()
    if !myPlans.contains(plan) { myPlans.append(plan) }
    if !hasSnapshot { Task { await fetchPlans() } }
    ArrivalCheckCoordinator.shared.planChanged(plan, account: owner)
  }
  
  /// Publish all pages atomically. Preserve a valid schedule on refresh failure.
  @MainActor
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
      ArrivalCheckCoordinator.shared.refresh()
    } catch {
      guard request == token, owner == account.currentUser?.id, !Task.isCancelled else { return }
      loadFailed = true
    }
  }

  @MainActor private func invalidateFetch() {
    request = UUID()
    loading = false
  }

  @MainActor func fetchPlan(id: Int) async throws -> Plan {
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
      ArrivalCheckCoordinator.shared.refresh()
      return plan
    } catch AuthError.serverError(let code) where [403, 404].contains(code) {
      if session == generation, owner == account.currentUser?.id, !Task.isCancelled {
        forget(id, owner: owner)
      }
      throw AuthError.serverError(code)
    }
  }

  /// update
  @MainActor func updatePlan(
    id: Int,
    title: String,
    status: Plan.Status?,
    penaltyContent: String?,
    startTime: Date,
    locationName: String,
    coordinates: CLLocationCoordinate2D
  ) async throws {
    
    let isoFormatter = ISO8601DateFormatter()
    let updateRequest = PlanUpdateRequest(
      title: title,
      status: status,
      start_time: isoFormatter.string(from: startTime),
      penalty: penaltyContent.map { PenaltyCreate(content: $0) },
      location: LocationCreate(
        name: locationName,
        latitude: coordinates.latitude,
        longitude: coordinates.longitude
      )
    )
    
    let session = generation
    guard let owner = account.currentUser?.id else { throw AuthError.invalidResponse }
    let updatedPlan = try await PlanService.shared.updatePlan(id: id, updateRequest: updateRequest)
    
    guard owner == account.currentUser?.id, generation == session else { throw AuthError.invalidResponse }
    invalidateFetch()
    if let idx = myPlans.firstIndex(where: { $0.id == updatedPlan.id }) {
      myPlans[idx] = updatedPlan
    }
    ArrivalCheckCoordinator.shared.planChanged(updatedPlan, account: owner)
  }
  
  @MainActor func deletePlan(id: Int) async throws {
    try await depart(id: id) { try await PlanService.shared.deletePlan(id: id) }
  }

  @MainActor func leavePlan(id: Int) async throws {
    try await depart(id: id) { try await Invitation.send("\(id)/leave", method: "DELETE") }
  }

  @MainActor private func depart(id: Int, send: () async throws -> Void) async throws {
    guard let owner = account.currentUser?.id else { throw AuthError.invalidResponse }
    let session = generation
    try await send()
    guard generation == session, owner == account.currentUser?.id else { throw CancellationError() }
    forget(id, owner: owner)
  }

  @MainActor private func forget(_ id: Int, owner: Int) {
    invalidateFetch()
    myPlans.removeAll { $0.id == id }
    ArrivalCheckCoordinator.shared.deleted(id, account: owner)
  }

  func fetchCurrentUserPenaltyStatus(planId: Int) async -> Penalty.Status? {
    do {
      return try await PlanService.shared.fetchCurrentUserPenaltyStatus(planId: planId)
    } catch {
      print("error fetching current user's penalty status: \(error)")
      return nil
    }
  }
  
  func fetchAllPenaltyApprovalRequests(planId: Int) async -> [PenaltyApprovalRequestResponse] {
    do {
      return try await PlanService.shared.fetchAllPenaltyApprovalRequest(planId: planId)
    } catch {
      print("error fetching all penalty approval requests: \(error)")
      return []
    }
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

private struct PlanManagerKey: EnvironmentKey {
  static let defaultValue: PlanManager = PlanManager(accountManager: AccountManager())
}
