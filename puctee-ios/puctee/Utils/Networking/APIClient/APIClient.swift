//
//  APIClient.swift
//  puctee
//
//  Created by kj on 5/13/25.
//

import Foundation

actor APIClient {
  static let shared = APIClient()
  
  /// Build and execute a request with authentication and return the response data
  func request(
    url: URL,
    method: String,
    json: Data? = nil
  ) async throws -> (Data, HTTPURLResponse) {
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    req.httpMethod = method
    if let json {
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.httpBody = json
    }
    return try await request(for: req)
  }

  /// Request URLs and responses may include private account or device data.
  func request(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    var req = request
    try await AuthService.shared.authorizedRequest(&req)
    let (data, response) = try await URLSession.shared.data(for: req)
    guard let http = response as? HTTPURLResponse else {
      throw AuthError.invalidResponse
    }
    guard (200...299).contains(http.statusCode) else {
      throw AuthError.serverError(http.statusCode)
    }
    return (data, http)
  }
}
