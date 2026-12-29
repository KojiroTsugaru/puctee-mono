import MapKit
import Observation

/// Selection stays in the picker until the user explicitly accepts both fields.
@MainActor @Observable
final class MeetingPointDraft {
  struct Camera {
    let id = UUID()
    let region: MKCoordinateRegion
  }

  // Initial viewport only. A marker requires a saved location or an explicit choice.
  static let fallback = MKCoordinateRegion(
    center: .init(latitude: 35.681236, longitude: 139.767125),
    span: .init(latitudeDelta: 0.01, longitudeDelta: 0.01)
  )

  var name: String
  private(set) var pin: CLLocationCoordinate2D?
  private(set) var camera: Camera
  @ObservationIgnored private var visible: MKCoordinateRegion
  @ObservationIgnored private var interacted = false

  init(location: Location?) {
    name = location?.name ?? ""
    let saved = location.flatMap { CLLocationCoordinate2DIsValid($0.coordinate) ? $0.coordinate : nil }
    pin = saved
    let region = MKCoordinateRegion(center: saved ?? Self.fallback.center, span: Self.fallback.span)
    camera = Camera(region: region)
    visible = region
  }

  var searchRegion: MKCoordinateRegion { visible }

  var value: Location? {
    guard let pin else { return nil }
    let result = Location(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                          latitude: pin.latitude, longitude: pin.longitude)
    return result.isUsable ? result : nil
  }

  func select(_ location: Location) {
    guard location.isUsable else { return }
    name = location.name
    move(to: location.coordinate, span: Self.fallback.span)
  }

  func move(to coordinate: CLLocationCoordinate2D, span: MKCoordinateSpan? = nil) {
    guard CLLocationCoordinate2DIsValid(coordinate) else { return }
    pin = coordinate
    interacted = true
    focus(center: coordinate, span: span ?? visible.span)
  }

  func placeAtCenter() { move(to: visible.center) }

  func zoom(_ factor: Double) {
    interacted = true
    let span = MKCoordinateSpan(
      latitudeDelta: max(0.0002, min(120, visible.span.latitudeDelta * factor)),
      longitudeDelta: max(0.0002, min(240, visible.span.longitudeDelta * factor))
    )
    focus(center: visible.center, span: span)
  }

  func beginSearch() {
    interacted = true
    camera = Camera(region: visible)
  }

  func mapMoved(_ region: MKCoordinateRegion) { visible = region }
  func beganGesture() { interacted = true }

  private func focus(center: CLLocationCoordinate2D, span: MKCoordinateSpan) {
    visible = .init(center: center, span: span)
    camera = Camera(region: visible)
  }

  /// A one-time authorized fix can position an untouched camera. It never
  /// selects a destination, requests permission or starts a location stream.
  func centerIfAllowed(status: CLAuthorizationStatus,
                       read: () async throws -> CLLocationCoordinate2D) async {
    guard pin == nil, !interacted, status == .authorizedAlways || status == .authorizedWhenInUse,
          let point = try? await read(), !Task.isCancelled, !interacted, pin == nil,
          CLLocationCoordinate2DIsValid(point) else { return }
    focus(center: point, span: Self.fallback.span)
  }
}
