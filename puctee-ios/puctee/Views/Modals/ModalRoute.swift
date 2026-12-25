//
//  ModalRoute.swift
//  puctee
//
//  Created by kj on 8/21/25.
//

import Foundation

enum ModalRoute: Equatable, Identifiable {
  case arrival(planId: Int, title: String, isArrived: Bool, prevTrustLevel: Double, newTrustLevel: Double)
  case penaltyApprovalRequest(requestId: Int)
  
  var id: String {
    switch self {
      case let .arrival(pid, _, _, _, _): return "arrival-\(pid)"
      case let .penaltyApprovalRequest(requestId: requestId): return "penalty-\(requestId)"
    }
  }
  
  // Penalty > Arrival
  var priority: Int {
    switch self {
      case .arrival: return 1
      case .penaltyApprovalRequest: return 2
    }
  }
}
