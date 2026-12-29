import SwiftUI

struct HomeTrustStatsCardView: View {
  let openProfile: () -> Void
  @Environment(\.trustStatsManager) private var manager
  @Environment(\.accountManager) private var account

  var body: some View {
    switch manager.state(for: account.currentUser?.id) {
    case .idle, .loading:
      ProgressView().accessibilityLabel("Loading your record…")
    case .failed:
      RetryTrustStats()
    case .loaded(let stats):
      let value = stats.presentation
      Button(action: openProfile) {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 10) { metrics(value) }.fixedSize()
          VStack(alignment: .leading, spacing: 5) { metrics(value) }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
      }
      .accessibilityLabel("Trust \(value.trust)%, streak \(value.streak), late \(value.late)%")
      .accessibilityHint("My profile")
      .accessibilityIdentifier("home.summary")
    }
  }

  @ViewBuilder
  private func metrics(_ value: TrustStats.Presentation) -> some View {
    metric("Trust", "\(value.trust)%", icon: "checkmark.circle")
    metric("Streak", String(value.streak))
    metric("Late", "\(value.late)%")
  }

  private func metric(_ label: LocalizedStringKey, _ value: String, icon: String? = nil) -> some View {
    HStack(spacing: 3) {
      if let icon {
        Image(systemName: icon).foregroundStyle(Color(.accent))
      }
      Text(label).fontWeight(.semibold).foregroundStyle(Color.passageSecondary)
      Text(value).bold().monospacedDigit().foregroundStyle(Color.passageInk)
    }
    .font(.caption)
    .fixedSize(horizontal: false, vertical: true)
  }
}

struct RetryTrustStats: View {
  @Environment(\.trustStatsManager) private var manager
  @Environment(\.accountManager) private var account

  var body: some View {
    Button {
      Task { await manager.fetchTrustStats(for: account, refresh: true) }
    } label: {
      Label("Retry loading your record", systemImage: "arrow.clockwise")
        .font(.subheadline.bold())
        .foregroundStyle(Color(.accent))
        .frame(minHeight: 44)
    }
    .accessibilityIdentifier("trust.retry")
  }
}
