//
//  LocationManager.swift
//  puctee
//
//  Created by kj on 8/18/25.
//

import Foundation
import CoreLocation
import Combine

final class LocationManager: NSObject, CLLocationManagerDelegate, ObservableObject {
  static let shared = LocationManager()
  
  private let manager = CLLocationManager()
  
  // 直近の現在地（delegateで更新）
  private(set) var userLocation: CLLocation?
  /// 即参照用（未取得なら nil）
  var userCoordinate: CLLocationCoordinate2D? { userLocation?.coordinate }
  
  /// 現在の位置情報権限状態
  @Published private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
  
  /// Always権限が許可されているか
  var hasAlwaysAuthorization: Bool {
    authorizationStatus == .authorizedAlways
  }
  
  // 複数同時要求を束ねるための保留
  private struct PendingRequest {
    let continuation: CheckedContinuation<CLLocationCoordinate2D, Error>
    let timeoutWorkItem: DispatchWorkItem
  }
  private var pendingRequests: [UUID: PendingRequest] = [:]
  
  // 位置情報更新のコールバック
  var onLocationUpdate: ((CLLocationCoordinate2D) -> Void)?
  private var monitoringCount = 0
  
  private override init() {
    super.init()
    manager.delegate = self
    manager.allowsBackgroundLocationUpdates = true
    manager.pausesLocationUpdatesAutomatically = false  // バックグラウンドでも継続
    manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters  // 精度を下げてバッテリー節約
    manager.distanceFilter = 20  // 20m移動したら更新（iOS 18.4対応）
    manager.activityType = .otherNavigation  // ナビゲーション用の最適化
    // Initialize authorization status
    authorizationStatus = manager.authorizationStatus
  }
  
  // 権限リクエスト（BG測位のため Always 推奨）
  func requestAuthorization() {
    manager.requestAlwaysAuthorization()
  }
  
  // 現在地を即時測位して返す（キャッシュが良好ならそれを返す）
  enum LocationError: Error { case notAuthorized, timeout, noLocation }
  
  @MainActor
  func getUserCoordinate(timeout: TimeInterval = 12,
                         desiredAccuracy: CLLocationAccuracy = kCLLocationAccuracyHundredMeters)
  async throws -> CLLocationCoordinate2D
  {
    // The delegate tracks permission changes, including system-wide location denial.
    guard authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse else {
      throw LocationError.notAuthorized
    }
    
    // 新鮮で十分な精度のキャッシュがあれば返す
    if let loc = userLocation,
       Date().timeIntervalSince(loc.timestamp) < 5,
       loc.horizontalAccuracy > 0,
       loc.horizontalAccuracy <= desiredAccuracy {
      return loc.coordinate
    }
    
    manager.desiredAccuracy = desiredAccuracy
    
    return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<CLLocationCoordinate2D, Error>) in
      let id = UUID()
      let timeoutItem = DispatchWorkItem { [weak self] in
        guard let self else { return }
        if let pending = self.pendingRequests.removeValue(forKey: id) {
          pending.continuation.resume(throwing: LocationError.timeout)
        }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)
      
      pendingRequests[id] = PendingRequest(continuation: cont, timeoutWorkItem: timeoutItem)
      manager.requestLocation() // ワンショット測位
    }
  }
  
  /// 現在地のキャッシュ更新だけ行いたいとき
  func refreshUserLocation(desiredAccuracy: CLLocationAccuracy = kCLLocationAccuracyHundredMeters) {
    manager.desiredAccuracy = desiredAccuracy
    manager.requestLocation()
  }
  
  /// 継続的な位置情報監視を開始（バックグラウンドでも動作）
  func startMonitoringLocation() {
    monitoringCount += 1
    guard monitoringCount == 1 else { return }
    manager.startUpdatingLocation()
    print("📍 [LocationManager] Started continuous location monitoring")
  }
  
  /// 継続的な位置情報監視を停止
  func stopMonitoringLocation() {
    monitoringCount = max(0, monitoringCount - 1)
    guard monitoringCount == 0 else { return }
    manager.stopUpdatingLocation()
    onLocationUpdate = nil
    print("🛑 [LocationManager] Stopped continuous location monitoring")
  }
  
  // MARK: - CLLocationManagerDelegate
  
  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    DispatchQueue.main.async {
      self.authorizationStatus = manager.authorizationStatus
    }
  }
  
  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    let best = locations.last ?? manager.location
    
    if let loc = best, loc.horizontalAccuracy > 0 {
      userLocation = loc
      
      // 継続監視中の場合はコールバックを呼ぶ
      if monitoringCount > 0 {
        onLocationUpdate?(loc.coordinate)
      }
      
      // ペンディングを一括解決
      guard !pendingRequests.isEmpty else { return }
      let reqs = pendingRequests
      pendingRequests.removeAll()
      for (_, r) in reqs {
        r.timeoutWorkItem.cancel()
        r.continuation.resume(returning: loc.coordinate)
      }
    } else {
      // 位置が取れなかった場合
      guard !pendingRequests.isEmpty else { return }
      let reqs = pendingRequests
      pendingRequests.removeAll()
      for (_, r) in reqs {
        r.timeoutWorkItem.cancel()
        r.continuation.resume(throwing: LocationError.noLocation)
      }
    }
  }
  
  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    print("Location error:", error)
    guard !pendingRequests.isEmpty else { return }
    let reqs = pendingRequests
    pendingRequests.removeAll()
    // Permission can also be revoked while a fix is in flight.
    let failure: Error = (error as? CLError)?.code == .denied ? LocationError.notAuthorized : error
    for (_, r) in reqs {
      r.timeoutWorkItem.cancel()
      r.continuation.resume(throwing: failure)
    }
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
        return "Puctee has approximate location access. Enable Precise Location in Settings → Apps → Puctee → Location, then retry."
      case .noUpdates:
        return "Your phone hasn’t provided a location yet. Move to an open area and retry."
      case .stale:
        return "Your phone only provided an older location. Move to an open area and retry."
      case .inaccurate(let meters):
        return "Best location accuracy was ±\(meters) m. Check-in needs ±100 m or better. Move to an open area and retry."
      case .network:
        return "Location services couldn’t reach the network. Check your connection and retry."
      case .unavailable(let code):
        return "Your phone couldn’t determine your location (error \(code)). Please retry."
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
