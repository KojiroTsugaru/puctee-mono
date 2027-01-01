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
  var returningFromSettings: ArrivalReminder?
  private(set) var offered: [Int: Date] = [:]

  mutating func retry(_ reminder: ArrivalReminder) {
    offered.removeValue(forKey: reminder.planId)
  }

  mutating func changed(_ phase: ScenePhase, at now: Date) -> Bool {
    if phase == .background {
      background = true
      openedAt = nil
    } else if phase == .active && background {
      background = false
      openedAt = now
      if let reminder = returningFromSettings {
        returningFromSettings = nil
        if offered[reminder.planId] == reminder.startTime { retry(reminder) }
      }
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
    for reminder in pending where reminder.contains(now) && offered[reminder.planId] != reminder.startTime {
      actions.append((reminder, false))
      offered[reminder.planId] = reminder.startTime
    }
    // Only previously confirmed interrupted submissions can be replayed.
    if openedAt != nil {
      for retry in unconfirmed where retry.userId == userId && !pending.contains(where: { $0.planId == retry.planId }) {
        actions.append((retry, true))
      }
    }
    return actions
  }
}

@MainActor
final class ArrivalCheckCoordinator: ObservableObject {
  static let shared = ArrivalCheckCoordinator()
  private let loadReminders: () async throws -> [ArrivalReminder]
  private let locate: @MainActor (ArrivalReminder) async throws -> LocationCheckRequest
  private let modal: ModalCoordinator
  private let defaults: UserDefaults
  private let loadResult: (Int) async throws -> LocationCheckResponse?
  private let submit: (Int, LocationCheckRequest?) async throws -> LocationCheckResponse

  init(loadReminders: @escaping () async throws -> [ArrivalReminder] = {
    try await PlanService.shared.arrivalReminders()
  }, locate: @escaping @MainActor (ArrivalReminder) async throws -> LocationCheckRequest = { reminder in
    let probe = CheckInLocation()
    // Core Location holds its delegate weakly while the async stream waits.
    defer { withExtendedLifetime(probe) {} }
    return try await probe.read(for: reminder)
  }, submit: @escaping (Int, LocationCheckRequest?) async throws -> LocationCheckResponse = { id, location in
    try await PlanService.shared.checkArrival(planId: id, location: location)
  }, loadResult: @escaping (Int) async throws -> LocationCheckResponse? = { id in
    try await PlanService.shared.arrivalResult(planId: id)
  }, modal: ModalCoordinator = .shared, defaults: UserDefaults = .standard) {
    self.loadResult = loadResult
    self.modal = modal
    self.defaults = defaults
    self.loadReminders = loadReminders
    self.locate = locate
    self.submit = submit
  }

  @Published private(set) var scheduledPlanIDs: Set<Int> = []
  @Published private(set) var available: [ArrivalReminder] = []
  private var requestedReopen: ArrivalReminder?
  @Published private(set) var prompts: [ArrivalReminder] = []
  @Published private(set) var checking: [Int: ArrivalReminder] = [:]
  @Published private(set) var retryReasons: [Int: String] = [:]
  private var nextStart: Task<Void, Never>?
  private var expiry: Task<Void, Never>?
  struct Notice: Identifiable {
    let id = UUID()
    let text: String
    let settings: ArrivalReminder?
  }
  @Published private(set) var notice: Notice?
  private func showNotice(_ text: String.LocalizationValue, settings: ArrivalReminder? = nil) {
    notice = Notice(text: String(localized: text), settings: settings)
  }

  func dismissNotice(_ id: UUID, openingSettings: Bool = false) {
    // Only an explicit trip to Settings may offer this check-in again.
    // Returning from the system permission dialog also refreshes plans.
    if openingSettings, notice?.id == id { events.returningFromSettings = notice?.settings }
    // A late dismissal must never clear a newer notice.
    DispatchQueue.main.async { [weak self] in
      guard self?.notice?.id == id else { return }
      self?.notice = nil
    }
  }

  private let scheduler = ArrivalNotificationScheduler()
  private var userId: Int?
  private var unconfirmed: UnconfirmedArrivals? {
    userId.map { UnconfirmedArrivals(defaults: defaults, userId: $0) }
  }
  private var events = ArrivalEvents()
  private var checks: [Int: Task<Void, Never>] = [:]
  private(set) var finished = Set<Int>()
  private var refreshTask: Task<Void, Never>?
  private var backgroundRequest = UUID()

  struct Reading: Equatable {
    enum Status { case loading, pending, failed, unavailable }
    let reminder: ArrivalReminder
    let status: Status
  }

  @Published private(set) var reading: Reading?
  @Published private(set) var resultRevision = UUID()
  private var resultTask: Task<Void, Never>?

  var presenting: Bool {
    !prompts.isEmpty || !checking.isEmpty || notice != nil || reading != nil
  }

  /// A detail action or an expired notification is always read-only.
  func openResult(_ reminder: ArrivalReminder) {
    guard userId == reminder.userId, !events.background, reminder.startTime <= Date(),
          checks[reminder.planId] == nil, !modal.containsArrival(reminder),
          reading != Reading(reminder: reminder, status: .loading) else { return }
    resultTask?.cancel()
    reading = Reading(reminder: reminder, status: .loading)
    resultTask = Task {
      let status: Reading.Status
      do {
        let result = try await loadResult(reminder.planId)
        guard !Task.isCancelled, userId == reminder.userId else { return }
        if let result {
          show(result, for: reminder)
          return
        }
        status = .pending
      } catch AuthError.serverError(let code) where [403, 404, 409].contains(code) {
        status = .unavailable
      } catch {
        status = .failed
      }
      guard !Task.isCancelled, userId == reminder.userId else { return }
      reading = Reading(reminder: reminder, status: status)
    }
  }

  func closeResult() {
    resultTask?.cancel()
    resultTask = nil
    reading = nil
  }

  private func show(_ result: LocationCheckResponse, for reminder: ArrivalReminder) {
    let key = reminder.planId
    if reading?.reminder.planId == key { closeResult() }
    unconfirmed?.remove(key)
    finished.insert(key)
    available.removeAll { $0.planId == key }
    prompts.removeAll { $0.planId == key }
    retryReasons[key] = nil
    scheduler.cancel(reminder.identifier)
    PlanActivityCoordinator.shared.finish(reminder, arrived: result.isArrived)
    if modal.enqueue(.arrival(reminder, result)) { resultRevision = UUID() }
  }

  func accountChanged(_ id: Int?) {
    guard userId != id else { return }
    backgroundRequest = UUID()
    refreshTask?.cancel()
    if userId != nil {
      checks.values.forEach { $0.cancel() }
      checks.removeAll()
      checking.removeAll()
      retryReasons.removeAll()
      finished.removeAll()
      scheduledPlanIDs.removeAll()
      available.removeAll()
      requestedReopen = nil
      unconfirmed?.clear()
      events = ArrivalEvents(background: events.background)
      prompts.removeAll()
      expiry?.cancel()
      nextStart?.cancel()
      notice = nil
      scheduler.reconcile([])
      closeResult()
      modal.clearArrivals()
    }
    userId = id
    refresh()
  }

  func sceneChanged(_ phase: ScenePhase) {
    if phase == .active { backgroundRequest = UUID() }
    if events.changed(phase, at: Date()) { refresh() }
    if events.background {
      requestedReopen = nil
      refreshTask?.cancel()
      nextStart?.cancel()
      for (key, reminder) in checking {
        checks.removeValue(forKey: key)?.cancel()
        events.retry(reminder)
      }
      // Cancel immediately, but publish progress changes after the scene update.
      guard !checking.isEmpty || !available.isEmpty else { return }
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        if events.background { available.removeAll() }
        let interrupted = checking.keys.filter { self.checks[$0] == nil }
        for key in interrupted { checking[key] = nil }
      }
    }
  }

  func tapped(_ reminder: ArrivalReminder) {
    guard userId == nil || userId == reminder.userId else { return }
    events.taps.append(reminder)
    refresh()
  }

  func openFromActivity(planID: Int) {
    if let reminder = available.first(where: { $0.planId == planID }) {
      reopen(reminder)
    }
    refresh()
  }

  /// Reopen consent only for an explicit user action. Repeated delivery of
  /// a local notification must never re-prompt after the user declines.
  func reopen(_ reminder: ArrivalReminder) {
    guard reminder.userId == userId, !events.background, reminder.contains(Date()),
          available.contains(reminder), !prompts.contains(reminder),
          checks[reminder.planId] == nil, requestedReopen == nil else { return }
    requestedReopen = reminder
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
    if reading?.reminder.planId == planId { closeResult() }
    events.taps.removeAll { $0.planId == planId }
    available.removeAll { $0.planId == planId }
    if requestedReopen?.planId == planId { requestedReopen = nil }
    modal.clearArrivals(planId: planId)
    checks.removeValue(forKey: planId)?.cancel()
    checking[planId] = nil
    retryReasons[planId] = nil
    prompts.removeAll { $0.planId == planId }
    unconfirmed?.remove(planId)
    scheduler.cancel(Env.name + ".arrival-\(id)-\(planId)")
    refresh()
  }

  // A background wake only reconciles reminders. Never prompt, locate or submit.
  func backgroundSync(recipient: Int) async throws {
    guard events.background, userId == nil || userId == recipient else { return }
    let request = UUID()
    backgroundRequest = request
    if userId == nil {
      guard try await UserService.shared.fetchCurrentUser().id == recipient else { return }
    }
    let snapshot = try await loadReminders()
    guard request == backgroundRequest, events.background, userId == nil || userId == recipient,
          snapshot.allSatisfy({ $0.userId == recipient }), !Task.isCancelled else { return }
    await syncSchedule(snapshot, owner: recipient).value
  }

  @discardableResult
  private func syncSchedule(_ snapshot: [ArrivalReminder], owner: Int) -> Task<Void, Never> {
    let writes = scheduler.reconcile(snapshot.filter { !finished.contains($0.planId) })
    return Task {
      await writes.value
      guard let installation = NotificationManager.shared.registeredInstallation(for: owner) else { return }
      await scheduler.confirmSchedule(for: owner, installation: installation)
    }
  }

  func refresh() {
    guard let id = userId, !events.background else { return }
    refreshTask?.cancel()
    refreshTask = Task {
      var attempts = 0
      while !Task.isCancelled && userId == id && !events.background {
        do {
          let snapshot = try await loadReminders().filter { $0.userId == id }
          guard !Task.isCancelled, userId == id, !events.background else { return }
          let scheduled = Set(snapshot.map(\.planId))
          if scheduled != scheduledPlanIDs { scheduledPlanIDs = scheduled }
          syncSchedule(snapshot, owner: id)
          let now = Date()
          var seen = Set<Int>()
          available = snapshot.filter {
            $0.contains(now) && !finished.contains($0.planId) && seen.insert($0.planId).inserted
          }
          if let requested = requestedReopen {
            requestedReopen = nil
            if available.contains(requested) && !prompts.contains(requested) && checks[requested.planId] == nil {
              events.retry(requested)
            }
          }
          prompts = prompts.compactMap { prior in
            snapshot.first { $0.planId == prior.planId && $0.startTime == prior.startTime && $0.contains(now) }
          }
          nextStart?.cancel()
          if let next = snapshot.map(\.startTime).filter({ $0 > now }).min() {
            nextStart = Task {
              try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
              guard !Task.isCancelled, userId == id, !events.background else { return }
              refresh()
            }
          }
          // Ignore stale reminders for a plan moved into a new window.
          let expired = events.taps.last { tap in
            tap.userId == id && tap.deadline <= now && !scheduled.contains(tap.planId)
          }
          // Returning from the background to a pending read must not
          // resume a POST for the same plan behind the result screen.
          let interrupted = unconfirmed?.reminders.filter {
            $0.planId != expired?.planId && $0.planId != reading?.reminder.planId
          } ?? []
          for action in events.consume(snapshot, userId: id, now: now, unconfirmed: interrupted) {
            if action.replayOnly {
              start(action.reminder, replayOnly: true)
            } else if checks[action.reminder.planId] == nil && !finished.contains(action.reminder.planId) {
              prompts.append(action.reminder)
            }
          }
          if let expired { openResult(expired) }
          scheduleExpiry()
          return
        } catch {
          guard !Task.isCancelled else { return }
          attempts += 1
          let retryUntil = events.taps.map { $0.deadline }.max() ?? events.openedAt?.addingTimeInterval(60)
          guard attempts < 3 || (retryUntil ?? .distantPast) > Date() else {
            if requestedReopen != nil || !events.taps.isEmpty {
              requestedReopen = nil
              showNotice("Couldn’t load check-ins. Check your connection and reopen Puctee.")
            }
            return
          }
          try? await Task.sleep(for: .seconds(2))
        }
      }
    }
  }

  private func scheduleExpiry() {
    expiry?.cancel()
    guard let end = (prompts + available).map(\.deadline).min() else { return }
    expiry = Task {
      try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
      guard !Task.isCancelled else { return }
      for prompt in prompts where !prompt.contains(Date()) {
        if retryReasons.removeValue(forKey: prompt.planId) != nil {
          showNotice("The check-in window for \(prompt.title) has closed. Check the plan for your result.")
        }
      }
      available.removeAll { !$0.contains(Date()) }
      prompts.removeAll { !$0.contains(Date()) }
      scheduleExpiry()
    }
  }

  func respond(to reminder: ArrivalReminder, confirm: Bool) {
    guard prompts.first == reminder else { return }
    prompts.removeFirst()
    retryReasons[reminder.planId] = nil
    guard confirm, userId == reminder.userId, !events.background, reminder.contains(Date()) else { return }
    start(reminder, replayOnly: false)
  }

  private func start(_ reminder: ArrivalReminder, replayOnly: Bool) {
    let key = reminder.planId
    guard checks[key] == nil, !finished.contains(key) else { return }
    if !replayOnly { checking[key] = reminder }
    checks[key] = Task {
      defer {
        if !Task.isCancelled {
          checks[key] = nil
          checking[key] = nil
        }
      }
      var coordinates: LocationCheckRequest?
      if !replayOnly {
        do {
          coordinates = try await locate(reminder)
        } catch {
          guard !Task.isCancelled, userId == reminder.userId, !events.background else { return }
          if !reminder.contains(Date()) {
            showNotice("The check-in window closed before we could get your location.")
          } else if case LocationManager.LocationError.notAuthorized = error {
            showNotice("To check in, enable Location Services and allow Puctee to use your location while using the app in Settings. Return within one minute of the start.", settings: reminder)
          } else {
            let failure = error as? CheckInLocation.Failure ?? .noUpdates
            offerRetry(reminder, failure.guidance)
          }
          return
        }
      }

      for attempt in 1...3 {
        guard !Task.isCancelled, userId == reminder.userId, !events.background else { return }
        // Only recover a previous submission without coordinates. Never turn
        // an unsuccessful GPS attempt into a location-free check-in.
        if !replayOnly && !reminder.contains(Date()) {
          showNotice("The check-in window has closed. Check the plan for your result.")
          return
        }
        do {
          unconfirmed?.record(reminder)
          let result = try await submit(key, coordinates)
          guard !Task.isCancelled, userId == reminder.userId else { return }
          show(result, for: reminder)
          return
        } catch AuthError.serverError(let code) where [403, 404, 409].contains(code) {
          guard !Task.isCancelled, userId == reminder.userId else { return }
          unconfirmed?.remove(key)
          refresh()
          return
        } catch {
          guard !Task.isCancelled else { return }
          if attempt == 3 {
            if !replayOnly && reminder.contains(Date()) {
              offerRetry(reminder, String(localized: "Couldn’t confirm your check-in. Check your connection and try again."))
            } else {
              showNotice("Couldn’t confirm your check-in for \(reminder.title). Check your connection and reopen Puctee.")
            }
            return
          }
          try? await Task.sleep(for: .seconds(1))
        }
      }
    }
  }

  private func offerRetry(_ reminder: ArrivalReminder, _ reason: String) {
    retryReasons[reminder.planId] = reason
    prompts.append(reminder)
    scheduleExpiry()
  }
}
