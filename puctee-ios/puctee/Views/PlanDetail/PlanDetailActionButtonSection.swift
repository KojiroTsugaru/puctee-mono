import SwiftUI

struct PlanDetailActionButtonSection: View {
  let penaltyStatus: Penalty.Status
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Label(penaltyStatus == .required ? "I completed the penalty" : "Awaiting approval",
            systemImage: penaltyStatus == .required ? "checkmark.circle" : "clock")
    }
    .buttonStyle(PassageButtonStyle())
    .accessibilityIdentifier("penalty.proof")
    .disabled(penaltyStatus != .required)
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
    .background(Color.passageCanvas)
  }
}
