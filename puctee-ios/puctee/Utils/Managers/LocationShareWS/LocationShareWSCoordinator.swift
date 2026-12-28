import Foundation
import Observation

/// Only a current participant's plan snapshot may open a live window.
/// One wake-up for the next opening or cutoff replaces periodic polling.
@MainActor @Observable
final class LocationShareWSCoordinator {
  private let account: AccountManager
  private let now: () -> Date
  private var owner: Int?
  private var plans: [Int: Plan] = [:]
  private var managers: [Int: LocationShareWSManager] = [:]
  private var background = false
  private(set) var nextBoundary: Date?
  @ObservationIgnored private var timer: Task<Void, Never>?

  init(accountManager: AccountManager, now: @escaping () -> Date = Date.init) {
    account = accountManager
    self.now = now
  }

  isolated deinit {
    timer?.cancel()
    for manager in managers.values { manager.disconnect() }
  }

  func updatePlans(_ snapshot: [Plan]) {
    owner = account.currentUser?.id
    plans = Dictionary(snapshot.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    reconcile()
  }

  /// A member detail refresh can learn about a join or reschedule before the list.
  func updatePlan(_ plan: Plan) {
    guard let viewer = account.currentUser?.id, plan.participants.contains(where: { $0.id == viewer }) else { return }
    if viewer != owner { plans.removeAll() }
    owner = viewer
    plans[plan.id] = plan
    reconcile()
  }

  func getWebsocket(planId: Int) -> LocationShareWSManager? {
    guard let manager = managers[planId], manager.available else { return nil }
    return manager
  }

  func blockChanged(peer: Int, blocked: Bool) {
    for manager in managers.values { manager.blockChanged(peer: peer, blocked: blocked) }
  }

  func backgroundChanged(_ inBackground: Bool) {
    background = inBackground
    reconcile()
  }

  func reconcile() {
    timer?.cancel()
    timer = nil
    let instant = now()
    var next: Date?
    var eligible: [Int: Plan] = [:]
    if let owner, owner == account.currentUser?.id {
      for plan in plans.values where plan.status == .upcoming && plan.startTime > instant {
        let members = Set(plan.participants.map(\.id))
        guard members.contains(owner), members.count > 1 else { continue }
        let opening = plan.startTime - 900
        let boundary = instant < opening ? opening : plan.startTime
        next = min(next ?? boundary, boundary)
        if instant >= opening { eligible[plan.id] = plan }
      }
    }
    for (id, manager) in managers where manager.userId != owner ||
      manager.start != eligible[id]?.startTime || manager.connection == .closed {
      managers[id] = nil
      manager.disconnect()
    }
    if let owner {
      for (id, plan) in eligible {
        if let manager = managers[id] {
          manager.updateMembers(plan.participants)
          manager.backgroundChanged(background)
        } else {
          let manager = LocationShareWSManager(plan: plan, userId: owner, account: account, now: now)
          managers[id] = manager
          manager.backgroundChanged(background)
          manager.connect()
        }
      }
    }
    nextBoundary = next
    if let next {
      timer = Task { [weak self] in
        do {
          try await Task.sleep(for: .seconds(min(86_400, max(0, next.timeIntervalSince(instant)))))
          try Task.checkCancellation()
          self?.reconcile()
        } catch { return }
      }
    }
  }
}
