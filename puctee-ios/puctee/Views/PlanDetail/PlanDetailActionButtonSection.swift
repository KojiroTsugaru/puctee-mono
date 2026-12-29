import SwiftUI

struct PlanDetailActionButtonSection: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Label("I completed the penalty", systemImage: "checkmark.circle")
    }
    .buttonStyle(PassageButtonStyle())
    .accessibilityIdentifier("penalty.proof")
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
    .background(Color.passageCanvas)
  }
}
