import SwiftUI

struct CelebratePlanCreationModal: View {
  let plan: Plan
  let share: () -> Void
  let close: () -> Void

  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        Image(systemName: "checkmark")
          .font(.title.bold())
          .foregroundStyle(Color.passageSuccess)
          .frame(width: 72, height: 72)
          .background(Color.passageSuccess.opacity(0.13), in: Circle())
          .accessibilityHidden(true)
        Text("Plan created")
          .font(.title.bold())
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("created.heading")
        VStack(spacing: 4) {
          Text(plan.title).accessibilityIdentifier("created.title")
          Text(plan.startTime, format: .dateTime.month().day().hour().minute())
        }
        .foregroundStyle(Color.passageSecondary)
        .multilineTextAlignment(.center)
        Button("Share plan", action: share)
          .buttonStyle(PassageButtonStyle())
          .accessibilityIdentifier("created.share")
        Button("Close", action: close)
          .buttonStyle(PassageButtonStyle(.quiet))
          .accessibilityIdentifier("created.close")
      }
      .padding(22)
      .foregroundStyle(Color.passageInk)
    }
    .presentationDetents([.medium, .large])
    .presentationBackground(Color.passageTicket)
  }
}
