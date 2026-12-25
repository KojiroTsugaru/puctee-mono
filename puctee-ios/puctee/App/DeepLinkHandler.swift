//
//  DeepLinkHandler.swift
//  puctee
//
//  Created by kj on 8/16/25.
//

import Combine

final class DeepLinkHandler: ObservableObject {
  static let shared = DeepLinkHandler()
  @Published var pendingPenaltyRequestId: Int?

  func handlePenaltyApprovalRequest(requestId: Int) {
   pendingPenaltyRequestId = requestId
  }
  
  // clear when displaying UIs
  func consume() {
    pendingPenaltyRequestId = nil
  }
}
