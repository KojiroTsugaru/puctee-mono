import SwiftUI

struct ParticipantsMapSheetContent: View {
  let plan: Plan
  let manager: LocationShareWSManager
  @Binding var expanded: Bool
  @Binding var focus: Int?
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var showPermission = false

  private var people: [User] {
    manager.participants.filter { manager.locations[$0.id] != nil }
  }

  private var name: String {
    people.first { $0.id == focus }?.displayName ?? plan.location.name
  }

  var body: some View {
    VStack(spacing: 0) {
      Button { expanded.toggle() } label: {
        Capsule()
          .fill(Color.passageSecondary.opacity(0.38))
          .frame(width: 44, height: 5)
          .frame(maxWidth: .infinity, minHeight: 48)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(expanded ? "Collapse map controls" : "Expand map controls")
      .accessibilityIdentifier("live.disclosure")
      .simultaneousGesture(DragGesture(minimumDistance: 12).onEnded { value in
        if abs(value.translation.height) > 12 { expanded = value.translation.height < 0 }
      })
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          Text(verbatim: name)
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("live.name")
          if expanded {
            Text("Location sharing ends at \(plan.startTime, format: .dateTime.hour().minute())")
              .font(.subheadline.monospacedDigit())
              .foregroundStyle(Color.passageSecondary)
              .accessibilityIdentifier("live.end")
            Divider()
            Toggle("Share my location", isOn: Binding(
              get: { manager.isSharing || manager.requesting },
              set: { manager.setSharing($0) }
            ))
            .disabled(!manager.isSharing && (manager.connection != .live ||
                      manager.permission == .restricted || manager.permission == .denied))
            .tint(Color.passageSuccess)
            .frame(minHeight: 44)
            .accessibilityHint("Share only with participants in this plan until it starts.")
            .accessibilityIdentifier("live.share")
            permission
            if manager.sampleFailed {
              Text("Can’t update your position. Retrying…")
                .font(.subheadline)
                .foregroundStyle(Color(.accent))
            }
            Divider()
            status
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.bottom, 16)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .foregroundStyle(Color.passageInk)
    .background(Color.passageTicket)
    .sheet(isPresented: $showPermission) {
      LocationAlwaysPermissionModal(denied: manager.permission == .denied)
    }
  }

  @ViewBuilder private var permission: some View {
    if manager.permission == .restricted {
      Text("Location access is restricted on this device.")
        .font(.subheadline).foregroundStyle(Color.passageSecondary)
    } else if manager.permission == .denied {
      Button("Allow location access?") { showPermission = true }
        .buttonStyle(PassageButtonStyle(.secondary))
        .accessibilityIdentifier("live.permission")
    } else if manager.permission == .authorizedWhenInUse && manager.isSharing {
      Text("Sharing stops when you leave Puctee.")
        .font(.subheadline).foregroundStyle(Color.passageSecondary)
      Button("Share in the background?") { showPermission = true }
        .buttonStyle(PassageButtonStyle(.secondary))
        .accessibilityIdentifier("live.background")
    } else if manager.permission == .authorizedAlways && manager.isSharing {
      Text("Sharing continues while you use other apps.")
        .font(.subheadline).foregroundStyle(Color.passageSecondary)
    }
  }

  @ViewBuilder private var status: some View {
    switch manager.connection {
    case .offline:
      let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                        : AnyLayout(HStackLayout(spacing: 8))
      layout {
        Text("Live locations unavailable. Reconnecting…")
          .font(.subheadline).foregroundStyle(Color.passageSecondary)
        Button { manager.retryConnection() } label: {
          Text("Retry").font(.headline)
            .frame(minWidth: 60, minHeight: 44).contentShape(Rectangle())
        }
        .foregroundStyle(Color(.accent))
        .accessibilityIdentifier("live.retry")
      }
    case .connecting:
      ProgressView("Connecting…")
    case .closed:
      Text("Location sharing ended.")
    case .live:
      if people.isEmpty {
        Text("No one else is sharing yet.")
          .font(.subheadline)
          .foregroundStyle(Color.passageSecondary)
          .accessibilityIdentifier("live.empty")
      } else {
        ScrollView(.horizontal) {
          HStack(alignment: .top, spacing: 12) {
            ForEach(people) { person in
              Button { focus = person.id } label: {
                ParticipantsMapAnnotationItem(user: person, selected: focus == person.id)
              }
              .buttonStyle(.plain)
              .accessibilityIdentifier("live.peer.\(person.id)")
            }
          }
          .padding(.vertical, 3)
        }
      }
    }
  }
}
