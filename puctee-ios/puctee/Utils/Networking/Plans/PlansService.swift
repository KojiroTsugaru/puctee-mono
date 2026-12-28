//
//  PlansService.swift
//  puctee
//
//  Created by kj on 5/15/25.
//

import Foundation

actor PlanService {
  static let shared = PlanService()
  private let encoder: JSONEncoder
  
  private init() {
    encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
  }
  
  /// Create a new plan and return the Plan returned from the server
  func createPlan(planRequest: CreatePlanRequest) async throws -> Plan {
    let urlString = Env.API.baseURL + "plans/create"
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    
    let bodyData = try encoder.encode(planRequest)
    req.httpBody = bodyData
    
    let (data, _) = try await APIClient.shared.request(for: req)
    
    let response = try SnakeCaseJSONDecoder().decode(PlanResponse.self, from: data)
    return try Plan(from: response)
  }
  
  /// Fetch a Plan by specifying its Status
  func fetchPlans(by status: [Plan.Status]) async throws -> [Plan] {
    guard let url = URL(string: Env.API.baseURL + "plans/list") else { throw AuthError.badURL }
    var plans: [Plan] = []
    var seen = Set<Int>()
    var offset = 0
    let size = 50
    while !Task.isCancelled {
      var request = URLRequest(url: url)
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(withJSONObject: [
        "skip": offset, "limit": size, "plan_status": status.map(\.rawValue)
      ])
      let (data, _) = try await APIClient.shared.request(for: request)
      let rows = try SnakeCaseJSONDecoder().decode([PlanResponse].self, from: data)
      let fresh = rows.filter { seen.insert($0.id).inserted }
      plans.append(contentsOf: try fresh.map(Plan.init(from:)))
      if rows.count < size || fresh.isEmpty { return plans }
      offset += rows.count
    }
    throw CancellationError()
  }

  /// Fetch a Plan by specifying its id
  func fetchPlan(id: Int) async throws -> Plan {
    // Build query parameters
    let url = URL(string: Env.API.baseURL + "plans/\(id)")!
    
    let (data, _) = try await APIClient.shared.request(url: url, method: "GET")
    
    let response = try SnakeCaseJSONDecoder().decode(PlanResponse.self, from: data)
    let plan = try Plan(from: response)
    return plan
  }
  
  func arrivalReminders() async throws -> [ArrivalReminder] {
    let url = URL(string: Env.API.baseURL + "plans/arrival-reminders")!
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
    request.httpMethod = "GET"
    let (data, _) = try await APIClient.shared.request(for: request)
    return try SnakeCaseJSONDecoder().decode([ArrivalReminder].self, from: data)
  }

  /// Nil is the explicit 202 response while the server is still settling.
  func arrivalResult(planId: Int) async throws -> LocationCheckResponse? {
    guard let url = URL(string: Env.API.baseURL + "plans/\(planId)/me/arrival-result") else {
      throw AuthError.badURL
    }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
    request.httpMethod = "GET"
    let (data, response) = try await APIClient.shared.request(for: request)
    if response.statusCode == 202 { return nil }
    guard response.statusCode == 200 else { throw AuthError.invalidResponse }
    return try SnakeCaseJSONDecoder().decode(LocationCheckResponse.self, from: data)
  }

  func checkArrival(planId: Int, location: LocationCheckRequest?) async throws -> LocationCheckResponse {
    let url = URL(string: "\(Env.API.baseURL)plans/\(planId)/arrival")!
    let body = try location.map { try encoder.encode($0) }

    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = body
    req.timeoutInterval = 8
    
    let (data, _) = try await APIClient.shared.request(for: req)
    let response = try SnakeCaseJSONDecoder().decode(LocationCheckResponse.self, from: data)
    return response
  }
  
  func updatePlan(id: Int, updateRequest: PlanUpdateRequest) async throws -> Plan {
    // 1. Generate URL and request
    let urlString = Env.API.baseURL + "plans/\(id)"
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    var request = URLRequest(url: url)
    request.httpMethod = "PUT"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try encoder.encode(updateRequest)
    let (data, _) = try await APIClient.shared.request(for: request)

    // 6. Decode the response
    let response = try SnakeCaseJSONDecoder().decode(PlanResponse.self, from: data)
    let updatedPlan = try Plan(from: response)
    return updatedPlan
  }
  
  /// delete
  func deletePlan(id: Int) async throws {
    // 1. Generate URL and request
    let urlString = Env.API.baseURL + "plans/\(id)"
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    let (_, _) = try await APIClient.shared.request(url: url, method: "DELETE")
  }
  
}

// MARK: Penalty
extension PlanService {
  /// send penalty approval request to to other participants
  func requestPenaltyApproval(planId: Int, request: PenaltyApprovalRequest, isSolo: Bool) async throws {
    let urlString = Env.API.baseURL + (isSolo ? "plans/\(planId)/penalty-approval-request-solo" : "plans/\(planId)/penalty-approval-request")
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    let body = try JSONEncoder().encode(request)
    
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = body
    
    let (_, _) = try await APIClient.shared.request(for: req)
  }
  
  /// approve penalty approval request
  func fetchCurrentUserPenaltyStatus(planId: Int) async throws -> Penalty.Status? {
    let urlString = Env.API.baseURL + "plans/\(planId)/me/penalty-status"
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    let (data, _) = try await APIClient.shared.request(url: url, method: "GET")
    let response = try SnakeCaseJSONDecoder().decode(PenaltyStatusResponse.self, from: data)
    return response.penaltyStatus
  }
  
  func fetchPenaltyApprovalRequest(requestId: Int) async throws -> PenaltyApprovalRequestResponse {
    let urlString = Env.API.baseURL + "plans/penalty-approval-requests/\(requestId)"
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    let (data, _) = try await APIClient.shared.request(url: url, method: "GET")
    return try SnakeCaseJSONDecoder().decode(PenaltyApprovalRequestResponse.self, from: data)
  }
  
  func fetchAllPenaltyApprovalRequest(planId: Int) async throws -> [PenaltyApprovalRequestResponse] {
    let urlString = Env.API.baseURL + "plans/\(planId)/penalty-approval-requests"
    
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    let (data, _) = try await APIClient.shared.request(url: url, method: "GET")
    return try SnakeCaseJSONDecoder().decode([PenaltyApprovalRequestResponse].self, from: data)
  }
  
  func approvePenaltyRequest(planId: Int, requestId: Int) async throws {
    let urlString = Env.API.baseURL + "plans/\(planId)/penalty-approval/\(requestId)"
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    let (_, _) = try await APIClient.shared.request(url: url, method: "POST")
  }
  
  func declinePenaltyRequest(planId: Int, requestId: Int) async throws {
    let urlString = Env.API.baseURL + "plans/\(planId)/penalty-decline/\(requestId)"
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    let (_, _) = try await APIClient.shared.request(url: url, method: "POST")
  }
}


// MARK: Websocket

extension PlanService {
  // APIエンドポイントを呼び出してユーザーが本当にプランに存在するか検証
  func validateAccess(planId: Int, userId: Int) async throws -> Bool {
    let urlString = Env.API.baseURL + "plans/plans/location/validate-location-share"
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    
    let body = [
      "plan_id": planId,
      "user_id": userId
    ]
    
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    
    let (data, _) = try await APIClient.shared.request(for: request)
    let response = try SnakeCaseJSONDecoder().decode(ValidationResponse.self, from: data)
    return response.valid
  }
}
