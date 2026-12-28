import SwiftUI

struct ArrivalTrustStatsPage: View {
  let result: LocationCheckResponse
  let onBack: () -> Void
  let onDone: () -> Void
  @Environment(\.trustStatsManager) private var manager
  @Environment(\.accountManager) private var account
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let previous = Int(result.prevTrustLevel.rounded())
    let delta = Int(result.newTrustLevel.rounded()) - previous
    let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
    VStack(spacing: 16) {
      Text("Trust progress").font(.title.bold()).accessibilityAddTraits(.isHeader)
      TrustLevelRingView(previous: result.prevTrustLevel, current: result.newTrustLevel)
      let change = delta.formatted(.number.sign(strategy: .always(includingZero: false)))
      if abs(delta) == 1 {
        Text("\(change) point").font(.title3.bold())
      } else {
        Text("\(change) points").font(.title3.bold())
      }
      Text("Previous trust score · \(previous)%")
        .foregroundStyle(Color.passageSecondary)
        .accessibilityIdentifier("arrival.previous")
      switch manager.state(for: account.currentUser?.id) {
      case .loading: ProgressView("Updating your record…")
      case .failed: RetryTrustStats()
      case .idle, .loaded: EmptyView()
      }
      layout {
        Button("Back", action: onBack)
          .buttonStyle(PassageButtonStyle(.secondary))
          .accessibilityIdentifier("arrival.back")
        Button("Done", action: onDone)
          .buttonStyle(PassageButtonStyle())
          .accessibilityIdentifier("arrival.done")
      }
    }
  }
}
