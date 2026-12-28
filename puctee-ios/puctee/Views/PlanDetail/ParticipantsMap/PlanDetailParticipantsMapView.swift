import SwiftUI
import MapKit

struct PlanDetailParticipantsMapView: View {
  let plan: Plan
  @Environment(\.planManager) private var plans

  var body: some View {
    Group {
      if let manager = plans.getWebsocket(planId: plan.id), manager.start == plan.startTime {
        ParticipantsMap(plan: plan, manager: manager)
          .id(ObjectIdentifier(manager))
      } else {
        ContentUnavailableView {
          Label("Location sharing ended.", systemImage: "map")
            .accessibilityIdentifier("live.unavailable")
        } description: {
          Text("Check plan details for the latest meeting time and participants.")
        }
      }
    }
    .background(Color.passageCanvas.ignoresSafeArea())
    .navigationTitle("Participant map")
    .navigationBarTitleDisplayMode(.inline)
  }
}

struct ParticipantsMap: View {
  let plan: Plan
  let manager: LocationShareWSManager
  @State private var camera: MapCameraPosition
  @State private var focus: Int?
  @State private var meetingPoint: CGPoint?
  @State private var expanded = true
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric private var sheetHeight: CGFloat = 274

  init(plan: Plan, manager: LocationShareWSManager) {
    self.plan = plan
    self.manager = manager
    _camera = State(initialValue: Self.position(plan.location.coordinate))
  }

  var body: some View {
    GeometryReader { geometry in
      let limit = max(122, geometry.size.height * (typeSize.isAccessibilitySize ? 0.68 : 0.57))
      let extra: CGFloat = manager.isSharing || manager.permission == .denied ? 96 : 0
      VStack(spacing: 0) {
        map
        ParticipantsMapSheetContent(plan: plan, manager: manager, expanded: $expanded, focus: $focus)
          .frame(height: min(limit, expanded ? sheetHeight + extra : max(92, sheetHeight * 0.34)))
      }
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: expanded)
      .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 14)
    .onChange(of: focus) { _, _ in recenter() }
    .onChange(of: manager.locations) { _, latest in
      if let focus, latest[focus] == nil { self.focus = nil }
    }
  }

  private var map: some View {
    MapReader { proxy in
      Map(position: $camera, interactionModes: [.pan, .zoom]) {
        ForEach(manager.participants) { person in
          if let point = manager.locations[person.id] {
            Annotation(person.displayName, coordinate: point.coordinate) {
              Button { focus = person.id } label: {
                ParticipantsMapAnnotationItem(user: person, selected: focus == person.id)
              }
              .buttonStyle(.plain)
              .accessibilityIdentifier("live.marker.\(person.id)")
            }
            .annotationTitles(.hidden)
          }
        }
      }
      .mapStyle(.standard(pointsOfInterest: .excludingAll))
      .onMapCameraChange(frequency: .continuous) { _ in
        meetingPoint = proxy.convert(plan.location.coordinate, to: .local)
      }
      .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
        meetingPoint = proxy.convert(plan.location.coordinate, to: .local)
      }
      .overlay {
        // Native annotations may disappear at a valid coordinate such as
        // the origin. Project the destination as the viewport moves.
        GeometryReader { frame in
          if focus == nil && !camera.positionedByUser {
            // During panel animation the proxy can still report the previous
            // viewport size. The programmatic camera centers the saved pin.
            destination(at: CGPoint(x: frame.size.width / 2, y: frame.size.height / 2))
          } else if let point = meetingPoint {
            destination(at: point)
          }
        }
        .allowsHitTesting(false)
      }
      .clipped()
    }
    .overlay(alignment: .topTrailing) {
      Button {
        focus = nil
        recenter()
      } label: {
        Image(systemName: "scope")
          .font(.title3.bold())
          .frame(width: 46, height: 46)
          .background(Color.passageTicket, in: Circle())
          .foregroundStyle(Color.passageInk)
      }
      .accessibilityLabel("Center on meeting point")
      .accessibilityIdentifier("live.destination")
      .padding(12)
    }
  }

  private func destination(at point: CGPoint) -> some View {
    VStack(spacing: 5) {
      Text(verbatim: plan.location.name)
        .font(.subheadline.bold())
        .lineLimit(2).multilineTextAlignment(.center)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .foregroundStyle(Color.passageCanvas)
        .background(Color.passageInk, in: RoundedRectangle(cornerRadius: 9))
        .frame(maxWidth: 185)
      PassagePin()
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Text(verbatim: plan.location.name))
    .accessibilityIdentifier("live.pin")
    .visualEffect { view, geometry in view.offset(y: -geometry.size.height / 2) }
    .position(point)
  }

  private func recenter() {
    let center = focus.flatMap { manager.locations[$0]?.coordinate } ?? plan.location.coordinate
    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
      camera = Self.position(center)
    }
  }

  private static func position(_ coordinate: CLLocationCoordinate2D) -> MapCameraPosition {
    .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 780, longitudinalMeters: 780))
  }
}
