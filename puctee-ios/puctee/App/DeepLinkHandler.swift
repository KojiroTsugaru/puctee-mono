//
//  DeepLinkHandler.swift
//  puctee
//
//  Created by kj on 8/16/25.
//

import Combine

final class DeepLinkHandler: ObservableObject {
  static let shared = DeepLinkHandler()
  @Published private(set) var pendingPenaltyRequestId: Int?

  @MainActor func handlePenaltyApprovalRequest(requestId: Int) {
    guard requestId > 0 else { return }
    pendingPenaltyRequestId = requestId
  }
  
  func consume() {
    pendingPenaltyRequestId = nil
  }
}
