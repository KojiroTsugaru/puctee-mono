import SwiftUI
import CoreLocation

// Keep only the reminder metadata until the server acknowledges a submission.
// A committed result disappears from the pending schedule, so a new launch
// must be able to request it by ID even when the original response was lost.
struct UnconfirmedArrivals {
  let defaults: UserDefaults
  let userId: Int

  private var key: String { Env.name + ".unconfirmedArrivals-\(userId)" }

  var reminders: [ArrivalReminder] {
    guard let data = defaults.data(forKey: key) else { return [] }
    return (try? JSONDecoder().decode([ArrivalReminder].self, from: data)) ?? []
  }

  func record(_ reminder: ArrivalReminder) {
    guard reminder.userId == userId else { return }
    save(reminders.filter { $0.planId != reminder.planId } + [reminder])
  }

  func remove(_ planId: Int) {
    save(reminders.filter { $0.planId != planId })
  }

  func clear() { defaults.removeObject(forKey: key) }

  private func save(_ items: [ArrivalReminder]) {
    if items.isEmpty { clear() }
    else { defaults.set(try? JSONEncoder().encode(items), forKey: key) }
  }
}

// Consume each real opening once, even if multiple fetches finish or a tap
// arrives during authentication. Temporary inactive phases do not count.
struct ArrivalEvents {
  private(set) var background = true
  private(set) var openedAt: Date?
  var taps: [ArrivalReminder] = []

  mutating func changed(_ phase: ScenePhase, at now: Date) -> Bool {
    if phase == .background {
      background = true
      openedAt = nil
    } else if phase == .active && background {
      background = false
      openedAt = now
      return true
    }
    return false
  }

  mutating func consume(_ snapshot: [ArrivalReminder], userId: Int, now: Date, unconfirmed: [ArrivalReminder] = [])
    -> [(reminder: ArrivalReminder, replayOnly: Bool)] {
    defer {
      taps.removeAll()
      openedAt = nil
    }
    let pending = snapshot.filter { $0.userId == userId }
    var actions: [(ArrivalReminder, Bool)] = []
    if let open = openedAt {
      for reminder in pending where reminder.contains(open) {
        actions.append((reminder, !reminder.contains(now)))
      }
    }
    // Retry interrupted submissions on a real opening only. As for taps,
    // use the latest schedule and replay without GPS if already finalized.
    let retries = openedAt == nil ? [] : unconfirmed
    for tap in taps + retries where tap.userId == userId {
      guard !actions.contains(where: { $0.0.planId == tap.planId }) else { continue }
      if let current = pending.first(where: { $0.planId == tap.planId }) {
        if now >= current.startTime { actions.append((current, !current.contains(now))) }
      } else {
        // Already settled, expired, removed or cancelled. Never request GPS.
        actions.append((tap, true))
      }
    }
    return actions
  }
}

@MainActor
final class ArrivalCheckCoordinator: ObservableObject {
  static let shared = ArrivalCheckCoordinator()
  @Published var message: String?
  private let scheduler = ArrivalNotificationScheduler()
  private var userId: Int?
  private var unconfirmed: UnconfirmedArrivals? {
    userId.map { UnconfirmedArrivals(defaults: .standard, userId: $0) }
  }
  private var events = ArrivalEvents()
  private var checks: [Int: Task<Void, Never>] = [:]
  private var finished = Set<Int>()
  private var refreshTask: Task<Void, Never>?

  func accountChanged(_ id: Int?) {
    guard userId != id else { return }
    refreshTask?.cancel()
    if userId != nil {
      checks.values.forEach { $0.cancel() }
      checks.removeAll()
      finished.removeAll()
      unconfirmed?.clear()
      events.taps.removeAll()
      message = nil
      scheduler.reconcile([])
      ModalCoordinator.shared.clearArrivals()
    }
    userId = id
    refresh()
  }

  func sceneChanged(_ phase: ScenePhase) {
    if events.changed(phase, at: Date()) { refresh() }
    if events.background { refreshTask?.cancel() }
  }

  func tapped(_ reminder: ArrivalReminder) {
    guard userId == nil || userId == reminder.userId else { return }
    events.taps.append(reminder)
    refresh()
  }

  func planChanged(_ plan: Plan, account: Int?) {
    guard let id = userId, account == id else { return }
    if [.upcoming, .ongoing].contains(plan.status), plan.participants.contains(where: { $0.id == id }) {
      scheduler.replace(ArrivalReminder(planId: plan.id, userId: id, title: plan.title, startTime: plan.startTime))
    } else {
      scheduler.cancel(Env.name + ".arrival-\(id)-\(plan.id)")
    }
    refresh()
  }

  func deleted(_ planId: Int, account: Int?) {
    guard let id = userId, account == id else { return }
    unconfirmed?.remove(planId)
    scheduler.cancel(Env.name + ".arrival-\(id)-\(planId)")
    refresh()
  }

  func refresh() {
    guard let id = userId, !events.background else { return }
    refreshTask?.cancel()
    refreshTask = Task {
      // Never use the time the fetch finishes as the opening time. A reminder
      // that fired while the app was already open still needs an explicit tap.
      var attempts = 0
      while !Task.isCancelled && userId == id && !events.background {
        do {
          let snapshot = try await PlanService.shared.arrivalReminders().filter { $0.userId == id }
          guard !Task.isCancelled, userId == id, !events.background else { return }
          scheduler.reconcile(snapshot.filter { !finished.contains($0.planId) })
          for action in events.consume(snapshot, userId: id, now: Date(),
                                       unconfirmed: unconfirmed?.reminders ?? []) {
            start(action.reminder, replayOnly: action.replayOnly)
          }
          return
        } catch {
          guard !Task.isCancelled else { return }
          attempts += 1
          let retryUntil = events.taps.map { $0.deadline }.max() ?? events.openedAt?.addingTimeInterval(60)
          guard attempts < 3 || (retryUntil ?? .distantPast) > Date() else {
            if !events.taps.isEmpty { message = "Couldn’t load check-ins. Check your connection and reopen Puctee." }
            return
          }
          try? await Task.sleep(for: .seconds(2))
        }
      }
    }
  }

  private func start(_ reminder: ArrivalReminder, replayOnly: Bool = false) {
    let key = reminder.planId
    guard checks[key] == nil, !finished.contains(key) else { return }
    checks[key] = Task {
      defer { if !Task.isCancelled { checks[key] = nil } }
      var coordinates: LocationCheckRequest?
      var replayAttempts = 0
      while !Task.isCancelled && userId == reminder.userId && !events.background {
        do {
          if !replayOnly && reminder.contains(Date()) && coordinates == nil {
            let location = try await LocationManager.shared.getUserCoordinate(
              timeout: min(8, max(0, reminder.deadline.timeIntervalSinceNow)),
              desiredAccuracy: kCLLocationAccuracyNearestTenMeters, fresh: true)
            coordinates = LocationCheckRequest(latitude: location.latitude, longitude: location.longitude)
          }
          guard !Task.isCancelled, userId == reminder.userId, !events.background else { return }
          if replayOnly || Date() >= reminder.deadline { replayAttempts += 1 }
          unconfirmed?.record(reminder)
          let result = try await PlanService.shared.checkArrival(
            planId: key, location: reminder.contains(Date()) ? coordinates : nil)
          guard !Task.isCancelled, userId == reminder.userId else { return }
          unconfirmed?.remove(key)
          finished.insert(key)
          scheduler.cancel(reminder.identifier)
          ModalCoordinator.shared.enqueue(.arrival(planId: key, title: reminder.title, isArrived: result.isArrived,
            prevTrustLevel: result.prevTrustLevel, newTrustLevel: result.newTrustLevel))
          return
        } catch LocationManager.LocationError.notAuthorized, LocationManager.LocationError.servicesDisabled {
          guard !Task.isCancelled else { return }
          message = "To check in, enable Location Services and allow Puctee to use your location while using the app in Settings. Return within one minute of the start."
          return
        } catch AuthError.serverError(let code) where [403, 404, 409].contains(code) {
          guard !Task.isCancelled, userId == reminder.userId else { return }
          unconfirmed?.remove(key)
          refresh()
          return
        } catch {
          guard !Task.isCancelled else { return }
          if replayAttempts >= 3 {
            message = "Couldn’t confirm your check-in for \(reminder.title). Check your connection and reopen Puctee."
            return
          }
          try? await Task.sleep(for: .seconds(1))
        }
      }
    }
  }
}
