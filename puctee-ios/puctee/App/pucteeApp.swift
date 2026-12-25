//
//  pucteeApp.swift
//  puctee
//
//  Created by kj on 5/8/25.
//

import SwiftUI
import UserNotifications

@main
struct pucteeApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
  
  @State private var accountManager = AccountManager()
  @State private var planManager: PlanManager
  @State private var trustStatsManager = TrustStatsManager()
  @State private var friendManager = FriendManager()
  
  init() {
    let defaults = UserDefaults.standard
    if defaults.string(forKey: "lastEnvironment") != Env.name {
      let center = UNUserNotificationCenter.current()
      center.removeAllPendingNotificationRequests()
      center.removeAllDeliveredNotifications()
      URLCache.shared.removeAllCachedResponses()
      defaults.set(Env.name, forKey: "lastEnvironment")
    }
    let accountManager = AccountManager()
    self._accountManager = State(initialValue: accountManager)
    self._planManager = State(initialValue: PlanManager(accountManager: accountManager))
  }
  @StateObject private var arrivals = ArrivalCheckCoordinator.shared
  @StateObject private var deepLink = DeepLinkHandler.shared
  @StateObject private var modal = ModalCoordinator.shared
  @Environment(\.scenePhase) private var scenePhase
   
    var body: some Scene {
        WindowGroup {
            RootView()
              .environment(\.accountManager, accountManager)
              .environment(\.planManager, planManager)
              .environment(\.trustStatsManager, trustStatsManager)
              .environment(\.friendManager, friendManager)
              .environmentObject(deepLink)
              .environmentObject(modal)
              .overlay {
                GlobalModalHost()
                  .environmentObject(modal)
                  .environmentObject(deepLink)
              }
              #if DEBUG
              .overlay(alignment: .topTrailing) {
                Text("STAGING").font(.caption2.bold()).padding(4)
                  .background(.orange, in: Capsule()).allowsHitTesting(false)
              }
              #endif
              .onChange(of: modal.current) { _, route in
                if case .arrival = route {
                  Task { await planManager.fetchPlans(by: [.upcoming, .ongoing, .completed, .cancelled]) }
                }
              }
              .onChange(of: accountManager.currentUser?.id, initial: true) { _, id in
                arrivals.accountChanged(id)
                if id != nil { NotificationManager.shared.registerForAPNs() }
              }
              .alert("Arrival check-in", isPresented: Binding(
                get: { arrivals.message != nil },
                set: { if !$0 { arrivals.message = nil } }
              )) {
                Button("OK", role: .cancel) {}
              } message: {
                Text(arrivals.message ?? "")
              }
              .onChange(of: scenePhase, initial: true) { _, phase in
                arrivals.sceneChanged(phase)
                if phase == .active {
                  NotificationManager.shared.recoverDeliveredPushes()
                }
              }
        }
    }
}

// MARK: - AppDelegate

class AppDelegate: NSObject, UIApplicationDelegate {
  
  /// configure notification & location
  func application(_ application: UIApplication,
                   didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    NotificationManager.shared.configure()
    LocationManager.shared.requestAuthorization()
    
    Task { @MainActor in
      NotificationManager.shared.registerForAPNs()
    }
    
    return true
  }
  
  // MARK: for Remote Notifications
  
  func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    NotificationManager.shared.didRegister(deviceToken: deviceToken)
  }
  
  func application(
    _ application: UIApplication, 
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    NotificationManager.shared.didFailToRegister(error: error)
  }
}
