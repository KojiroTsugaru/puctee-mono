import SwiftUI

struct InboxActions {
  struct Review: Identifiable {
    let id: Int
    let title: String
  }

  private(set) var arrivals: [ArrivalReminder] = []
  private(set) var previews: [PreviewDetails] = []
  private(set) var reviews: [Review] = []
  var count: Int { arrivals.count + previews.count + reviews.count }

  init(viewer: Int?, plans: [Plan], arrivals: [ArrivalReminder], previews: [PreviewDetails], now: Date) {
    guard let viewer else { return }
    var arrivalIDs = Set<Int>()
    var previewIDs = Set<Int>()
    var requestIDs = Set<Int>()
    self.arrivals = arrivals.filter {
      $0.userId == viewer && $0.contains(now) && arrivalIDs.insert($0.planId).inserted
    }.sorted { ($0.startTime, $0.planId) < ($1.startTime, $1.planId) }
    self.previews = previews.filter { $0.startTime > now && previewIDs.insert($0.id).inserted }
    for plan in plans where (plan.status == .ongoing || plan.status == .completed)
        && plan.participants.contains(where: { $0.id == viewer }) {
      for id in plan.pendingReviewIds ?? [] where id > 0 && requestIDs.insert(id).inserted {
        reviews.append(Review(id: id, title: plan.title))
      }
    }
  }
}

/// Home, Profile and Notifications observe the same session-owned data.
/// Pending actions do not become permanent message records.
@MainActor struct InboxSummary: DynamicProperty {
  @Environment(\.accountManager) private var account
  @Environment(\.planManager) private var plans
  @Environment(\.friendManager) private var friends
  @ObservedObject private var arrivals = ArrivalCheckCoordinator.shared
  @ObservedObject private var invitation = Invitation.shared

  var actions: InboxActions {
    InboxActions(viewer: account.currentUser?.id, plans: plans.loadFailed ? [] : plans.myPlans,
                 arrivals: arrivals.available.filter { arrivals.checking[$0.planId] == nil },
                 previews: invitation.previews, now: .now)
  }

  var pending: Int { friends.received.rows.count + actions.count }
  var unread: Int { NotificationManager.shared.messages.unread }
  var value: LocalizedStringKey { "\(pending) pending, \(unread) unread" }
  var badge: LocalizedStringKey? {
    if pending == 0 && unread == 0 { return nil }
    if unread == 0 { return "\(pending) pending" }
    if pending == 0 { return "\(unread) unread" }
    return value
  }
}
