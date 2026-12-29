import SwiftUI
import MapKit

struct PlanEditorLocationSection: View {
  let vm: PlanEditorViewModel
  @State private var pickerSession: UUID?

  var body: some View {
    Button { pickerSession = UUID() } label: {
      VStack(spacing: 0) {
        if let place = vm.location, place.isUsable {
          MeetingPointPreview(coordinate: place.coordinate)
        } else {
          Map(position: .constant(.region(MeetingPointDraft.fallback)), interactionModes: [])
            .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll, showsTraffic: false))
            .mapControlVisibility(.hidden)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .frame(height: 96)
        }
        HStack(spacing: 10) {
          Image(systemName: "mappin.and.ellipse").dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .foregroundStyle(Color(.accent)).accessibilityHidden(true)
          Group {
            if let place = vm.location, place.isUsable { Text(place.name) }
            else { Text("Choose a meeting point") }
          }
          .multilineTextAlignment(.leading)
          .font(.headline)
          .frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "chevron.right").dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .foregroundStyle(Color(.accent)).accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 46)
      }
      .contentShape(Rectangle())
      .clipShape(RoundedRectangle(cornerRadius: 14))
      .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.passageSecondary.opacity(0.3)))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("editor.location")
    .accessibilityHint("Choose location")
    .navigationDestination(item: $pickerSession) { session in
      // A popped picker must not reuse its discarded reference-type draft.
      PlanEditorLocationPicker(location: vm.location) { vm.location = $0 }.id(session)
    }
    if let error = vm.locationError { EditorError(error, id: "editor.locationError") }
  }
}
