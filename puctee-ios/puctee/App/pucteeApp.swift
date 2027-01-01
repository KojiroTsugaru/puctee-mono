//
//  pucteeApp.swift
//  puctee
//
//  Created by kj on 5/8/25.
//

import SwiftUI
import UserNotifications
import AuthenticationServices
import Kingfisher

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
      AuthService.clearSession()
    }
    #endif
    let defaults = UserDefaults.standard
    if defaults.string(forKey: "lastEnvironment") != Env.name {
      GoogleAuthorization.signOut()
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
  static func route(_ url: URL, invitation: Invitation, signedIn: Bool, handleGoogle: (URL) -> Bool) {
    if handleGoogle(url) { return }
    guard let token = Invitation.token(from: url) else { return }
    invitation.receive(.token(token), signedIn: signedIn)
  }

  @StateObject private var invitation = Invitation.shared
  @StateObject private var arrivals = ArrivalCheckCoordinator.shared
  @StateObject private var deepLink = DeepLinkHandler.shared
  @StateObject private var modal = ModalCoordinator.shared
  @Environment(\.scenePhase) private var scenePhase
  @State private var wasBackgrounded = false
   
    private var activeArrivalIDs: Set<Int> {
      Set(planManager.myPlans.lazy.filter { $0.canRoute && $0.arrivalEnabled != false }.map(\.id))
    }

    private var boundary: Date? {
      guard scenePhase == .active, accountManager.currentUser != nil else { return nil }
      return planManager.schedule(at: planManager.scheduleTime, reminders: arrivals.scheduledPlanIDs).nextBoundary
    }

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 0) {
              #if DEBUG
              Text("STAGING")
                .accessibilityIdentifier("STAGING")
                .font(.caption2.bold())
                .foregroundStyle(.black)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(.orange, in: Capsule())
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 12)
                .background(Color.passageCanvas.ignoresSafeArea(edges: .top))
                .allowsHitTesting(false)
              #endif
              RootView()
            }
              .sheet(isPresented: Binding(
                // The system may echo a dismissal after a signed-out code was accepted.
                // Only an interactive close of an open sheet should clear its draft.
                get: { invitation.presenting },
                set: { if !$0 && invitation.presenting { invitation.close() } }
              ), onDismiss: invitation.didDismiss) {
                JoinPlan(invitation: invitation).id(invitation.presentationID)
              }
              .task(id: friendManager.blockRevision) { await invitation.recheckAccess() }
              .task(id: invitation.nextExpiry) {
                guard let expiry = invitation.nextExpiry else { return }
                do {
                  while expiry > Date() {
                    try await Task.sleep(for: .seconds(min(86400, max(0, expiry.timeIntervalSinceNow))))
                  }
                  try Task.checkCancellation()
                  invitation.expire()
                } catch { return }
              }
              .onReceive(NotificationCenter.default.publisher(
                for: ASAuthorizationAppleIDProvider.credentialRevokedNotification
              )) { _ in
                Task { await accountManager.checkAppleCredential() }
              }
              .onOpenURL { url in
                if NotificationManager.shared.openActivity(url) { return }
                Self.route(url, invitation: invitation, signedIn: accountManager.currentUser != nil) {
                  GoogleAuthorization.shared.handle($0)
                }
              }
              .environment(\.accountManager, accountManager)
              .environment(\.planManager, planManager)
              .environment(\.trustStatsManager, trustStatsManager)
              .environment(\.friendManager, friendManager)
              .environmentObject(deepLink)
              .environmentObject(modal)
              .background {
                ModalWindow(visible: accountManager.currentUser != nil && (arrivals.presenting || modal.current != nil)) {
                  GlobalModalHost()
                    .environment(\.scenePhase, scenePhase)
                    .environment(\.accountManager, accountManager)
                    .environment(\.planManager, planManager)
                    .environment(\.trustStatsManager, trustStatsManager)
                    .environmentObject(arrivals)
                    .environmentObject(modal)
                    .environmentObject(deepLink)
                }
              }
              .onChange(of: activeArrivalIDs) { previous, current in
                // The worker can settle a missed check-in while this app is
                // away. Leaving a plan, cancellation and the initial history
                // load do not affect trust. Presented results refresh below.
                guard let owner = accountManager.currentUser?.id, !previous.isSubset(of: current),
                      planManager.myPlans.contains(where: {
                        $0.status == .completed && previous.contains($0.id) && !arrivals.finished.contains($0.id)
                      }) else { return }
                Task {
                  guard accountManager.currentUser?.id == owner else { return }
                  await trustStatsManager.fetchTrustStats(for: accountManager, refresh: true)
                }
              }
              .onChange(of: arrivals.resultRevision) { _, _ in
                guard let owner = accountManager.currentUser?.id else { return }
                Task {
                  guard accountManager.currentUser?.id == owner else { return }
                  async let plans: Void = planManager.fetchPlans()
                  await trustStatsManager.fetchTrustStats(for: accountManager, refresh: true)
                  await plans
                }
              }
              .onChange(of: accountManager.currentUser?.id, initial: true) { old, id in
                invitation.accountChanged(from: old, to: id)
                if old != nil && old != id {
                  URLCache.shared.removeAllCachedResponses()
                  ImageCache.default.clearMemoryCache()
                  ImageCache.default.clearDiskCache()
                  planManager.reset()
                  friendManager.invalidate()
                  friendManager = FriendManager()
                  trustStatsManager = TrustStatsManager()
                  modal.clearSession()
                }
                arrivals.accountChanged(id)
                NotificationManager.shared.accountChanged(id, friends: friendManager, plans: planManager)
                if old != nil || id != nil { PlanActivityCoordinator.shared.accountChanged(id) }
                if id != nil && !Env.localJourney { NotificationManager.shared.registerForAPNs() }
              }
              .task(id: boundary) {
                if let boundary { await planManager.refreshAtBoundary(boundary) }
              }
              .onChange(of: scenePhase, initial: true) { prior, phase in
                if prior != .active && phase == .active && planManager.hasSnapshot {
                  Task { await planManager.fetchPlans() }
                }
                if phase == .background { wasBackgrounded = true }
                if phase == .active {
                  invitation.expire()
                  if wasBackgrounded, accountManager.currentUser != nil {
                    Task { await friendManager.refreshActivity() }
                    let messages = NotificationManager.shared.messages
                    Task {
                      if messages.list.loaded { await messages.refresh() }
                      else { await messages.fetchUnread() }
                    }
                  }
                  wasBackgrounded = false
                }
                planManager.liveSceneChanged(phase)
                arrivals.sceneChanged(phase)
                if phase == .active && !Env.localJourney {
                  PlanActivityCoordinator.shared.refresh()
                  NotificationManager.shared.recoverDeliveredPushes()
                }
              }
        }
    }
}

// MARK: - AppDelegate

class AppDelegate: NSObject, UIApplicationDelegate {
  
  /// Location access is requested by the action that needs it.
  func application(_ application: UIApplication,
                   didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    if Env.localJourney { return true }
    NotificationManager.shared.configure()
    PlanActivityCoordinator.shared.start()

    return true
  }
  
  // MARK: for Remote Notifications

  func application(_ application: UIApplication,
                   didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                   fetchCompletionHandler completion: @escaping (UIBackgroundFetchResult) -> Void) {
    guard application.applicationState == .background, !Env.localJourney else {
      completion(.noData)
      return
    }
    let work = Task { @MainActor in
      await NotificationManager.shared.backgroundUpdate(userInfo)
    }
    Task { @MainActor in
      let timeout = Task {
        try await Task.sleep(for: .seconds(22))
        work.cancel()
      }
      let result = await work.value
      timeout.cancel()
      completion(result)
    }
  }

  
  func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    NotificationManager.shared.didRegister(deviceToken: deviceToken)
  }

}
