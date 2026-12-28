import SwiftUI
import MapKit

struct PlanEditorLocationSection: View {
  @Bindable var vm: PlanEditorViewModel

  var body: some View {
    NavigationLink {
      PlanEditorLocationPicker(coordinate: vm.selectedCoordinates) { vm.selectedCoordinates = $0 }
    } label: {
      VStack(spacing: 0) {
        if let point = vm.selectedCoordinates, CLLocationCoordinate2DIsValid(point) {
          MeetingPointPreview(coordinate: point)
        } else {
          Map(position: .constant(.region(PlanEditorLocationPicker.fallback)), interactionModes: [])
            .mapControlVisibility(.hidden)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .frame(height: 96)
        }
        HStack(spacing: 10) {
          Image(systemName: "mappin.and.ellipse").foregroundStyle(Color(.accent))
          Text(vm.selectedCoordinates == nil ? "Choose a meeting point" : "Change pin")
            .multilineTextAlignment(.leading)
            .font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "chevron.right").foregroundStyle(Color(.accent))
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
    PassageField(label: "Meeting point", id: "editor.place", value: $vm.locationNameText, capitalization: .words)
      .submitLabel(.done)
    if let error = vm.locationError { EditorError(error, id: "editor.locationError") }
  }
}
