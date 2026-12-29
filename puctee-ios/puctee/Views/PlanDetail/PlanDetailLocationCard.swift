import SwiftUI

struct PlanDetailLocationCard: View {
  let plan: Plan
  let openRoster: () -> Void
  @Environment(\.planManager) private var plans
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    VStack(spacing: 0) {
      PlanTicket(plan: plan)
      Button(action: openRoster) {
        HStack(spacing: 12) {
          let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                            : AnyLayout(HStackLayout(spacing: 12))
          layout {
            ParticipantsStackView(for: plan.participants, size: 36)
            VStack(alignment: .leading, spacing: 4) {
              Text("Participants").font(.subheadline).foregroundStyle(Color.passageSecondary)
              Text(plan.participants.map(\.displayName).formatted(.list(type: .and)))
                .font(.headline)
                .multilineTextAlignment(.leading)
            }
          }
          Spacer(minLength: 0)
          Image(systemName: "chevron.right").accessibilityHidden(true)
        }
        .padding(.vertical, 18)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("plan.participants")
      Divider()
      if plan.status == .upcoming && plan.startTime > max(.now, plans.scheduleTime) {
        if plans.getWebsocket(planId: plan.id) != nil {
          NavigationLink {
            PlanDetailParticipantsMapView(plan: plan)
          } label: {
            HStack {
              Label("Participant map", systemImage: "mappin.circle")
              Spacer()
              Text("View").font(.subheadline.bold()).foregroundStyle(Color(.accent))
              Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .frame(minHeight: 56)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("plan.map")
        } else {
          Label(plan.participants.count == 1
                ? "Invite someone to use the participant map."
                : "The participant map opens 15 minutes before the meetup.", systemImage: "mappin.circle")
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.subheadline)
            .foregroundStyle(Color.passageSecondary)
            .padding(.vertical, 16)
            .accessibilityIdentifier("plan.mapInfo")
        }
        Divider()
      }
    }
  }
}

struct PlanRoster: View {
  let plan: Plan

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(plan.participants) { user in
          UserProfileFriendListCell(user: user, role: user.id == plan.hostId ? "Host" : "Participant")
          Divider().padding(.leading, 20)
        }
      }
    }
    .background(Color.passageCanvas)
    .navigationTitle("Participants")
    .navigationBarTitleDisplayMode(.inline)
  }
}
