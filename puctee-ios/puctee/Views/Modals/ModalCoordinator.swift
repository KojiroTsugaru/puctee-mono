import Combine
import Foundation

final class ModalCoordinator: ObservableObject {
  static let shared = ModalCoordinator()

  @Published private(set) var current: ModalRoute?
  private var queue: [ModalRoute] = []
  private let deepLink: DeepLinkHandler
  private var subscription: AnyCancellable?

  init(deepLink: DeepLinkHandler = .shared) {
    self.deepLink = deepLink
    subscription = deepLink.$pendingPenaltyRequestId
      .compactMap { $0 }
      // The producer is on the main actor. Deliver each ID before a second
      // push can replace the latest published value.
      .sink { [weak self] id in
        self?.enqueue(.penaltyApprovalRequest(requestId: id))
      }
  }

  func clearSession() {
    queue.removeAll()
    current = nil
    deepLink.consume()
  }

  func clearArrivals(planId: Int? = nil) {
    func matches(_ route: ModalRoute) -> Bool {
      guard case .arrival(let reminder, _) = route else { return false }
      return planId == nil || reminder.planId == planId
    }
    queue.removeAll(where: matches)
    if let current, matches(current) { dismissCurrent() }
  }

  func containsArrival(_ reminder: ArrivalReminder) -> Bool {
    func related(_ route: ModalRoute) -> Bool {
      guard case let .arrival(shown, _) = route else { return false }
      return shown.planId == reminder.planId && shown.userId == reminder.userId
    }
    return current.map(related) == true || queue.contains(where: related)
  }

  /// A second review also stays ahead of interrupted result pages.
  @discardableResult
  func enqueue(_ route: ModalRoute) -> Bool {
    guard current?.id != route.id, !queue.contains(where: { $0.id == route.id }) else { return false }
    if let visible = current {
      if route.priority > visible.priority {
        queue.insert(visible, at: 0)
        current = route
      } else {
        let slot = queue.firstIndex { $0.priority < route.priority } ?? queue.endIndex
        queue.insert(route, at: slot)
      }
    } else {
      current = route
    }
    return true
  }

  @MainActor func dismissReview(_ requestId: Int, plans: PlanManager) async {
    guard current == .penaltyApprovalRequest(requestId: requestId) else { return }
    dismissCurrent()
    // The request may have been decided elsewhere while a push was open.
    // Reconcile the badge even if Notifications has never been on screen.
    await plans.refreshProof()
  }

  func dismissCurrent() {
    if case let .penaltyApprovalRequest(id) = current, deepLink.pendingPenaltyRequestId == id {
      deepLink.consume()
    }
    current = queue.isEmpty ? nil : queue.removeFirst()
  }
}
