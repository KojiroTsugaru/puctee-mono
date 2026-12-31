import SwiftUI
import MapKit

/// All route entry points use the saved destination. There is no origin
/// parameter or need to request the viewer's location.
struct DrivingDirections {
  let coordinate: CLLocationCoordinate2D

  func destination(googleInstalled: (URL) -> Bool) -> URL? {
    guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
    let pin = "\(coordinate.latitude),\(coordinate.longitude)"
    if let google = URL(string: "comgooglemaps://?daddr=\(pin)&directionsmode=driving"),
       googleInstalled(google) { return google }
    return URL(string: "https://maps.apple.com/?daddr=\(pin)&dirflg=d")
  }
}

struct RouteButton: View {
  let location: Location
  @Environment(\.openURL) private var openURL
  @State private var failed = false

  var body: some View {
    Button {
      let directions = DrivingDirections(coordinate: location.coordinate)
      guard let url = directions.destination(googleInstalled: UIApplication.shared.canOpenURL) else {
        failed = true
        return
      }
      openURL(url) { accepted in failed = !accepted }
    } label: {
      Label("Route", systemImage: "arrow.triangle.turn.up.right.diamond")
        .font(.subheadline.bold())
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .foregroundStyle(Color(.accent))
        .background(Color.passageWash, in: RoundedRectangle(cornerRadius: 14))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("plan.route")
    .alert("Couldn’t open Maps", isPresented: $failed) {
      Button("OK", role: .cancel) {}
    }
  }
}

/// Map imagery is supplementary. Callers always present the saved name as text.
struct MeetingPointPreview: View {
  let coordinate: CLLocationCoordinate2D

  var region: MKCoordinateRegion {
    .init(center: coordinate, span: .init(latitudeDelta: 0.003, longitudeDelta: 0.003))
  }

  var body: some View {
    // MapKit can suppress annotations at the origin. The fixed camera is
    // always centered on the saved point, even before tiles are available.
    Map(position: .constant(.region(region)), interactionModes: [])
      .id([coordinate.latitude, coordinate.longitude])
      .overlay { PassagePin().offset(y: -19) }
      .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll, showsTraffic: false))
      .mapControlVisibility(.hidden)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
      .frame(height: 112)
  }
}

struct PlanTicket: View {
  let plan: Plan
  var opensDetail = false
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.locale) private var locale
  @State private var cityAndRegion: String?

  var body: some View {
    PassageTicket {
      if opensDetail {
        NavigationLink { PlanDetailView(plan: plan) } label: { lead }
          .buttonStyle(.plain)
          .accessibilityLabel(Text("\(plan.location.name), \(dateDescription), \(plan.title), \(plan.participants.count) participants"))
          .accessibilityHint("Plan details")
          .accessibilityValue(Text(cityAndRegion ?? ""))
          .accessibilityIdentifier("schedule.ticket")
      } else {
        lead
      }
    } footer: {
      let layout = typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        : AnyLayout(HStackLayout(spacing: 10))
      layout {
        if opensDetail {
          NavigationLink { PlanDetailView(plan: plan) } label: { title }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        } else {
          title
        }
        if plan.canRoute {
          RouteButton(location: plan.location).fixedSize()
        }
      }
      .padding(.vertical, 12)
      .padding(.horizontal, 18)
    }
    .task(id: plan.location) {
      cityAndRegion = nil
      let address = try? await destinationAddress()
      guard !Task.isCancelled else { return }
      cityAndRegion = address
    }
  }

  private func destinationAddress() async throws -> String? {
    let point = CLLocation(latitude: plan.location.latitude, longitude: plan.location.longitude)
    if #available(iOS 26, *) {
      guard let request = MKReverseGeocodingRequest(location: point) else { return nil }
      request.preferredLocale = locale
      let item = try await request.mapItems.first
      return item?.addressRepresentations?.cityWithContext(.short)
    } else {
      let place = try await CLGeocoder().reverseGeocodeLocation(point, preferredLocale: locale).first
      let city = place?.locality
      let region = place?.administrativeArea
      if city == region { return city }
      return [city, region].compactMap { $0 }.joined(separator: ", ")
    }
  }

  private var dateDescription: String {
    formattedDateText(from: plan.startTime, locale: locale)
  }

  private var lead: some View {
    VStack(spacing: 0) {
      MeetingPointPreview(coordinate: plan.location.coordinate)
      let layout = typeSize >= .xxLarge
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
        : AnyLayout(HStackLayout(alignment: .bottom, spacing: 12))
      layout {
        VStack(alignment: .leading, spacing: 4) {
          if let cityAndRegion, !cityAndRegion.isEmpty {
            Text(cityAndRegion)
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(Color.passageSecondary)
          }
          Text(plan.location.name)
            .font(.title2.bold())
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        VStack(alignment: typeSize >= .xxLarge ? .leading : .trailing, spacing: 4) {
          Text(plan.startTime, format: .dateTime.weekday().month(.abbreviated).day())
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.passageSecondary)
          Text(plan.startTime, format: .dateTime.hour().minute())
            .font(.title.bold().monospacedDigit())
            .foregroundStyle(Color(.accent))
        }
        .layoutPriority(1)
      }
      .padding(18)
    }
    .frame(maxWidth: .infinity)
    .contentShape(Rectangle())
  }

  private var title: some View {
    let layout = typeSize >= .xxLarge
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(spacing: 10))
    return layout {
      if opensDetail && !plan.participants.isEmpty {
        ParticipantsStackView(for: plan.participants).accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(plan.title).font(.headline).fixedSize(horizontal: false, vertical: true)
        if !plan.canRoute { PlanStatusLabel(plan: plan) }
      }
    }
    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    .contentShape(Rectangle())
  }
}
