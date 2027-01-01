import UserNotifications
import UIKit

enum NotificationCategory {
  static let penaltyApprovalRequest = "PENALTY_APPROVAL_REQUEST"
  static let planUpdated = "PLAN_UPDATED"
  static let planArrival = "PLAN_ARRIVAL"
  static let friendInvite = "FRIEND_INVITE"
}

@MainActor
final class NotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
  static let shared = NotificationManager()
  let messages = InboxMessages()
  @Published var planDestination: Int?
  private var pendingPlan: (id: Int, recipient: Int)?
  private weak var plans: PlanManager?
  @Published var showInbox = false
  private var pendingFriend: (id: Int, recipient: Int)?
  private weak var friends: FriendManager?
  private let links: DeepLinkHandler
  private let loadReview: (Int) async throws -> PenaltyApprovalRequestResponse

  init(links: DeepLinkHandler = .shared,
       loadReview: @escaping (Int) async throws -> PenaltyApprovalRequestResponse = {
         try await PlanService.shared.fetchPenaltyApprovalRequest(requestId: $0)
       }) {
    self.links = links
    self.loadReview = loadReview
    super.init()
  }

  func configure() {
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    let categories = [ArrivalReminder.category, NotificationCategory.penaltyApprovalRequest,
                      NotificationCategory.friendInvite, NotificationCategory.planUpdated,
                      NotificationCategory.planArrival]
    center.setNotificationCategories(Set(categories.map {
      UNNotificationCategory(identifier: $0, actions: [], intentIdentifiers: [], options: [])
    }))
    center.requestAuthorization(options: [.alert, .badge, .sound]) { _, _ in }
  }

  func registerForAPNs() {
    UIApplication.shared.registerForRemoteNotifications()
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                         didReceive response: UNNotificationResponse,
                                         withCompletionHandler completionHandler: @escaping () -> Void) {
    Task { @MainActor in
      defer { completionHandler() }
      guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
      let request = response.notification.request
      if request.content.categoryIdentifier == ArrivalReminder.category {
        if let reminder = ArrivalReminder.decode(request) { ArrivalCheckCoordinator.shared.tapped(reminder) }
      } else {
        handleRemote(request.content, tapped: true)
      }
    }
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                         willPresent notification: UNNotification,
                                         withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    Task { @MainActor in
      let content = notification.request.content
      if content.categoryIdentifier == ArrivalReminder.category {
        ArrivalCheckCoordinator.shared.refresh()
        completionHandler([])
      } else {
        let matches = handleRemote(content, tapped: false)
        completionHandler(matches ? [.banner, .sound] : [])
      }
    }
  }

  private var installationKey: String { Env.name + ".reminderInstallation" }
  private var ownerKey: String { Env.name + ".reminderOwner" }

  func registeredInstallation(for owner: Int) -> String? {
    guard UserDefaults.standard.integer(forKey: ownerKey) == owner else { return nil }
    return UserDefaults.standard.string(forKey: installationKey)
  }

  func didRegister(deviceToken: Data) {
    guard let owner = account else { return }
    let token = deviceToken.map { String(format: "%02.2hhx", $0) }.joined()
    Task {
      guard account == owner else { return }
      // Push access is optional. The inbox works with notifications denied.
      let defaults = UserDefaults.standard
      let installation = defaults.string(forKey: installationKey) ?? UUID().uuidString
      defaults.set(installation, forKey: installationKey)
      do {
        try await UserService.shared.updatePushToken(token: token, installation: installation)
        guard account == owner else { return }
        defaults.set(owner, forKey: ownerKey)
        PlanActivityCoordinator.shared.refresh()
        ArrivalCheckCoordinator.shared.refresh()
      } catch {
        // Keep local reminders even when registration is unavailable.
      }
    }
  }

  func openActivity(_ url: URL) -> Bool {
    guard url.scheme == "puctee", url.host == "upcoming", url.pathComponents.count == 3,
          let recipient = Int(url.pathComponents[1]), recipient > 0,
          let id = Int(url.pathComponents[2]), id > 0 else { return false }
    if account == nil { pendingPlan = (id, recipient) }
    else if account == recipient {
      planDestination = id
      ArrivalCheckCoordinator.shared.openFromActivity(planID: id)
    }
    return true
  }

  private var account: Int?
  private var pending: [(id: Int, recipient: Int, tapped: Bool)] = []
  private var handled = Set<Int>()
  private var reads: [Int: Task<Void, Never>] = [:]

  func accountChanged(_ id: Int?, friends: FriendManager? = nil, plans: PlanManager? = nil) {
    self.plans = plans
    self.friends = friends
    messages.changeAccount(id)
    if account != nil && account != id {
      planDestination = nil
      pendingPlan = nil
      UserDefaults.standard.removeObject(forKey: ownerKey)
      showInbox = false
      pendingFriend = nil
      pending.removeAll()
      handled.removeAll()
      reads.values.forEach { $0.cancel() }
      reads.removeAll()
      UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }
    account = id
    if let id {
      if let plan = pendingPlan {
        pendingPlan = nil
        if plan.recipient == id { planDestination = plan.id }
      }
      if let friend = pendingFriend {
        pendingFriend = nil
        if friend.recipient == id { receiveFriendRequest(friend.id, recipient: id, tapped: true) }
      }
      let waiting = pending
      pending.removeAll()
      for review in waiting where review.recipient == id {
        openReview(review.id, recipient: id, tapped: review.tapped)
      }
    }
  }

  /// Authorization comes from the refreshed resource. A payload only
  /// identifies which account and resource should be refreshed.
  @discardableResult
  func handleRemote(_ content: UNNotificationContent, tapped: Bool) -> Bool {
    guard let recipient = content.userInfo["recipient_id"] as? Int, recipient > 0,
          account == nil || account == recipient else { return false }
    switch content.categoryIdentifier {
    case NotificationCategory.planUpdated, NotificationCategory.planArrival:
      guard let id = content.userInfo["plan_id"] as? Int, id > 0 else { return false }
      if tapped && content.categoryIdentifier == NotificationCategory.planUpdated {
        if account == nil { pendingPlan = (id, recipient) }
        else { planDestination = id }
      }
      if account == recipient {
        ArrivalCheckCoordinator.shared.refresh()
        Task {
          guard account == recipient else { return }
          await plans?.fetchPlans()
        }
      }
      // Foreground arrival prompts come from the authenticated reminder snapshot.
      return account == recipient && content.categoryIdentifier == NotificationCategory.planUpdated
    case NotificationCategory.penaltyApprovalRequest:
      guard let id = content.userInfo["request_id"] as? Int, id > 0 else { return false }
      openReview(id, recipient: recipient, tapped: tapped)
    case NotificationCategory.friendInvite:
      guard let id = content.userInfo["invite_id"] as? Int, id > 0 else { return false }
      receiveFriendRequest(id, recipient: recipient, tapped: tapped)
    default: return false
    }
    return account == recipient
  }

  func backgroundUpdate(_ info: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
    guard let aps = info["aps"] as? [String: Any],
          aps["category"] as? String == NotificationCategory.planUpdated,
          let recipient = info["recipient_id"] as? Int, recipient > 0,
          let planID = info["plan_id"] as? Int, planID > 0,
          account == nil || account == recipient else { return .noData }
    do {
      try await ArrivalCheckCoordinator.shared.backgroundSync(recipient: recipient)
      if account == recipient { await plans?.fetchPlans() }
      return .newData
    } catch {
      return .failed
    }
  }

  private func receiveFriendRequest(_ id: Int, recipient: Int, tapped: Bool) {
    if tapped { pendingFriend = (id, recipient) }
    guard let friends, account == recipient else { return }
    Task {
      await friends.fetchReceivedInvites()
      // Cold-start and foreground callbacks may await the same read. Each
      // explicit tap should present at most once, even if dismissed quickly.
      guard self.friends === friends, account == recipient, tapped,
            pendingFriend?.recipient == recipient, pendingFriend?.id == id else { return }
      pendingFriend = nil
      guard !friends.received.failed,
            friends.received.rows.contains(where: { $0.id == id && $0.receiverId == recipient }) else { return }
      showInbox = true
    }
  }

  func openReview(_ id: Int, recipient: Int, tapped: Bool) {
    guard id > 0, recipient > 0 else { return }
    guard let account else {
      if let index = pending.firstIndex(where: { $0.id == id && $0.recipient == recipient }) {
        if tapped { pending[index].tapped = true }
      } else {
        pending.append((id, recipient, tapped))
      }
      return
    }
    guard account == recipient else { return }
    let first = handled.insert(id).inserted
    if tapped {
      // Explicit taps may reopen a completed request. The shared review
      // screen always revalidates before showing any proof or actions.
      reads.removeValue(forKey: id)?.cancel()
      links.handlePenaltyApprovalRequest(requestId: id)
    } else if first {
      // Silent recovery should surface outstanding work only.
      reads[id] = Task {
        defer { if !Task.isCancelled { reads[id] = nil } }
        do {
          let request = try await loadReview(id)
          guard !Task.isCancelled, self.account == recipient, request.id == id,
                request.status == .pending, request.penaltyUserId != recipient else { return }
          links.handlePenaltyApprovalRequest(requestId: id)
        } catch {
          if !Task.isCancelled && self.account == recipient { handled.remove(id) }
        }
      }
    }
  }

  func recoverDeliveredPushes() {
    let center = UNUserNotificationCenter.current()
    Task {
      let notes = await center.deliveredNotifications()
      let reviews = notes.filter {
        $0.request.content.categoryIdentifier == NotificationCategory.penaltyApprovalRequest
      }
      for note in reviews { handleRemote(note.request.content, tapped: false) }
      center.removeDeliveredNotifications(withIdentifiers: reviews.map { $0.request.identifier })
    }
  }
}
