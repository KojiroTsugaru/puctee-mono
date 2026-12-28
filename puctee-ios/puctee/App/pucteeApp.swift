//
//  pucteeApp.swift
//  puctee
//
//  Created by kj on 5/8/25.
//

import SwiftUI
import UserNotifications
import AuthenticationServices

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
   
    private var boundary: Date? {
      guard scenePhase == .active, accountManager.currentUser != nil else { return nil }
      return planManager.schedule(at: planManager.scheduleTime, reminders: arrivals.scheduledPlanIDs).nextBoundary
    }

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 0) {
              #if DEBUG
              Text("STAGING")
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
              .overlay {
                GlobalModalHost()
                  .environment(\.accountManager, accountManager)
                  .environment(\.planManager, planManager)
                  .environmentObject(modal)
                  .environmentObject(deepLink)
              }
              .onChange(of: modal.current) { _, route in
                if case .arrival = route {
                  Task {
                    await planManager.fetchPlans()
                    await trustStatsManager.fetchTrustStats(for: accountManager, refresh: true)
                  }
                }
              }
              .onChange(of: accountManager.currentUser?.id, initial: true) { old, id in
                invitation.accountChanged(from: old, to: id)
                if old != nil && old != id {
                  planManager.reset()
                  friendManager = FriendManager()
                  trustStatsManager = TrustStatsManager()
                  modal.clearSession()
                }
                arrivals.accountChanged(id)
                NotificationManager.shared.accountChanged(id)
                if id != nil && !Env.localJourney { NotificationManager.shared.registerForAPNs() }
              }
              .overlay {
                if let reminder = arrivals.prompts.first {
                  let reason = arrivals.retryReasons[reminder.planId]
                  ZStack {
                    Color.black.opacity(0.4).ignoresSafeArea()
                    VStack(spacing: 16) {
                      Text(reason == nil ? "Check in now?" : "Try checking in again?").font(.headline)
                      Text(reminder.title)
                      Text(reason ?? "Confirm to use your current location for this check-in.").font(.subheadline)
                      if reason != nil {
                        Text(timerInterval: reminder.startTime...reminder.deadline, countsDown: true)
                          .monospacedDigit().accessibilityLabel("Time left to check in")
                      }
                      Button(reason == nil ? "Check in" : "Retry") { arrivals.respond(to: reminder, confirm: true) }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("arrival.confirm")
                      Button("Decline", role: .cancel) { arrivals.respond(to: reminder, confirm: false) }
                        .accessibilityIdentifier("arrival.decline")
                    }
                    .multilineTextAlignment(.center).padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                    .padding().accessibilityAddTraits(.isModal)
                  }
                } else if let active = arrivals.checking.values.min(by: { $0.deadline < $1.deadline }) {
                  VStack(spacing: 10) {
                    ProgressView("Checking in…")
                    Text(active.title).font(.subheadline)
                  }
                  .padding(24)
                  .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                  .accessibilityIdentifier("arrival.progress")
                }
              }
              .alert("Arrival check-in", isPresented: Binding(
                get: { arrivals.notice != nil },
                set: { [id = arrivals.notice?.id] presented in
                  if !presented, let id { arrivals.dismissNotice(id) }
                }
              ), presenting: arrivals.notice) { _ in
                Button("OK", role: .cancel) {}
              } message: { notice in
                Text(notice.text)
              }
              .task(id: boundary) {
                if let boundary { await planManager.refreshAtBoundary(boundary) }
              }
              .onChange(of: scenePhase, initial: true) { prior, phase in
                if prior != .active && phase == .active && planManager.hasSnapshot {
                  Task { await planManager.fetchPlans() }
                }
                if phase == .active { invitation.expire() }
                planManager.liveSceneChanged(phase)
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
  
  /// Location access is requested by the action that needs it.
  func application(_ application: UIApplication,
                   didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    if Env.localJourney { return true }
    NotificationManager.shared.configure()
    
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
