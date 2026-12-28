//
//  Plan.swift
//  puctee
//
//  Created by kj on 5/9/25.
//

import Foundation
import CoreLocation

struct Plan: Codable, Equatable {
  static func == (lhs: Plan, rhs: Plan) -> Bool {
    lhs.id == rhs.id
  }
  
  var hostId: Int? = nil
  let id: Int
  let title: String
  let startTime: Date
  let status: Status
  let location: Location
  let createdAt: Date
  let updatedAt: Date?
  let participants: [User]
  let penalties: [Penalty]?
  var viewerPenaltyStatus: Penalty.Status?
  var pendingReviewIds: [Int]?
  var arrivalEnabled: Bool?

  enum Status: String, Codable {
    case upcoming, ongoing, completed, cancelled
  }
}

extension Plan {
  init(from response: PlanResponse) throws {
    self.id = response.id
    self.hostId = response.hostId
    self.title = response.title
    self.startTime = response.startTime
    guard let status = Status(rawValue: response.status), let location = response.location,
          CLLocationCoordinate2DIsValid(Location(from: location).coordinate) else {
      throw AuthError.invalidResponse
    }
    self.status = status
    self.createdAt = response.createdAt
    self.updatedAt = response.updatedAt
    self.participants = response.participants
    self.location = Location(from: location)
    self.penalties = response.penalties?.map(Penalty.init(from:))
    self.viewerPenaltyStatus = response.viewerPenaltyStatus
    self.pendingReviewIds = response.pendingReviewIds
    self.arrivalEnabled = response.arrivalEnabled
  }

  var hasPendingActions: Bool {
    status == .completed && (viewerPenaltyStatus == .required || viewerPenaltyStatus == .pendingApproval
                            || pendingReviewIds?.isEmpty == false)
  }

  enum Access { case host, guest, readOnly, unavailable }

  func access(for viewer: Int?, at now: Date) -> Access {
    guard let viewer, participants.contains(where: { $0.id == viewer }) else { return .unavailable }
    guard status == .upcoming && startTime > now else { return .readOnly }
    return hostId == viewer ? .host : .guest
  }

  var canRoute: Bool { status == .upcoming || status == .ongoing }
}
