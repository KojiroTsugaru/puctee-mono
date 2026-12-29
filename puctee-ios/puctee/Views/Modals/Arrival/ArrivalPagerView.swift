import SwiftUI

struct ArrivalPagerView: View {
  let reminder: ArrivalReminder
  let result: LocationCheckResponse
  let onDone: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var showingTrust = false

  var body: some View {
    PassageDialog {
      VStack(spacing: 20) {
        HStack(spacing: 6) {
          ForEach([false, true], id: \.self) { second in
            Capsule().fill(second == showingTrust ? Color(.accent) : .passageTrack)
              .frame(width: second == showingTrust ? 22 : 7, height: 7)
          }
        }
        .accessibilityHidden(true)
        if showingTrust {
          ArrivalTrustStatsPage(result: result, onBack: { showingTrust = false }, onDone: onDone)
        } else {
          ArrivalResultPage(reminder: reminder, result: result) { showingTrust = true }
        }
      }
      .multilineTextAlignment(.center)
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showingTrust)
    }
    .accessibilityAction(.escape, onDone)
  }
}
