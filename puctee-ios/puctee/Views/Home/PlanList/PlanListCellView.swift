import SwiftUI

struct PlanListCellView: View {
  let plan: Plan
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let stack = typeSize >= .xxLarge
    let layout = stack ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                       : AnyLayout(HStackLayout(spacing: 12))
    layout {
      VStack(alignment: .leading, spacing: 4) {
        Text(plan.startTime, format: .dateTime.weekday().month(.abbreviated).day())
          .font(.caption.weight(.semibold))
          .foregroundStyle(Color.passageSecondary)
        Text(plan.startTime, format: .dateTime.hour().minute())
          .font(.subheadline.bold().monospacedDigit())
          .foregroundStyle(Color(.accent))
      }
      .frame(minWidth: stack ? nil : 78, alignment: .leading)
      .layoutPriority(1)
      VStack(alignment: .leading, spacing: 4) {
        Text(plan.title).font(.headline)
        Text(plan.location.name).font(.subheadline).foregroundStyle(Color.passageSecondary)
        PlanStatusLabel(plan: plan)
      }
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      ParticipantsStackView(for: plan.participants, size: 25)
    }
    .foregroundStyle(Color.passageInk)
    .padding(.vertical, 14)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}

struct PlanStatusLabel: View {
  let plan: Plan

  var body: some View {
    Group {
      if plan.status == .cancelled {
        Text("Cancelled")
      } else if plan.status == .completed {
        if plan.viewerPenaltyStatus == .required { Text("Penalty due") }
        if plan.viewerPenaltyStatus == .pendingApproval {
          Text("Awaiting approval").accessibilityIdentifier("penalty.waiting")
        }
        if plan.pendingReviewIds?.isEmpty == false { Text("Review needed") }
        if !plan.hasPendingActions { Text("Completed") }
      }
    }
    .font(.caption.bold())
    .foregroundStyle(Color(.accent))
  }
}
