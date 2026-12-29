import CoreLocation
import SwiftUI
import Testing
@testable import puctee

private final class LiveFixes: CLLocationManager {
  var status: CLAuthorizationStatus = .notDetermined
  var requests = 0
  var samples = 0
  var starts = 0
  var stops = 0
  var automatic = true
  override var authorizationStatus: CLAuthorizationStatus { status }
  override func requestWhenInUseAuthorization() { requests += 1 }
  override func requestAlwaysAuthorization() { Issue.record("No implicit upgrade") }
  override func startUpdatingLocation() { starts += 1 }
  override func stopUpdatingLocation() { stops += 1 }
  override func requestLocation() {
    samples += 1
    if automatic { supply() }
  }

  func supply(age: TimeInterval = 0) {
    let point = CLLocation(coordinate: .init(latitude: 0, longitude: 0), altitude: 0, horizontalAccuracy: 10,
                           verticalAccuracy: 1, timestamp: Date() - age)
    delegate?.locationManager?(self, didUpdateLocations: [point])
  }

  func change(_ next: CLAuthorizationStatus) {
    status = next
    delegate?.locationManagerDidChangeAuthorization?(self)
  }
}

@MainActor struct LiveMapConsentTests {
  private let start = Date(timeIntervalSince1970: 3_000_000_000)
  private let viewer = User(id: 1, email: "", displayName: "Alex", username: "alex")
  private let peer = User(id: 2, email: "", displayName: "Sam", username: "sam")
  private let other = User(id: 3, email: "", displayName: "Kai", username: "kai")

  private func plan(_ time: Date, status: Plan.Status = .upcoming, members: [User]? = nil) -> Plan {
    Plan(hostId: viewer.id, id: 3, title: "Brunch", startTime: time, status: status,
         location: .init(name: "West Gate", latitude: 0, longitude: 0),
         createdAt: Date(), updatedAt: nil, participants: members ?? [viewer, peer], penalties: nil)
  }

  private func signedIn() -> AccountManager {
    let owner = AccountManager()
    owner.currentUser = viewer
    return owner
  }

  private func marker(_ member: User, expiry: Date = Date() + 20) -> LocationShare {
    LocationShare(id: nil, planId: 3, userId: member.id, displayName: member.displayName,
                  profileImageUrl: nil, latitude: 0, longitude: 0,
                  createdAt: nil, updatedAt: nil, expiresAt: expiry.timeIntervalSince1970)
  }

  private func eventually(_ ready: () -> Bool) async throws {
    for _ in 0..<100 where !ready() { try await Task.sleep(for: .milliseconds(10)) }
    try #require(ready())
  }

  @Test func exactWindowAndAccountChanges() throws {
    var now = start - 901
    let account = signedIn()
    let coordinator = LocationShareWSCoordinator(accountManager: account, now: { now })
    coordinator.updatePlans([plan(start)])
    #expect(coordinator.getWebsocket(planId: 3) == nil && coordinator.nextBoundary == start - 900)
    now = start - 900
    coordinator.reconcile()
    let session = try #require(coordinator.getWebsocket(planId: 3))
    #expect(!session.isSharing && coordinator.nextBoundary == start)
    now = start - 1
    coordinator.reconcile()
    #expect(coordinator.getWebsocket(planId: 3) === session)
    now = start
    coordinator.reconcile()
    #expect(coordinator.getWebsocket(planId: 3) == nil && coordinator.nextBoundary == nil)
    #expect(session.connection == .closed)
    now = start - 30
    for item in [plan(start, members: [viewer]), plan(start, members: [viewer, viewer]),
                 plan(start, members: [peer, other]), plan(start, status: .ongoing),
                 plan(start, status: .completed), plan(start, status: .cancelled)] {
      coordinator.updatePlans([item])
      #expect(coordinator.getWebsocket(planId: 3) == nil && coordinator.nextBoundary == nil)
    }
    coordinator.updatePlans([plan(start, members: [viewer])])
    coordinator.updatePlan(plan(start))
    let before = try #require(coordinator.getWebsocket(planId: 3))
    before.receive([marker(peer, expiry: start)])
    #expect(before.locations.count == 1)
    coordinator.updatePlan(plan(start + 10))
    let after = try #require(coordinator.getWebsocket(planId: 3))
    #expect(before !== after && before.connection == .closed && before.locations.isEmpty)
    #expect(after.start == start + 10 && !after.isSharing)
    account.currentUser = peer
    coordinator.reconcile()
    #expect(coordinator.getWebsocket(planId: 3) == nil && after.connection == .closed)
    coordinator.updatePlans([plan(start)])
    let next = try #require(coordinator.getWebsocket(planId: 3))
    #expect(next.userId == peer.id)
    coordinator.updatePlans([])
    #expect(next.connection == .closed)
    coordinator.updatePlans([plan(start)])
    account.currentUser = nil
    coordinator.reconcile()
    #expect(coordinator.getWebsocket(planId: 3) == nil)
  }

  @Test func orderedMarkersExpireAndDisappearOnBlockOrDisconnect() async throws {
    let account = signedIn()
    let source = LiveFixes()
    let manager = LocationShareWSManager(plan: plan(Date() + 100), userId: 1, account: account,
                                         source: LocationManager(manager: source))
    manager.receive([])
    #expect(manager.connection == .live && manager.locations.isEmpty)
    manager.receive([marker(peer), marker(peer), marker(viewer), marker(other)])
    #expect(manager.locations.count == 1 && manager.locations[2] != nil)
    manager.receive([]) // Snapshot following a block.
    #expect(manager.locations.isEmpty)
    manager.receive([marker(peer, expiry: Date() + 0.1)])
    #expect(manager.locations.count == 1)
    try await eventually { manager.locations.isEmpty }
    manager.receive([marker(peer)])
    manager.lostConnection()
    #expect(manager.connection == .offline && manager.locations.isEmpty)
    manager.receive([marker(peer)])
    manager.updateMembers([viewer, other])
    #expect(manager.locations.isEmpty)
    manager.disconnect()
    manager.receive([marker(other)])
    #expect(manager.locations.isEmpty)
    #expect(source.starts == 0 && source.samples == 0 && source.requests == 0 && source.stops == 0)
  }

  @Test func blockedPeerDisappearsBeforeNextSnapshotWithoutRemovingMembership() throws {
    let account = signedIn()
    let coordinator = LocationShareWSCoordinator(accountManager: account, now: { self.start - 30 })
    coordinator.updatePlans([plan(start, members: [viewer, peer, other])])
    let manager = try #require(coordinator.getWebsocket(planId: 3))
    let snapshot = [marker(peer, expiry: start), marker(other, expiry: start)]
    manager.receive(snapshot)
    #expect(manager.locations.count == 2)
    coordinator.blockChanged(peer: peer.id, blocked: true)
    #expect(manager.locations[peer.id] == nil && manager.locations[other.id] != nil)
    manager.receive(snapshot)
    #expect(manager.locations[peer.id] == nil && manager.participants.count == 3)
    coordinator.blockChanged(peer: peer.id, blocked: false)
    #expect(manager.locations[peer.id] == nil)
    manager.receive(snapshot)
    #expect(manager.locations.count == 2)
    account.currentUser = other
    coordinator.updatePlans([])
    #expect(manager.connection == .closed && manager.locations.isEmpty && !manager.isSharing)
  }

  @Test func deniedOrRestrictedCannotTurnOnAfterASettingsChange() {
    for status in [CLAuthorizationStatus.denied, .restricted] {
      let account = signedIn()
      let source = LiveFixes()
      let manager = LocationShareWSManager(plan: plan(Date() + 300), userId: 1, account: account,
                                           source: LocationManager(manager: source))
      manager.receive([])
      manager.setSharing(true)
      #expect(source.requests == 1 && source.starts == 0 && manager.requesting)
      source.change(status)
      #expect(!manager.requesting && !manager.isSharing)
      manager.setSharing(true)
      source.change(.authorizedAlways)
      #expect(!manager.isSharing && source.samples == 0 && source.starts == 0)
      manager.disconnect()
    }
  }

  @Test func switchingOffStopsPublicationAndWithdrawsOnce() async throws {
    let time = Date() + 300
    let account = signedIn()
    let device = LiveFixes()
    var methods: [String] = []
    let manager = LocationShareWSManager(plan: plan(time), userId: 1, account: account,
                                         source: LocationManager(manager: device),
                                         request: WebsocketClient.prepare) { request in
      let method = try #require(request.httpMethod)
      #expect(request.url?.query == nil)
      #expect(request.value(forHTTPHeaderField: "X-Plan-Start") == String(Int(time.timeIntervalSince1970)))
      if method == "PUT" {
        let bytes = try #require(request.httpBody)
        let sample = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(Set(sample.keys) == ["latitude", "longitude", "consent", "sampled_at"])
        #expect(sample["consent"] as? Bool == true)
      } else { #expect(method == "DELETE" && request.httpBody == nil) }
      methods.append(method)
      return 204
    }
    manager.receive([marker(peer)])
    #expect(!manager.isSharing && methods.isEmpty && device.requests == 0)
    manager.setSharing(true)
    manager.setSharing(true)
    #expect(device.requests == 1 && !manager.isSharing)
    device.change(.authorizedWhenInUse)
    try await eventually { methods == ["PUT"] }
    #expect(manager.isSharing && device.starts == 1)
    manager.setSharing(false)
    manager.setSharing(false)
    try await eventually { methods == ["PUT", "DELETE"] }
    #expect(!manager.isSharing && device.stops == 1)
    manager.disconnect()
  }

  @Test func canceledFixAndOldSessionNeverPublish() async throws {
    for stop in ["off", "signOut", "background", "denied", "disconnect"] {
      let account = signedIn()
      let device = LiveFixes()
      device.status = .authorizedWhenInUse
      device.automatic = false
      var sent = false
      let manager = LocationShareWSManager(plan: plan(Date() + 300), userId: 1, account: account,
                                           source: LocationManager(manager: device),
                                           request: WebsocketClient.prepare) { request in
        if request.httpMethod == "PUT" { sent = true }
        return 204
      }
      manager.receive([])
      manager.setSharing(true)
      try await eventually { device.samples == 1 }
      switch stop {
      case "off": manager.setSharing(false)
      case "signOut": account.currentUser = nil
      case "background": manager.backgroundChanged(true)
      case "denied": device.change(.denied)
      default: manager.disconnect()
      }
      device.supply()
      try await Task.sleep(for: .milliseconds(20))
      #expect(!sent)
      #expect(!manager.canShare || !manager.isSharing)
      manager.disconnect()
      #expect(device.stops == 1 && !manager.isSharing)
    }
  }

  @Test func emptyFocusedAndPermissionPanelsDoNotRequestLocation() throws {
    let account = signedIn()
    let device = LiveFixes()
    let item = plan(Date() + 300)
    let manager = LocationShareWSManager(plan: item, userId: 1, account: account,
                                         source: LocationManager(manager: device))
    manager.receive([])
    try recordScreen(ParticipantsMapSheetContent(plan: item, manager: manager, expanded: .constant(true),
                                             focus: .constant(nil)),
                     named: "map-empty", scheme: .light, size: CGSize(width: 353, height: 360))
    manager.receive([marker(peer)])
    try recordScreen(ParticipantsMapSheetContent(plan: item, manager: manager, expanded: .constant(true),
                                             focus: .constant(peer.id))
                       .environment(\.dynamicTypeSize, .xxxLarge).environment(\.locale, Locale(identifier: "ja")),
                     named: "map-focus-ja", scheme: .dark, size: CGSize(width: 335, height: 425))
    device.change(.denied)
    try recordScreen(LocationAlwaysPermissionModal(denied: true), named: "map-settings", scheme: .light,
                     size: CGSize(width: 375, height: 480))
    try recordScreen(LocationAlwaysPermissionModal(denied: false)
                       .environment(\.dynamicTypeSize, .xxxLarge).environment(\.locale, Locale(identifier: "ja")),
                     named: "map-background-ja", scheme: .dark, size: CGSize(width: 375, height: 600))
    #expect(!manager.isSharing && device.starts == 0 && device.requests == 0 && device.samples == 0)
    manager.disconnect()
  }

  @Test func backgroundRequiresAlwaysAndServerDenialEndsMonitoring() async throws {
    let account = signedIn()
    let device = LiveFixes()
    device.status = .authorizedAlways
    let manager = LocationShareWSManager(plan: plan(Date() + 300), userId: 1, account: account,
                                         source: LocationManager(manager: device),
                                         request: WebsocketClient.prepare) { _ in 403 }
    manager.receive([])
    manager.setSharing(true)
    manager.backgroundChanged(true)
    #expect(manager.isSharing && manager.canShare)
    try await eventually { manager.connection == .closed }
    #expect(!manager.isSharing && device.stops == 1)
  }
}
