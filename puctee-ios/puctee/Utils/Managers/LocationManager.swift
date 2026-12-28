import Foundation
import CoreLocation
import Combine

/// The editor may ask for one fix only if already permitted. Continuous
/// monitoring is reference-counted across explicitly enabled live plans.
@MainActor
final class LocationManager: NSObject, @preconcurrency CLLocationManagerDelegate, ObservableObject {
  static let shared = LocationManager()
  private let manager: CLLocationManager
  @Published private(set) var authorizationStatus: CLAuthorizationStatus
  private var userLocation: CLLocation?
  private var monitoringCount = 0

  private struct Pending {
    let continuation: CheckedContinuation<CLLocation, Error>
    let timer: Task<Void, Never>
  }
  private var pending: [UUID: Pending] = [:]

  init(manager: CLLocationManager? = nil) {
    let source = manager ?? CLLocationManager()
    self.manager = source
    authorizationStatus = source.authorizationStatus
    super.init()
    source.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    source.distanceFilter = kCLDistanceFilterNone
    source.activityType = .otherNavigation
    source.delegate = self
  }

  enum LocationError: Error { case notAuthorized, timeout, noLocation }

  func requestAuthorization() {
    guard authorizationStatus == .notDetermined else { return }
    manager.requestWhenInUseAuthorization()
  }

  func getUserCoordinate(timeout: TimeInterval = 12) async throws -> CLLocationCoordinate2D {
    try await sample(timeout: timeout).coordinate
  }

  func sample(timeout: TimeInterval = 12) async throws -> CLLocation {
    guard authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse else {
      throw LocationError.notAuthorized
    }
    try Task.checkCancellation()
    if let cached = userLocation, (0...5).contains(Date().timeIntervalSince(cached.timestamp)) {
      return cached
    }
    let id = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let timer = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
          self?.finish(id, with: .failure(LocationError.timeout))
        }
        pending[id] = Pending(continuation: continuation, timer: timer)
        manager.requestLocation()
      }
    } onCancel: {
      Task { @MainActor in self.finish(id, with: .failure(CancellationError())) }
    }
  }

  private func finish(_ id: UUID, with result: Result<CLLocation, Error>) {
    guard let request = pending.removeValue(forKey: id) else { return }
    request.timer.cancel()
    request.continuation.resume(with: result)
  }

  func startMonitoringLocation() {
    monitoringCount += 1
    guard monitoringCount == 1 else { return }
    manager.allowsBackgroundLocationUpdates = authorizationStatus == .authorizedAlways
    manager.pausesLocationUpdatesAutomatically = false
    manager.startUpdatingLocation()
  }

  func stopMonitoringLocation() {
    monitoringCount = max(0, monitoringCount - 1)
    guard monitoringCount == 0 else { return }
    manager.stopUpdatingLocation()
    manager.allowsBackgroundLocationUpdates = false
    userLocation = nil
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    let status = manager.authorizationStatus
    guard status != authorizationStatus else { return }
    authorizationStatus = status
    manager.allowsBackgroundLocationUpdates = monitoringCount > 0 && status == .authorizedAlways
    if status != .authorizedAlways && status != .authorizedWhenInUse {
      userLocation = nil
      for id in pending.keys { finish(id, with: .failure(LocationError.notAuthorized)) }
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse,
          let fix = locations.last, (0...100).contains(fix.horizontalAccuracy),
          CLLocationCoordinate2DIsValid(fix.coordinate),
          (0...5).contains(Date().timeIntervalSince(fix.timestamp)) else { return }
    userLocation = fix
    for id in pending.keys { finish(id, with: .success(fix)) }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    let denied = (error as? CLError)?.code == .denied
    let failure: Error = denied ? LocationError.notAuthorized : LocationError.noLocation
    for id in pending.keys { finish(id, with: .failure(failure)) }
  }
}

// Check-in must keep sampling even when the user is stationary and live sharing
// stops at the plan start. Use a separate foreground manager for each attempt.
@MainActor
final class CheckInLocation: NSObject, @preconcurrency CLLocationManagerDelegate {
  private let manager: CLLocationManager
  private var requestedPrecision = false
  private var started = false
  private var samples: AsyncThrowingStream<CLLocation, Error>.Continuation?

  init(manager: CLLocationManager? = nil) {
    // Core Location delivers callbacks on the creating thread's run loop.
    // A Swift 5 default argument can run on the caller's background executor.
    self.manager = manager ?? CLLocationManager()
    super.init()
  }

  enum Failure: Error, Equatable {
    case reducedAccuracy, noUpdates, stale, inaccurate(Int), network, unavailable(Int)
    var guidance: String {
      switch self {
      case .reducedAccuracy:
        return String(localized: "Puctee has approximate location access. Enable Precise Location in Settings → Apps → Puctee → Location, then retry.")
      case .noUpdates:
        return String(localized: "Your phone hasn’t provided a location yet. Move to an open area and retry.")
      case .stale:
        return String(localized: "Your phone only provided an older location. Move to an open area and retry.")
      case .inaccurate(let meters):
        return String(localized: "Best location accuracy was ±\(meters) m. Check-in needs ±100 m or better. Move to an open area and retry.")
      case .network:
        return String(localized: "Location services couldn’t reach the network. Check your connection and retry.")
      case .unavailable(let code):
        return String(localized: "Your phone couldn’t determine your location (error \(code)). Please retry.")
      }
    }
  }

  func read(for reminder: ArrivalReminder) async throws -> LocationCheckRequest {
    let requestedAt = Date()
    let timeout = min(15, reminder.deadline.timeIntervalSince(requestedAt))
    guard timeout > 0 else { throw LocationManager.LocationError.timeout }
    let (stream, continuation) = AsyncThrowingStream<CLLocation, Error>.makeStream()
    samples = continuation
    let timer = Task {
      do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
      continuation.finish()
    }
    defer {
      timer.cancel()
      manager.stopUpdatingLocation()
      manager.delegate = nil
      samples = nil
      continuation.finish()
    }
    manager.desiredAccuracy = kCLLocationAccuracyBest
    manager.distanceFilter = kCLDistanceFilterNone
    manager.delegate = self
    if manager.authorizationStatus == .notDetermined {
      manager.requestWhenInUseAuthorization()
    } else {
      locationManagerDidChangeAuthorization(manager)
    }

    var failure = Failure.noUpdates
    for try await fix in stream {
      try Task.checkCancellation()
      let now = Date()
      // A newly delivered fix may predate the tap slightly on a stationary phone.
      // Never accept a reading from before the meetup or one that is over five seconds old.
      guard fix.horizontalAccuracy.isFinite, fix.horizontalAccuracy >= 0,
            CLLocationCoordinate2DIsValid(fix.coordinate) else { continue }
      guard reminder.contains(fix.timestamp), (0...5).contains(now.timeIntervalSince(fix.timestamp)) else {
        if failure == .noUpdates { failure = .stale }
        continue
      }
      guard fix.horizontalAccuracy <= 100 else {
        let meters = Int(min(fix.horizontalAccuracy.rounded(.up), 40_000_000))
        if case .inaccurate(let best) = failure, best <= meters { continue }
        failure = .inaccurate(meters)
        continue
      }
      return LocationCheckRequest(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude)
    }
    try Task.checkCancellation()
    throw manager.accuracyAuthorization == .reducedAccuracy ? Failure.reducedAccuracy : failure
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    guard samples != nil else { return }
    switch manager.authorizationStatus {
    case .authorizedAlways, .authorizedWhenInUse:
      if manager.accuracyAuthorization == .reducedAccuracy {
        guard !requestedPrecision else { return }
        requestedPrecision = true
        manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "ArrivalCheckIn") { [weak self] _ in
          Task { @MainActor in
            guard let self, self.samples != nil else { return }
            if self.manager.accuracyAuthorization == .reducedAccuracy {
              self.samples?.finish(throwing: Failure.reducedAccuracy)
            } else {
              self.locationManagerDidChangeAuthorization(self.manager)
            }
          }
        }
      } else if !started {
        started = true
        manager.startUpdatingLocation()
      }
    case .denied, .restricted: samples?.finish(throwing: LocationManager.LocationError.notAuthorized)
    default: break
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    for fix in locations.reversed() { samples?.yield(fix) }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    switch (error as? CLError)?.code {
    case .locationUnknown: break // Core Location keeps looking for a fix.
    case .denied: samples?.finish(throwing: LocationManager.LocationError.notAuthorized)
    case .network: samples?.finish(throwing: Failure.network)
    default: samples?.finish(throwing: Failure.unavailable((error as NSError).code))
    }
  }
}
