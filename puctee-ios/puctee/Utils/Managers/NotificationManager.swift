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
  static let planInvite  = "PLAN_INVITE"
  static let penaltyApprovalRequest = "PENALTY_APPROVAL_REQUEST"
  static let penaltyApprovedOrDeclined = "PENALTY_APPROVED_OR_DECLINED"
}

private enum NotificationPayloadKey {
  static let requestId = "request_id"
}

// MARK: - Notification Manager

final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
  static let shared = NotificationManager()
  private override init() {}
  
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
    
    #if DEBUG
    logPayload(content, place: "didReceive")
    #endif
    
    switch content.categoryIdentifier {
      case ArrivalReminder.category:
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let reminder = ArrivalReminder.decode(response.notification.request) {
          Task { @MainActor in ArrivalCheckCoordinator.shared.tapped(reminder) }
        }
        completionHandler()
      case NotificationCategory.penaltyApprovalRequest:
        if let payload = extractPenaltyApprovalPayload(from: content) {
          Task { @MainActor in
            DeepLinkHandler.shared.handlePenaltyApprovalRequest(requestId: payload)
          }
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
    
    #if DEBUG
    logPayload(content, place: "willPresent")
    #endif
    
    switch content.categoryIdentifier {
      case ArrivalReminder.category:
        completionHandler([.banner, .list, .sound])
      case NotificationCategory.penaltyApprovalRequest:
        if let payload = extractPenaltyApprovalPayload(from: content) {
          Task { @MainActor in
            DeepLinkHandler.shared.handlePenaltyApprovalRequest(requestId: payload)
          }
        }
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
    
    let invite = UNNotificationCategory(
      identifier: NotificationCategory.planInvite,
      actions: [], // 例: 承認/拒否アクションを今後追加する余地
      intentIdentifiers: [],
      options: []
    )
    
    let penaltyApprovalRequest = UNNotificationCategory(
      identifier: NotificationCategory.penaltyApprovalRequest,
      actions: [],
      intentIdentifiers: [],
      options: [.customDismissAction]
    )
    
    return [arrival, invite, penaltyApprovalRequest]
  }
  
  private func extractPenaltyApprovalPayload(from content: UNNotificationContent)
  -> Int? {
    let info = content.userInfo
    
    let requestId: Int? = {
      if let n = info[NotificationPayloadKey.requestId] as? Int { return n }
      if let s = info[NotificationPayloadKey.requestId] as? String { return Int(s) }
      return nil
    }()
    
    guard let rid = requestId else { return nil }
    return rid
  }
  
  // NotificationManager.swift （末尾あたりに追加）
#if DEBUG
  private func prettyJSONString(_ dict: [AnyHashable: Any]) -> String {
    guard JSONSerialization.isValidJSONObject(dict) else {
      return String(describing: dict)
    }
    do {
      let data = try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
      return String(data: data, encoding: .utf8) ?? String(describing: dict)
    } catch {
      return String(describing: dict)
    }
  }
  
  nonisolated private func logPayload(_ content: UNNotificationContent, place: String) {
    let info = content.userInfo
    print("🔔 [APNs payload @ \(place)] category=\(content.categoryIdentifier)")
    print(prettyJSONString(info))
  }
#endif
}

extension NotificationManager {
  /// アプリが foreground になった時に、通知センターに残っている通知を回収して
  /// ModalCoordinator のキューに流し込み、重複防止のため通知を消す。
  func recoverDeliveredPushes() {
    let center = UNUserNotificationCenter.current()
    center.getDeliveredNotifications { [weak self] notes in
      guard let self else { return }
      
      // 対象カテゴリだけ抽出し、古い順（date昇順）にする
      let targets = notes
        .filter { note in
          let cat = note.request.content.categoryIdentifier
          return cat == NotificationCategory.penaltyApprovalRequest
        }
        .sorted(by: { $0.date < $1.date })
      
      var consumedIDs: [String] = []
      
      for note in targets {
        let content = note.request.content
        let cat = content.categoryIdentifier
        
        switch cat {
          case NotificationCategory.penaltyApprovalRequest:
            if let requestId = self.extractPenaltyApprovalPayload(from: content) {
              DispatchQueue.main.async {
                ModalCoordinator.shared.enqueue(.penaltyApprovalRequest(requestId: requestId))
              }
              consumedIDs.append(note.request.identifier)
            }
            
          default:
            break
        }
      }
      
      // キュー投入済みの通知を通知センターから除去（重複防止）
      if !consumedIDs.isEmpty {
        center.removeDeliveredNotifications(withIdentifiers: consumedIDs)
      }
    }
  }
}

