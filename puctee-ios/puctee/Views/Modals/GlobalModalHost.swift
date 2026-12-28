//
//  GlobalModalHost.swift
//  puctee
//
//  Created by kj on 8/21/25.
//

import SwiftUI

struct GlobalModalHost: View {
  @EnvironmentObject var modal: ModalCoordinator
  
  var body: some View {
    ZStack {
      if let route = modal.current {
        switch route {
          case let .arrival(id, title, arrived, previous, new):
            ArrivalPagerView(isPresented: bindingToDismiss(), title: title, isArrived: arrived,
                             previous: previous, new: new)
              .id(id)
              .transition(.move(edge: .bottom).combined(with: .opacity))
              .zIndex(1002)
          case let .penaltyApprovalRequest(requestId: requestId):
            PenaltyApprovalModal(approvalRequestId: requestId, isPresented: bindingToDismiss())
              .transition(.move(edge: .bottom).combined(with: .opacity))
              .zIndex(1003)
        }
      }
    }
    .ignoresSafeArea()
    .animation(.easeInOut, value: modal.current != nil)
    .allowsHitTesting(modal.current != nil)
  }
  
  private func bindingToDismiss() -> Binding<Bool> {
    Binding(
      get: { modal.current != nil },
      set: { if $0 == false { modal.dismissCurrent() } }
    )
  }
}
