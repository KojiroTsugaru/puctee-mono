import SwiftUI

struct UserProfileTrustStatsView: View {
  @Environment(\.accountManager) private var account
  @Environment(\.trustStatsManager) private var manager
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    switch manager.state(for: account.currentUser?.id) {
    case .idle, .loading:
      ProgressView("Loading your record…").frame(maxWidth: .infinity, minHeight: 96)
    case .failed:
      VStack(spacing: 4) {
        Text("Couldn’t load your record.").foregroundStyle(Color.passageSecondary)
        RetryTrustStats()
      }
      .padding()
      .frame(maxWidth: .infinity)
      .background(Color.passageTicket, in: RoundedRectangle(cornerRadius: 22))
    case .loaded(let stats):
      let value = stats.presentation
      PassageTicket {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 12))
                                          : AnyLayout(HStackLayout(spacing: 4))
        layout {
          metric("Trust score", "\(value.trust)%", accent: true)
          Divider()
          metric("Streak", String(value.streak))
          Divider()
          metric("Late rate", "\(value.late)%")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 24)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("profile.metrics")
      } footer: {
        VStack(alignment: .leading, spacing: 12) {
          if value.streak == 0 {
            Label("No current streak", systemImage: "checkmark.circle")
          } else if value.streak == 1 {
            Label("On time for 1 plan", systemImage: "checkmark.circle")
          } else {
            Label("On time for \(value.streak) plans in a row", systemImage: "checkmark.circle")
          }
          if stats.totalPlans == 1 {
            Label("Late arrivals · \(stats.latePlans) of 1 plan", systemImage: "clock")
          } else {
            Label("Late arrivals · \(stats.latePlans) of \(stats.totalPlans) plans", systemImage: "clock")
          }
        }
        .labelStyle(RecordLabelStyle())
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
      }
    }
  }

  private func metric(_ label: LocalizedStringKey, _ value: String, accent: Bool = false) -> some View {
    let stack = typeSize >= .xxLarge
    let layout = stack ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 5))
    return layout {
      Text(value)
        .font(.largeTitle.bold().monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .foregroundStyle(accent ? Color(.accent) : .passageInk)
      Text(label).font(.subheadline.bold()).foregroundStyle(Color.passageSecondary)
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity, alignment: stack ? .leading : .center)
    .padding(.horizontal, stack ? 10 : 0)
    .accessibilityElement(children: .combine)
  }
}

private struct RecordLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      configuration.icon.foregroundStyle(Color(.accent)).accessibilityHidden(true)
      configuration.title
    }
  }
}
