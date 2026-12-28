import SwiftUI

struct PlaceSearchResults: View {
  let search: PlaceSearch
  let visits: [Plan]
  let selected: Location?
  let choose: (Location?) -> Void
  let retry: () -> Void
  let back: () -> Void
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let matches = search.matches(in: visits)
    VStack(alignment: .leading, spacing: 8) {
      Text("Search results").font(.headline).accessibilityAddTraits(.isHeader)
      switch search.state {
      case .loading:
        ProgressView("Searching places…").accessibilityIdentifier("picker.loading")
      case .unavailable:
        Text("Place search is unavailable. Use a past location or return to the map.")
          .font(.subheadline).foregroundStyle(Color.passageSecondary)
          .accessibilityIdentifier("picker.offline")
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                                  : AnyLayout(HStackLayout(spacing: 22))
        layout {
          Button("Retry", action: retry)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityIdentifier("picker.retry")
          Button("Back to map", action: back)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityIdentifier("picker.back")
        }
        .font(.headline)
        .foregroundStyle(Color(.accent))
      case .loaded where matches.isEmpty:
        Text("No places found").foregroundStyle(Color.passageSecondary)
          .accessibilityIdentifier("picker.none")
      case .idle, .loaded: EmptyView()
      }
      VStack(spacing: 0) {
        ForEach(matches) { place in
          Button {
            choose(place.location)
          } label: {
            HStack(spacing: 12) {
              Image(systemName: place.saved ? "clock" : "mappin.and.ellipse")
                .foregroundStyle(Color(.accent)).accessibilityHidden(true)
              VStack(alignment: .leading, spacing: 4) {
                Text(place.location.name).font(.headline)
                if let detail = place.detail, !detail.isEmpty {
                  Text(detail).font(.subheadline).foregroundStyle(Color.passageSecondary)
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              Image(systemName: selected == place.location ? "checkmark" : "chevron.right")
                .foregroundStyle(Color(.accent)).accessibilityHidden(true)
            }
            .padding(.vertical, 12)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
          }
          .accessibilityIdentifier(place.saved ? "picker.saved" : "picker.result")
          .accessibilityAddTraits(selected == place.location ? .isSelected : [])
          Divider()
        }
        Button { choose(nil) } label: {
          HStack(spacing: 12) {
            Image(systemName: "plus").foregroundStyle(Color(.accent)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
              Text(search.query).font(.headline)
              Text("Use as a custom pin label").font(.subheadline).foregroundStyle(Color.passageSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .padding(.vertical, 12)
          .frame(minHeight: 44)
          .contentShape(Rectangle())
        }
        .accessibilityIdentifier("picker.custom")
      }
      .buttonStyle(.plain)
      .multilineTextAlignment(.leading)
    }
  }
}
