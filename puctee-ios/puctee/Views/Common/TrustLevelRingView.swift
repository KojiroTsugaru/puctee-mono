import SwiftUI

struct TrustLevelRingView: View {
  let previous: Double
  let current: Double
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var ready = false
  @ScaledMetric(relativeTo: .largeTitle) private var diameter: CGFloat = 144

  var body: some View {
    let color: Color = current >= previous ? .passageSuccess : Color(.accent)
    let progress = min(1, max(0, (ready || reduceMotion ? current : previous) / 100))
    ZStack {
      Circle().stroke(Color.passageTrack, lineWidth: 11)
      Circle().trim(from: 0, to: progress)
        .stroke(color, style: StrokeStyle(lineWidth: 11, lineCap: .round))
        .rotationEffect(.degrees(-90))
      Text(verbatim: "\(Int(current.rounded()))%")
        .font(.largeTitle.bold()).monospacedDigit()
        .minimumScaleFactor(0.55).lineLimit(1)
        .padding(12)
        .accessibilityIdentifier("arrival.trust")
    }
    .foregroundStyle(color)
    .frame(width: min(208, diameter), height: min(208, diameter))
    .padding(10)
    .onAppear {
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.5)) { ready = true }
    }
  }
}
