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
    #if DEBUG && targetEnvironment(simulator)
    if Env.localJourney && ProcessInfo.processInfo.arguments.contains("-freshJourney") {
      for service in ["accessToken", "refreshToken", "accessExp"] {
        KeychainHelper.standard.delete(service: service, account: "com.puctee")
      }
    }
    #endif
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
  @StateObject private var invitation = Invitation.shared
  @StateObject private var arrivals = ArrivalCheckCoordinator.shared
  @StateObject private var deepLink = DeepLinkHandler.shared
  @StateObject private var modal = ModalCoordinator.shared
  @Environment(\.scenePhase) private var scenePhase
   
    var body: some Scene {
        WindowGroup {
            RootView()
              .sheet(isPresented: $invitation.presenting, onDismiss: { invitation.credential = nil }) {
                JoinPlan(token: invitation.credential).id(invitation.credential)
              }
              .onOpenURL { url in
                guard let token = Invitation.token(from: url) else { return }
                invitation.credential = token
                invitation.presenting = accountManager.currentUser != nil
              }
              .environment(\.accountManager, accountManager)
              .environment(\.planManager, planManager)
              .environment(\.trustStatsManager, trustStatsManager)
              .environment(\.friendManager, friendManager)
              .environmentObject(deepLink)
              .environmentObject(modal)
              .overlay {
                GlobalModalHost()
                  .environment(\.accountManager, accountManager)
                  .environment(\.planManager, planManager)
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
                  Task {
                    await planManager.fetchPlans(by: [.upcoming, .ongoing, .completed, .cancelled])
                    await trustStatsManager.fetchTrustStats()
                  }
                }
              }
              .onChange(of: accountManager.currentUser?.id, initial: true) { old, id in
                if old != nil && old != id {
                  invitation.presenting = false
                  invitation.credential = nil
                  planManager.myPlans = []
                  friendManager = FriendManager()
                  trustStatsManager = TrustStatsManager()
                  modal.clearSession()
                }
                if id != nil && invitation.credential != nil { invitation.presenting = true }
                arrivals.accountChanged(id)
                NotificationManager.shared.accountChanged(id)
                if id != nil && !Env.localJourney { NotificationManager.shared.registerForAPNs() }
              }
              .overlay {
                if let reminder = arrivals.prompts.first {
                  ZStack {
                    Color.black.opacity(0.4).ignoresSafeArea()
                    VStack(spacing: 16) {
                      Text("Check in now?").font(.headline)
                      Text(reminder.title)
                      Text("Confirm to use your current location for this check-in.").font(.subheadline)
                      Button("Check in") { arrivals.respond(to: reminder, confirm: true) }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("arrival.confirm")
                      Button("Decline", role: .cancel) { arrivals.respond(to: reminder, confirm: false) }
                    }
                    .multilineTextAlignment(.center).padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                    .padding().accessibilityAddTraits(.isModal)
                  }
                }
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
                if phase == .active && !Env.localJourney {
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
    if Env.localJourney { return true }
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
