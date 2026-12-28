import SwiftUI
import MapKit

struct PlanEditorLocationPicker: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.planManager) private var plans
  @State private var draft: MeetingPointDraft
  @State private var search = PlaceSearch()
  @FocusState private var searching: Bool
  private let use: (Location) -> Void

  init(location: Location?, use: @escaping (Location) -> Void) {
    _draft = State(initialValue: MeetingPointDraft(location: location))
    self.use = use
  }

  var body: some View {
    @Bindable var draft = draft
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        searchField
        if search.query.isEmpty {
          map
          PassageField(label: "Meeting point", id: "picker.place", value: $draft.name, capitalization: .words)
            .submitLabel(.done)
          history(plans.pastLocations())
        } else {
          PlaceSearchResults(search: search, visits: plans.pastLocations(), selected: draft.value) { place in
            if let place { draft.select(place) }
            else { draft.name = search.query }
            finishSearch()
          } retry: {
            search.search(search.input, near: draft.searchRegion)
          } back: {
            finishSearch()
          }
        }
      }
      .padding(20)
    }
    .scrollDismissesKeyboard(.interactively)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if search.query.isEmpty {
        Button("Use this location") {
          guard let value = draft.value else { return }
          use(value)
          dismiss()
        }
        .buttonStyle(PassageButtonStyle())
        .disabled(draft.value == nil)
        .accessibilityIdentifier("picker.use")
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color.passageCanvas)
        .overlay(alignment: .top) { Divider() }
      }
    }
    .foregroundStyle(Color.passageInk)
    .background(Color.passageCanvas)
    .onDisappear { search.clear() }
    .navigationTitle("Choose location")
    .navigationBarTitleDisplayMode(.inline)
    .task {
      await draft.centerIfAllowed(status: LocationManager.shared.authorizationStatus) {
        try await LocationManager.shared.getUserCoordinate(timeout: 6)
      }
    }
  }

  private func finishSearch() {
    searching = false
    search.clear()
  }

  private var searchField: some View {
    HStack(spacing: 10) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(Color.passageSecondary)
        .accessibilityHidden(true)
      TextField("Search stations or places", text: Binding(
        get: { search.input },
        set: { input in
          if search.query.isEmpty { draft.beginSearch() }
          search.search(input, near: draft.searchRegion)
        }
      ))
      .focused($searching)
      .autocorrectionDisabled()
      .textInputAutocapitalization(.never)
      .submitLabel(.search)
      .onSubmit { searching = false }
      .frame(minHeight: 48)
      .contentShape([.interaction, .accessibility], Rectangle())
      .onTapGesture { searching = true }
      .accessibilityIdentifier("picker.search")
      if !search.input.isEmpty {
        Button(action: finishSearch) {
          Label("Clear search", systemImage: "xmark")
            .labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityIdentifier("picker.clear")
      }
    }
    .padding(.leading, 14)
    .padding(.trailing, 6)
    .background(Color.passageTicket, in: RoundedRectangle(cornerRadius: 15))
    .overlay(RoundedRectangle(cornerRadius: 15)
      .stroke(searching ? Color(.accent) : Color.passageSecondary.opacity(0.35)))
  }

  private var map: some View {
    VStack(alignment: .leading, spacing: 8) {
      CoordinatePickerMap(draft: draft, camera: draft.camera)
        .simultaneousGesture(DragGesture().onChanged { _ in draft.beganGesture() })
        .simultaneousGesture(MagnifyGesture().onChanged { _ in draft.beganGesture() })
        .frame(height: 240)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(alignment: .topTrailing) {
          VStack(spacing: 0) {
            mapButton("Zoom in", image: "plus") { draft.zoom(0.5) }
            Divider().frame(width: 32)
            mapButton("Zoom out", image: "minus") { draft.zoom(2) }
            Divider().frame(width: 32)
            mapButton("Place pin at map center", image: "scope") { draft.placeAtCenter() }
              .accessibilityIdentifier("picker.center")
          }
          .background(Color.passageTicket, in: RoundedRectangle(cornerRadius: 14))
          .shadow(color: .black.opacity(0.08), radius: 3)
          .padding(10)
        }
      if let pin = draft.pin {
        Text("Tap to move the pin. Approximate location")
        Text(verbatim: String(format: "%.6f, %.6f", pin.latitude, pin.longitude))
          .monospacedDigit()
          .accessibilityIdentifier("picker.coordinates")
      } else {
        Text("Tap the map to place a pin.")
      }
    }
    .font(.footnote)
    .foregroundStyle(Color.passageSecondary)
  }

  private func mapButton(_ label: LocalizedStringKey, image: String,
                         action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Label(label, systemImage: image)
        .labelStyle(.iconOnly)
        .font(.headline)
        .foregroundStyle(Color(.accent))
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }
  }

  @ViewBuilder private func history(_ visits: [Plan]) -> some View {
    Text("Past locations")
      .font(.headline)
      .accessibilityAddTraits(.isHeader)
      .accessibilityIdentifier("history.heading")
    if visits.isEmpty {
      Text("Places you’ve met at will appear here after your first meetup.")
        .foregroundStyle(Color.passageSecondary)
        .accessibilityIdentifier("history.empty")
    } else {
      LazyVStack(spacing: 0) {
        ForEach(visits, id: \.id) { visit in
          if visit.id != visits.first?.id { Divider() }
          visitRow(visit)
        }
      }
    }
  }

  private func visitRow(_ visit: Plan) -> some View {
    let selected = draft.value == visit.location
    return Button {
      draft.select(visit.location)
    } label: {
      HStack(spacing: 12) {
        Image(systemName: "clock").foregroundStyle(Color(.accent))
        VStack(alignment: .leading, spacing: 4) {
          Text(visit.location.name).font(.headline)
          Text("\(visit.startTime, format: .dateTime.month().day()) · \(visit.title)")
            .font(.subheadline)
            .foregroundStyle(Color.passageSecondary)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: selected ? "checkmark" : "chevron.right")
          .foregroundStyle(Color(.accent)).accessibilityHidden(true)
      }
      .padding(.vertical, 12)
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("history.\(visit.id)")
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

struct CoordinatePickerMap: UIViewRepresentable {
  let draft: MeetingPointDraft
  let camera: MeetingPointDraft.Camera

  func makeCoordinator() -> Coordinator { Coordinator(draft: draft) }

  func makeUIView(context: Context) -> MKMapView {
    let map = MKMapView()
    map.isRotateEnabled = false
    map.delegate = context.coordinator
    map.accessibilityIdentifier = "picker.map"
    map.addGestureRecognizer(UITapGestureRecognizer(
      target: context.coordinator, action: #selector(Coordinator.handleTap(_:))
    ))
    return map
  }

  func updateUIView(_ map: MKMapView, context: Context) {
    let coordinator = context.coordinator
    guard coordinator.lastCamera != camera.id else { return }
    coordinator.lastCamera = camera.id
    map.setRegion(camera.region, animated: false)
    if let selected = draft.pin {
      coordinator.pin.coordinate = selected
      if !map.annotations.contains(where: { $0 === coordinator.pin }) {
        map.addAnnotation(coordinator.pin)
      }
    }
  }

  @MainActor final class Coordinator: NSObject, MKMapViewDelegate {
    let draft: MeetingPointDraft
    var lastCamera: UUID?
    let pin = MKPointAnnotation()

    init(draft: MeetingPointDraft) { self.draft = draft }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
      guard annotation === pin else { return nil }
      let view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: nil)
      view.markerTintColor = UIColor(resource: .accent)
      view.displayPriority = .required
      return view
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
      draft.mapMoved(mapView.region)
    }

    @objc func handleTap(_ gesture: UITapGestureRecognizer) {
      guard let map = gesture.view as? MKMapView else { return }
      draft.move(to: map.convert(gesture.location(in: map), toCoordinateFrom: map))
    }
  }
}
