import SwiftUI

struct PlanDetailPenaltySection: View {
  let plan: Plan
  let proof: PlanDetailModel.ProofState
  let retry: () -> Void
  @EnvironmentObject private var modal: ModalCoordinator

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let penalties = plan.penalties, !penalties.isEmpty {
        Text("Late penalty").font(.subheadline.bold()).foregroundStyle(Color.passageSecondary)
        ForEach(penalties) { Text($0.content).font(.headline) }
        switch proof {
        case .idle: EmptyView()
        case .loading:
          ProgressView("Loading requests…").accessibilityIdentifier("penalty.loading")
        case .failed:
          Text("Couldn’t load the penalty or requests.").foregroundStyle(Color.passageSecondary)
          Button("Retry", action: retry)
            .buttonStyle(PassageButtonStyle(.secondary))
            .accessibilityIdentifier("penalty.retry")
        case let .loaded(status, rows):
          Group {
            switch status {
            // Completed meetups show these action labels on the ticket.
            case .required:
              if plan.status != .completed { Text("Penalty due") }
            case .pendingApproval:
              if plan.status != .completed {
                Text("Awaiting approval").accessibilityIdentifier("penalty.waiting")
              }
            case .completed: Text("Penalty completed").accessibilityIdentifier("penalty.completed")
            case .exempted: Text("Exempt from this penalty").accessibilityIdentifier("penalty.exempt")
            case .none: Text("No penalty due").accessibilityIdentifier("penalty.none")
            }
          }
          .font(.subheadline.bold())
          .foregroundStyle(status == .completed ? Color.passageSuccess : Color(.accent))
          ForEach(rows) { request in
            let author = plan.participants.first { $0.id == request.penaltyUserId }
            ApprovalRequestRow(request: request, author: author) {
              modal.enqueue(.penaltyApprovalRequest(requestId: request.id))
            }
            Divider()
          }
        }
      } else if plan.status != .cancelled {
        Text("No late penalty").font(.subheadline).foregroundStyle(Color.passageSecondary)
          .accessibilityIdentifier("penalty.none")
      }
    }
  }
}
