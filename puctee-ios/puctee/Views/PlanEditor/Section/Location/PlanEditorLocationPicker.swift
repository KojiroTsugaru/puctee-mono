import SwiftUI
import MapKit

struct PlanEditorLocationPicker: View {
  @Environment(\.dismiss) private var dismiss
  @State private var selected: CLLocationCoordinate2D?
  @State private var userCenter: CLLocationCoordinate2D?
  private let use: (CLLocationCoordinate2D) -> Void

  static let fallback = MKCoordinateRegion(
    center: .init(latitude: 35.681236, longitude: 139.767125),
    span: .init(latitudeDelta: 0.01, longitudeDelta: 0.01)
  )

  init(coordinate: CLLocationCoordinate2D?, use: @escaping (CLLocationCoordinate2D) -> Void) {
    _selected = State(initialValue: coordinate.flatMap { CLLocationCoordinate2DIsValid($0) ? $0 : nil })
    self.use = use
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      CoordinatePickerMap(selected: $selected, center: selected ?? userCenter ?? Self.fallback.center)
        .clipShape(RoundedRectangle(cornerRadius: 16))
      Text("Tap the map to place a pin.")
        .foregroundStyle(Color.passageSecondary)
      Button("Use this location") {
        guard let selected, CLLocationCoordinate2DIsValid(selected) else { return }
        use(selected)
        dismiss()
      }
      .buttonStyle(PassageButtonStyle())
      .disabled(selected == nil)
      .accessibilityIdentifier("picker.use")
    }
    .padding(20)
    .background(Color.passageCanvas)
    .navigationTitle("Choose location")
    .navigationBarTitleDisplayMode(.inline)
    .task {
      if selected == nil, let fix = try? await LocationManager.shared.getUserCoordinate(),
         !Task.isCancelled, selected == nil, CLLocationCoordinate2DIsValid(fix) {
        userCenter = fix
      }
    }
  }
}

struct CoordinatePickerMap: UIViewRepresentable {
  @Binding var selected: CLLocationCoordinate2D?
  let center: CLLocationCoordinate2D

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeUIView(context: Context) -> MKMapView {
    let map = MKMapView()
    map.isRotateEnabled = false
    map.accessibilityIdentifier = "picker.map"
    map.addGestureRecognizer(UITapGestureRecognizer(
      target: context.coordinator, action: #selector(Coordinator.handleTap(_:))
    ))
    return map
  }

  func updateUIView(_ map: MKMapView, context: Context) {
    let coordinator = context.coordinator
    coordinator.parent = self
    if coordinator.camera?.latitude != center.latitude || coordinator.camera?.longitude != center.longitude {
      let span = coordinator.camera == nil ? PlanEditorLocationPicker.fallback.span : map.region.span
      map.setRegion(.init(center: center, span: span), animated: false)
      coordinator.camera = center
    }
    if let selected {
      if coordinator.pin == nil {
        let pin = MKPointAnnotation()
        pin.coordinate = selected
        map.addAnnotation(pin)
        coordinator.pin = pin
      } else {
        coordinator.pin?.coordinate = selected
      }
    } else if let pin = coordinator.pin {
      map.removeAnnotation(pin)
      coordinator.pin = nil
    }
  }

  @MainActor final class Coordinator: NSObject {
    var parent: CoordinatePickerMap
    var camera: CLLocationCoordinate2D?
    var pin: MKPointAnnotation?
    init(_ parent: CoordinatePickerMap) { self.parent = parent }

    @objc func handleTap(_ gesture: UITapGestureRecognizer) {
      guard let map = gesture.view as? MKMapView else { return }
      let coordinate = map.convert(gesture.location(in: map), toCoordinateFrom: map)
      if CLLocationCoordinate2DIsValid(coordinate) { parent.selected = coordinate }
    }
  }
}
