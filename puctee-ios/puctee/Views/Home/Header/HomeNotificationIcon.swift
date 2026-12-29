import SwiftUI

struct HomeNotificationIcon: View {
  let pending: Int
  let unread: Int

  var body: some View {
    Image(systemName: "bell")
      .font(.title2)
      .frame(width: 32, height: 32)
      .overlay(alignment: .topTrailing) {
        if pending > 0 {
          Text(verbatim: pending > 99 ? "99+" : "\(pending)")
            .font(.caption2.bold()).monospacedDigit()
            .foregroundStyle(Color.passageOnAccent)
            .padding(.horizontal, 4)
            .frame(minWidth: 18, minHeight: 18)
            .background(Color(.accent), in: Capsule())
            .offset(x: 6, y: -4)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if unread > 0 {
          Circle().fill(Color(.accent)).frame(width: 10, height: 10)
            .overlay(Circle().stroke(Color.passageCanvas, lineWidth: 2))
        }
      }
      .dynamicTypeSize(...DynamicTypeSize.xxLarge)
      .accessibilityHidden(true)
  }
}
