import SwiftUI

struct PlanDetailPenaltySection: View {
  @Environment(\.planManager) private var planManager
  let plan: Plan
  let penaltyStatus: Penalty.Status?
  @State private var requests: [PenaltyApprovalRequestResponse] = []
  @State private var selected: PenaltyApprovalRequestResponse?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let penalties = plan.penalties, !penalties.isEmpty {
        Text("Late penalty").font(.subheadline.bold()).foregroundStyle(Color.passageSecondary)
        ForEach(penalties) { penalty in
          Text(penalty.content).font(.headline)
        }
        if penaltyStatus == .required {
          Text("Penalty due").font(.subheadline.bold()).foregroundStyle(Color(.accent))
        }
      }
      ForEach(requests) { request in
        ApprovalRequestRow(request: request) { selected = request }
      }
    }
    .task(id: penaltyStatus?.rawValue) { await load() }
    .sheet(item: $selected, onDismiss: { Task { await load() } }) { request in
      PlanPenaltyApprovalView(approvalRequestId: request.id)
        .presentationDetents([.medium, .large])
    }
  }

  private func load() async {
    guard plan.status == .completed, penaltyStatus != nil else { return }
    let results = await planManager.fetchAllPenaltyApprovalRequests(planId: plan.id)
    if !Task.isCancelled { requests = results }
  }
}
