import Foundation

enum ModalRoute: Equatable, Identifiable {
  case arrival(ArrivalReminder, LocationCheckResponse)
  case penaltyApprovalRequest(requestId: Int)

  var id: String {
    switch self {
    case let .arrival(reminder, _): "arrival-\(reminder.userId)-\(reminder.planId)"
    case let .penaltyApprovalRequest(requestId): "penalty-\(requestId)"
    }
  }

  var priority: Int {
    switch self {
    case .arrival: 1
    case .penaltyApprovalRequest: 2
    }
  }
}
