import SwiftUI

/// Contextual guidance only. Returning from Settings never enables a plan.
struct LocationAlwaysPermissionModal: View {
  let denied: Bool
  @Environment(\.openURL) private var openURL
  @Environment(\.dismiss) private var dismiss
  @State private var failed = false

  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        Image(systemName: "mappin.and.ellipse")
          .font(.title)
          .foregroundStyle(Color(.accent))
          .frame(width: 60, height: 60)
          .background(Color.passageWash, in: Circle())
          .accessibilityHidden(true)
        Text(denied ? "Allow location access?" : "Share in the background?")
          .font(.title.bold())
          .accessibilityAddTraits(.isHeader)
        Text(denied
             ? "Allow location access in Settings, then turn on sharing for this plan."
             : "Choose Always in Settings to keep sharing with plan participants while using other apps.")
          .foregroundStyle(Color.passageSecondary)
        if failed {
          Text("Open Settings, then choose Apps, Puctee, Location.").foregroundStyle(Color(.accent))
        }
        Button("Open Settings") {
          guard let settings = URL(string: UIApplication.openSettingsURLString) else { return }
          openURL(settings) { opened in
            if opened { dismiss() } else { failed = true }
          }
        }
        .buttonStyle(PassageButtonStyle())
        .accessibilityIdentifier("live.settings")
        Button("Maybe later") { dismiss() }
          .buttonStyle(PassageButtonStyle(.quiet))
          .accessibilityIdentifier("live.later")
      }
      .multilineTextAlignment(.center)
      .foregroundStyle(Color.passageInk)
      .padding(24)
    }
    .background(Color.passageTicket)
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
  }
}
