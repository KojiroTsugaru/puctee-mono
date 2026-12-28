//
//  NotificationManager.swift
//  puctee
//
//  Created by kj on 8/16/25.
//

import UserNotifications
import UIKit

// MARK: - Categories / Keys

enum NotificationCategory {
  static let penaltyApprovalRequest = "PENALTY_APPROVAL_REQUEST"
  static let penaltyApprovedOrDeclined = "PENALTY_APPROVED_OR_DECLINED"
}

private enum NotificationPayloadKey {
  static let requestId = "request_id"
}

// MARK: - Notification Manager

final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
  static let shared = NotificationManager()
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
  
  // Public: call once on app launch
  @MainActor
  func configure() {
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    center.setNotificationCategories(makeCategories())
    center.requestAuthorization(options: [.alert, .badge, .sound]) { granted, err in
      if let err { print("‼️ Notification auth error:", err) }
      print("🔔 Notification permission:", granted)
    }
    UIApplication.shared.registerForRemoteNotifications()
  }
  
  @MainActor
  func registerForAPNs() {
    UIApplication.shared.registerForRemoteNotifications()
  }
  
  // MARK: UNUserNotificationCenterDelegate
  
  /// Notification tapped / action selected (app in background or terminated)
  func userNotificationCenter(_ center: UNUserNotificationCenter,
                              didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    let content = response.notification.request.content
    
    
    switch content.categoryIdentifier {
      case ArrivalReminder.category:
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let reminder = ArrivalReminder.decode(response.notification.request) {
          Task { @MainActor in ArrivalCheckCoordinator.shared.tapped(reminder) }
        }
        completionHandler()
      case NotificationCategory.penaltyApprovalRequest:
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
          handleReview(content, tapped: true)
        }
        completionHandler()
      default:
        completionHandler()
    }
  }
  
  /// App is foreground when a notification arrives
  func userNotificationCenter(_ center: UNUserNotificationCenter,
                              willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    let content = notification.request.content
    
    
    switch content.categoryIdentifier {
      case ArrivalReminder.category:
        Task { @MainActor in ArrivalCheckCoordinator.shared.refresh() }
        completionHandler([])
      case NotificationCategory.penaltyApprovalRequest:
        handleReview(content)
        completionHandler([.banner, .sound, .badge])
      default:
        completionHandler([.banner, .sound, .badge])
    }
  }
  
  // MARK: AppDelegate
  
  /// AppDelegate call
  func didRegister(deviceToken: Data) {
    let token = deviceToken.map { String(format: "%02.2hhx", $0) }.joined()
    Task { await updatePushToken(token) }
  }
  
  /// AppDelegate call
  func didFailToRegister(error: Error) {
    print("Failed to register for remote notifications: \(error)")
  }
  
  /// Update token
  private func updatePushToken(_ token: String) async {
    do {
      try await UserService.shared.updatePushToken(token: token)
    } catch {
      print("Failed to update token on the server: \(error)")
    }
  }
  
  // MARK: Public (Debug)
  
  /// サーバ経由のデバッグ用テストPush
  func testPushNotification() async throws {
    let url = URL(string: "\(Env.API.baseURL)users/me/test-push")!
    let params: [String: Any] = [
      "title": "Custom Title",
      "body":  "Custom Message"
    ]
    let body = try JSONSerialization.data(withJSONObject: params)
    _ = try await APIClient.shared.request(url: url, method: "POST", body: body)
  }
  
  // MARK: - Helpers
  
  /// Register all categories here
  private func makeCategories() -> Set<UNNotificationCategory> {
    let arrival = UNNotificationCategory(
      identifier: ArrivalReminder.category,
      actions: [],
      intentIdentifiers: [],
      options: []
    )
    
    let penaltyApprovalRequest = UNNotificationCategory(
      identifier: NotificationCategory.penaltyApprovalRequest,
      actions: [],
      intentIdentifiers: [],
      options: [.customDismissAction]
    )
    
    return [arrival, penaltyApprovalRequest]
  }
  
  @MainActor private var account: Int?
  @MainActor private var pending: [(id: Int, recipient: Int, tapped: Bool)] = []
  @MainActor private var handled = Set<Int>()
  @MainActor private var reads: [Int: Task<Void, Never>] = [:]

  @MainActor func accountChanged(_ id: Int?) {
    if account != nil && account != id {
      pending.removeAll()
      handled.removeAll()
      reads.values.forEach { $0.cancel() }
      reads.removeAll()
      UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }
    account = id
    if let id {
      let waiting = pending
      pending.removeAll()
      for review in waiting where review.recipient == id {
        openReview(review.id, recipient: id, tapped: review.tapped)
      }
    }
  }

  private func handleReview(_ content: UNNotificationContent, tapped: Bool = false) {
    guard let request = content.userInfo[NotificationPayloadKey.requestId] as? Int,
          let recipient = content.userInfo["recipient_id"] as? Int else { return }
    Task { @MainActor in self.openReview(request, recipient: recipient, tapped: tapped) }
  }

  @MainActor func openReview(_ id: Int, recipient: Int, tapped: Bool) {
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
    center.getDeliveredNotifications { notes in
      let reviews = notes.filter {
        $0.request.content.categoryIdentifier == NotificationCategory.penaltyApprovalRequest
      }
      for note in reviews { self.handleReview(note.request.content) }
      center.removeDeliveredNotifications(withIdentifiers: reviews.map { $0.request.identifier })
    }
  }
}
