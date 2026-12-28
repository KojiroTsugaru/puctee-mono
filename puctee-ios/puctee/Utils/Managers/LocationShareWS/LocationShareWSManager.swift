import Combine
import CoreLocation
import Foundation
import Observation

/// Receiving a snapshot never starts the location service. Only an explicit
/// switch change can opt this account into sharing for this plan and start.
@MainActor @Observable
final class LocationShareWSManager {
  enum Connection { case connecting, live, offline, closed }
  typealias Request = (Int, Date, String) async throws -> URLRequest
  typealias Send = (URLRequest) async throws -> Int

  private(set) var locations: [Int: LocationShare] = [:]
  private(set) var connection: Connection = .connecting
  private(set) var isSharing = false
  private(set) var requesting = false
  private(set) var sampleFailed = false
  private(set) var permission: CLAuthorizationStatus
  private(set) var participants: [User]
  let userId: Int
  let start: Date
  private let planId: Int
  private let now: () -> Date
  private let source: LocationManager
  private let request: Request
  private let send: Send
  private weak var account: AccountManager?
  private var background = false
  private var hiddenPeers = Set<Int>()

  @ObservationIgnored private var authorization: AnyCancellable?
  @ObservationIgnored private var reader: Task<Void, Never>?
  @ObservationIgnored private var sender: Task<Void, Never>?
  @ObservationIgnored private var socket: URLSessionWebSocketTask?
  @ObservationIgnored private var expiry: Task<Void, Never>?
  @ObservationIgnored private var retry: Task<Void, Never>?

  init(plan: Plan, userId: Int, account: AccountManager, now: @escaping () -> Date = Date.init,
       source: LocationManager? = nil, request: @escaping Request = WebsocketClient.request,
       send: @escaping Send = WebsocketClient.send) {
    planId = plan.id
    start = plan.startTime
    participants = plan.participants
    self.userId = userId
    self.account = account
    self.now = now
    self.source = source ?? .shared
    permission = self.source.authorizationStatus
    self.request = request
    self.send = send
    authorization = self.source.$authorizationStatus.dropFirst().sink { [weak self] in
      self?.authorizationChanged($0)
    }
  }

  var available: Bool {
    connection != .closed && account?.currentUser?.id == userId && now() < start
  }

  var canShare: Bool {
    available && connection == .live && (permission == .authorizedAlways ||
      (permission == .authorizedWhenInUse && !background))
  }

  func blockChanged(peer: Int, blocked: Bool) {
    if blocked {
      hiddenPeers.insert(peer)
      locations[peer] = nil
    } else {
      hiddenPeers.remove(peer)
    }
  }

  func updateMembers(_ members: [User]) {
    participants = members
    locations = locations.filter { id, _ in members.contains { $0.id == id } }
  }

  func backgroundChanged(_ value: Bool) {
    background = value
    if background && permission != .authorizedAlways { setSharing(false) }
  }

  func connect() {
    guard available, reader == nil else { return }
    reader = Task {
      var delay = 1
      while available && !Task.isCancelled {
        do {
          let request = try await request(planId, start, "GET")
          guard available, !Task.isCancelled else { break }
          let stream = URLSession.shared.webSocketTask(with: request)
          socket = stream
          stream.resume()
          while available {
            let message = try await stream.receive()
            guard available, !Task.isCancelled, case .string(let json) = message else { break }
            receive(try JSONDecoder().decode([LocationShare].self, from: Data(json.utf8)))
            delay = 1
          }
        } catch {
          if socket?.closeCode == .policyViolation { return disconnect() }
        }
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        guard available, !Task.isCancelled else { break }
        lostConnection()
        let pause = Task { [delay] in
          do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
        retry = pause
        await pause.value
        delay = min(delay * 2, 30)
      }
      disconnect()
    }
  }

  func retryConnection() {
    guard connection == .offline else { return }
    connection = .connecting
    retry?.cancel()
  }

  func lostConnection() {
    guard connection != .closed else { return }
    connection = .offline
    requesting = false
    expiry?.cancel()
    locations.removeAll()
  }

  /// Snapshots replace the map, including an empty snapshot after a withdrawal
  /// or block. Schedule just the earliest expiry, never a second polling loop.
  func receive(_ rows: [LocationShare]) {
    guard available else { return }
    connection = .live
    let date = now()
    let ids = Set(participants.map(\.id)).subtracting(hiddenPeers)
    locations = Self.markers(rows, plan: planId, viewer: userId, now: date).filter { ids.contains($0.key) }
    expiry?.cancel()
    if let next = locations.values.compactMap(\.expiresAt).min() {
      expiry = Task { [weak self] in
        do {
          try await Task.sleep(for: .seconds(min(900, max(0, next - date.timeIntervalSince1970))))
          try Task.checkCancellation()
          guard let self, connection == .live else { return }
          receive(Array(locations.values))
        } catch { return }
      }
    }
  }

  nonisolated static func markers(_ rows: [LocationShare], plan: Int, viewer: Int, now: Date) -> [Int: LocationShare] {
    var result: [Int: LocationShare] = [:]
    for row in rows where row.planId == plan && row.userId != viewer &&
      (row.expiresAt ?? 0) > now.timeIntervalSince1970 && CLLocationCoordinate2DIsValid(row.coordinate) {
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

  private func authorizationChanged(_ status: CLAuthorizationStatus) {
    permission = status
    if !canShare { setSharing(false) }
    else if requesting { setSharing(true) }
  }

  func setSharing(_ enabled: Bool) {
    if !enabled {
      requesting = false
      guard isSharing else { return }
      isSharing = false
      sampleFailed = false
      sender?.cancel()
      sender = nil
      source.stopMonitoringLocation()
      Task {
        guard account?.currentUser?.id == userId,
              let removal = try? await request(planId, start, "DELETE"),
              account?.currentUser?.id == userId, !isSharing else { return }
        _ = try? await send(removal)
      }
      return
    }
    guard available, connection == .live, !isSharing else { return }
    if permission == .notDetermined && !requesting {
      requesting = true
      source.requestAuthorization()
      return
    }
    guard canShare else { return }
    requesting = false
    isSharing = true
    source.startMonitoringLocation()
    sender = Task {
      while available && isSharing && !Task.isCancelled {
        if canShare { await publish() }
        do { try await Task.sleep(for: .seconds(10)) } catch { return }
      }
    }
  }

  private func publish() async {
    do {
      let fix = try await source.sample()
      guard canShare, isSharing, !Task.isCancelled else { return }
      var request = try await request(planId, start, "PUT")
      guard canShare, isSharing, !Task.isCancelled else { return }
      guard (0...5).contains(now().timeIntervalSince(fix.timestamp)) else {
        sampleFailed = true
        return
      }
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      request.httpBody = try encoder.encode(Sample(latitude: fix.coordinate.latitude,
        longitude: fix.coordinate.longitude, sampled_at: fix.timestamp))
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      let status = try await send(request)
      guard !Task.isCancelled, isSharing else { return }
      if [403, 404, 410].contains(status) { return disconnect() }
      sampleFailed = !(200...299).contains(status)
    } catch {
      guard isSharing && !Task.isCancelled else { return }
      if case LocationManager.LocationError.notAuthorized = error { setSharing(false) }
      else { sampleFailed = true }
    }
  }

  func disconnect() {
    connection = .closed
    authorization?.cancel()
    reader?.cancel()
    retry?.cancel()
    expiry?.cancel()
    socket?.cancel(with: .goingAway, reason: nil)
    locations.removeAll()
    setSharing(false)
  }
}
