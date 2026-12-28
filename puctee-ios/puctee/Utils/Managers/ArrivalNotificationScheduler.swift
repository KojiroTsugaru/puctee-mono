import Foundation
import UserNotifications

struct ArrivalReminder: Codable, Equatable {
  let planId: Int
  let userId: Int
  let title: String
  let startTime: Date

  static let category = "ARRIVAL_REMINDER"
  var identifier: String { Env.name + ".arrival-\(userId)-\(planId)" }
  static let window: TimeInterval = 60
  var deadline: Date { startTime.addingTimeInterval(Self.window) }

  func contains(_ date: Date) -> Bool {
    startTime <= date && date < deadline
  }

  func request() throws -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = String(localized: "It's time to check in!")
    content.body = String(localized: "\(title) has started. Open Puctee within 1 minute to confirm your arrival.")
    content.sound = .default
    content.categoryIdentifier = ArrivalReminder.category
    content.userInfo = ["reminder": try JSONEncoder().encode(self)]
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .timeZone],
                                              from: startTime)
    let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
    return UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
  }

  static func decode(_ request: UNNotificationRequest) -> Self? {
    guard request.identifier.hasPrefix(Env.name + ".arrival-"),
          let data = request.content.userInfo["reminder"] as? Data else { return nil }
    return try? JSONDecoder().decode(Self.self, from: data)
  }
}

@MainActor
final class ArrivalNotificationScheduler {
  private let center = UNUserNotificationCenter.current()
  private var tail: Task<Void, Never>?

  // Keep writes in order even when notification center calls suspend during logout.
  private func submit(_ operation: @escaping @MainActor () async -> Void) {
    let previous = tail
    tail = Task {
      await previous?.value
      await operation()
    }
  }

  func cancel(_ id: String) {
    submit { self.remove([id]) }
  }

  private func remove(_ ids: [String]) {
    guard !ids.isEmpty else { return }
    center.removePendingNotificationRequests(withIdentifiers: ids)
    center.removeDeliveredNotifications(withIdentifiers: ids)
  }

  func replace(_ reminder: ArrivalReminder) {
    submit {
      self.remove([reminder.identifier])
      await self.schedule(reminder)
    }
  }

  private func schedule(_ reminder: ArrivalReminder) async {
    guard reminder.startTime > Date() else { return }
    do { try await center.add(reminder.request()) }
    catch { print("Failed to schedule arrival reminder:", error) }
  }

  func reconcile(_ reminders: [ArrivalReminder]) {
    submit {
      let desired = Dictionary(uniqueKeysWithValues: reminders.map { ($0.identifier, $0) })
      let pending = await self.center.pendingNotificationRequests()
      let delivered = await self.center.deliveredNotifications()
      var kept = Set<String>()
      var stale = Set<String>()
      for request in pending + delivered.map(\.request)
        where request.content.categoryIdentifier == ArrivalReminder.category {
        if let target = desired[request.identifier], ArrivalReminder.decode(request) == target {
          kept.insert(request.identifier)
        } else {
          stale.insert(request.identifier)
        }
      }
      self.remove(Array(stale))
      for reminder in reminders where !kept.contains(reminder.identifier) {
        await self.schedule(reminder)
      }
    }
  }
}
