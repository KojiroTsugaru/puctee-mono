import CoreLocation
import Foundation
import Observation

@Observable final class LocationShareWSManager {
  private(set) var locations: [Int: LocationShare] = [:]
  private(set) var isSharing = false
  private let planId: Int
  let userId: Int
  let start: Date
  private weak var account: AccountManager?
  private var reader: Task<Void, Never>?
  private var sender: Task<Void, Never>?
  private var socket: URLSessionWebSocketTask?
  private var expiry: Task<Void, Never>?
  private var stopped = false

  init(planId: Int, userId: Int, start: Date, account: AccountManager) {
    self.planId = planId
    self.userId = userId
    self.start = start
    self.account = account
  }

  private var active: Bool {
    !stopped && account?.currentUser?.id == userId && start > Date() && !Task.isCancelled
  }

  @MainActor func connect() {
    guard active, reader == nil else { return }
    reader = Task {
      var delay = 1
      while active {
        do {
          let request = try await WebsocketClient.request(plan: planId, method: "GET")
          guard active else { break }
          let stream = URLSession.shared.webSocketTask(with: request)
          socket = stream
          stream.resume()
          while active {
            let message = try await stream.receive()
            guard active, case .string(let json) = message else { break }
            let rows = try JSONDecoder().decode([LocationShare].self, from: Data(json.utf8))
            // Ordered snapshots replace the entire map, including on reconnect.
            locations = Self.markers(rows, plan: planId, viewer: userId, now: Date())
            delay = 1
            expiry?.cancel()
            expiry = Task {
              while active && !locations.isEmpty {
                try? await Task.sleep(for: .seconds(1))
                guard active else { return }
                locations = Self.markers(Array(locations.values), plan: planId, viewer: userId, now: Date())
              }
            }
          }
        } catch {
          // A reconnect obtains a fresh bearer token and an authorized snapshot.
        }
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        locations.removeAll()
        try? await Task.sleep(for: .seconds(delay))
        delay = min(delay * 2, 30)
      }
    }
  }

  static func markers(_ rows: [LocationShare], plan: Int, viewer: Int, now: Date) -> [Int: LocationShare] {
    var result: [Int: LocationShare] = [:]
    for row in rows where row.planId == plan && row.userId != viewer &&
      (row.expiresAt ?? 0) > now.timeIntervalSince1970 {
      result[row.userId] = row
    }
    return result
  }

  private struct Sample: Encodable {
    let latitude: Double
    let longitude: Double
    let sampled_at: Date
    let consent = true
  }

  @MainActor func setSharing(_ enabled: Bool) {
    guard enabled != isSharing else { return }
    if enabled {
      guard active else { return }
      isSharing = true
      let manager = LocationManager.shared
      manager.requestAuthorization()
      manager.startMonitoringLocation()
      sender = Task {
        while active && isSharing {
          do {
            _ = try await manager.getUserCoordinate()
            guard active, let fix = manager.userLocation else { break }
            var request = try await WebsocketClient.request(plan: planId, method: "PUT")
            guard active, isSharing else { break }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            request.httpBody = try encoder.encode(Sample(latitude: fix.coordinate.latitude,
              longitude: fix.coordinate.longitude, sampled_at: fix.timestamp))
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let (_, response) = try await URLSession.shared.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 403 && active {
              setSharing(false)
              break
            }
          } catch {
            // Discard failed samples. The next attempt uses a new fix.
          }
          try? await Task.sleep(for: .seconds(10))
        }
      }
    } else {
      isSharing = false
      sender?.cancel()
      sender = nil
      LocationManager.shared.stopMonitoringLocation()
      Task {
        guard account?.currentUser?.id == userId,
              let request = try? await WebsocketClient.request(plan: planId, method: "DELETE"),
              account?.currentUser?.id == userId, !isSharing else { return }
        _ = try? await URLSession.shared.data(for: request)
      }
    }
  }

  @MainActor func disconnect() {
    stopped = true
    reader?.cancel()
    expiry?.cancel()
    socket?.cancel(with: .goingAway, reason: nil)
    locations.removeAll()
    setSharing(false)
  }
}
