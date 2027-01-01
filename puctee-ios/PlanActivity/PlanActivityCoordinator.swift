import ActivityKit
import UIKit

@MainActor
final class PlanActivityCoordinator {
  static let shared = PlanActivityCoordinator()
  static let preference = Env.name + ".upcomingActivities"
  private typealias Live = Activity<UpcomingPlanAttributes>
  private var owner: Int?
  private var observing = false
  private var watched = Set<String>()
  private var registration: Task<Void, Never>?
  private let authorization = ActivityAuthorizationInfo()
  private var enabled: Bool {
    authorization.areActivitiesEnabled && UserDefaults.standard.object(forKey: Self.preference) as? Bool != false
  }

  func start() {
    guard !observing, !Env.localJourney else { return }
    observing = true
    // A push-to-start wake may have no scene. Use the last registered owner
    // only for token callbacks. The API verifies the session and installation.
    owner = UserDefaults.standard.object(forKey: Env.name + ".reminderOwner") as? Int
    for activity in Live.activities { observe(activity) }
    Task {
      for await activity in Live.activityUpdates {
        if !watched.contains(activity.id), activity.attributes.recipient == owner, enabled {
          feedback()
        }
        observe(activity)
      }
    }
    Task { for await _ in Live.pushToStartTokenUpdates { refresh() } }
    Task { for await _ in authorization.activityEnablementUpdates { refresh() } }
  }

  func accountChanged(_ id: Int?) {
    registration?.cancel()
    owner = id
    refresh()
  }

  func refresh() {
    guard observing else { return }
    for activity in Live.activities {
      if !enabled || activity.attributes.recipient != owner || activity.content.state.date.addingTimeInterval(60) <= Date() {
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
      } else {
        observe(activity)
        if let token = activity.pushToken { Task { await report(activity, token: token) } }
      }
    }
    guard let owner else { return }
    let allow = enabled
    let token = Live.pushToStartToken
    guard !allow || token != nil else { return }
    let previous = registration
    registration = Task {
      await previous?.value
      guard !Task.isCancelled, allow == enabled else { return }
      await upload(owner, token: allow ? token : nil, occurrence: nil)
    }
  }

  // iOS owns background alert haptics. Give the foreground app a tactile
  // cue only on a new milestone, never for title edits or session restore.
  private func feedback() {
    guard UIApplication.shared.applicationState == .active else { return }
    UINotificationFeedbackGenerator().notificationOccurred(.warning)
  }

  func reconcile(_ plans: [Plan], recipient: Int) {
    guard observing, recipient == owner else { return }
    for activity in Live.activities where activity.attributes.recipient == recipient {
      let state = activity.content.state
      guard let plan = plans.first(where: { $0.id == activity.attributes.planID }),
            plan.status != .cancelled, Int(plan.startTime.timeIntervalSince1970) == state.start,
            state.date.addingTimeInterval(state.arrivalEnabled ? 60 : 5) > Date() else {
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
        continue
      }
    }
  }

  private func observe(_ activity: Live) {
    guard watched.insert(activity.id).inserted else { return }
    guard enabled, owner == activity.attributes.recipient else {
      Task { await activity.end(nil, dismissalPolicy: .immediate) }
      watched.remove(activity.id)
      return
    }
    let initial = activity.content.state.milestone
    Task {
      var last = initial
      for await content in activity.contentUpdates {
        guard owner == activity.attributes.recipient, enabled else { return }
        let state = content.state
        let age = Date().timeIntervalSince(state.date) + Double(state.milestone)
        if state.milestone < last, age < 30, state.phase != .confirmed, state.phase != .ended {
          feedback()
        }
        last = min(last, state.milestone)
      }
    }
    Task {
      if let token = activity.pushToken { await report(activity, token: token) }
      for await token in activity.pushTokenUpdates { await report(activity, token: token) }
    }
    Task {
      defer { watched.remove(activity.id) }
      for await state in activity.activityStateUpdates {
        if state == .dismissed {
          await report(activity, token: nil)
          return
        }
        if state == .ended { return }
      }
    }
  }

  private func report(_ activity: Live, token: Data?) async {
    guard enabled, owner == activity.attributes.recipient else { return }
    await upload(activity.attributes.recipient, token: token, occurrence: activity.attributes.occurrence)
  }

  private func upload(_ recipient: Int, token: Data?, occurrence: String?) async {
    guard let installation = NotificationManager.shared.registeredInstallation(for: recipient),
          let url = URL(string: Env.API.baseURL + "users/me/plan-activity") else { return }
    var body: [String: Any] = ["recipient_id": recipient, "installation": installation]
    body["token"] = token?.map { String(format: "%02x", $0) }.joined()
    body["occurrence"] = occurrence
    var request = URLRequest(url: url, timeoutInterval: 5)
    request.httpMethod = "PUT"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    for attempt in 0..<3 {
      guard owner == recipient, !Task.isCancelled else { return }
      do {
        _ = try await APIClient.shared.request(for: request)
        return
      } catch {
        if attempt < 2 { try? await Task.sleep(for: .seconds(attempt + 1)) }
      }
    }
  }

  func finish(_ reminder: ArrivalReminder, arrived: Bool) {
    for activity in Live.activities where activity.attributes.planID == reminder.planId &&
      activity.attributes.recipient == reminder.userId &&
      activity.content.state.start == Int(reminder.startTime.timeIntervalSince1970) {
      Task {
        var state = activity.content.state
        state.phase = arrived ? .confirmed : .ended
        await activity.end(ActivityContent(state: state, staleDate: nil),
                           dismissalPolicy: arrived ? .after(Date().addingTimeInterval(5)) : .immediate)
      }
    }
  }
}
