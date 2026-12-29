import SwiftUI

struct PenaltyApprovalModal: View {
  let approvalRequestId: Int
  let close: () -> Void

  var body: some View {
    GeometryReader { proxy in
      ScrollView {
        PlanPenaltyApprovalView(approvalRequestId: approvalRequestId, close: close)
          .frame(minHeight: proxy.size.height, alignment: .bottom)
      }
      .scrollBounceBehavior(.basedOnSize)
      .background(alignment: .bottom) {
        Color.passageTicket.frame(height: proxy.safeAreaInsets.bottom).offset(y: proxy.safeAreaInsets.bottom)
      }
    }
    .background(Color.black.opacity(0.36).ignoresSafeArea())
    .accessibilityAddTraits(.isModal)
  }
}
