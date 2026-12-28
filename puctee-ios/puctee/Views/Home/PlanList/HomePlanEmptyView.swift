import SwiftUI

struct HomePlanEmptyView: View {
  let tab: HomePlanListTabView.ListTab

  var body: some View {
    PassageTicket {
      VStack(spacing: 14) {
        Image(systemName: "calendar").font(.largeTitle)
          .foregroundStyle(Color(.accent)).accessibilityHidden(true)
        Text(tab == .past ? "No past plans" : "No upcoming plans")
          .font(.title2.bold())
          .accessibilityIdentifier("schedule.empty")
      }
      .padding(40)
    } footer: {
      Text(tab == .past ? "Finished plans appear here." : "Create a plan or join with an invitation code.")
        .font(.body)
        .foregroundStyle(Color.passageSecondary)
        .padding(20)
    }
    .multilineTextAlignment(.center)
  }
}
