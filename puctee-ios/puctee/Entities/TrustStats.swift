//
//  TrustStats.swift
//  puctee
//
//  Created by kj on 6/1/25.
//

struct TrustStats: Codable, Equatable {
  let totalPlans: Int
  let latePlans: Int
  let onTimeStreak: Int
  let bestOnTimeStreak: Int
  let lastArrivalStatus: String?
  let trustLevel: Double

  struct Presentation: Equatable {
    let trust: Int
    let streak: Int
    let late: Int
  }

  var presentation: Presentation {
    let rate = totalPlans > 0 ? Double(latePlans) * 100 / Double(totalPlans) : 0
    return .init(trust: Int(trustLevel.rounded()), streak: onTimeStreak, late: Int(rate.rounded()))
  }
}
