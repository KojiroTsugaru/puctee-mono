//
//  UserService.swift
//  puctee
//
//  Created by kj on 5/12/25.
//

import Foundation
import UIKit

class UserService {
  static let shared = UserService()
  private init() {}
  
  /// Get current user information
  func fetchCurrentUser() async throws -> User {
    // 1. Create a URLRequest and set the Authorization header
    let urlString = Env.API.baseURL + "users/me"
    guard let url = URL(string: urlString) else {
      throw URLError(.badURL)
    }
    
    // 2. Execute the request
    let (data, _) = try await APIClient.shared.request(url: url, method: "GET")
    
    // 4. Decode JSON
    let user = try SnakeCaseJSONDecoder().decode(User.self, from: data)
    return user
  }
  
  /// fetch user by id
  func fetchUser(id: Int) async throws -> User? {
    let urlString = Env.API.baseURL + "users/\(id)"
    guard let url = URL(string: urlString) else {
      throw URLError(.badURL)
    }

    let (data, _) = try await APIClient.shared.request(url: url, method: "GET")
    
    let user = try SnakeCaseJSONDecoder().decode(User.self, from: data)
    return user
  }
  /// Convert the image to JPEG and send it as multipart/form-data
  func uploadProfileImage(imageData: Data) async throws -> ProfileImageResponse {
    let urlString = Env.API.baseURL + "users/profile-image"
    guard let url = URL(string: urlString) else {
      throw URLError(.badURL)
    }
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    
    // Create a unique Boundary
    let boundary = "Boundary-\(UUID().uuidString)"
    req.setValue("multipart/form-data; boundary=\(boundary)",
                 forHTTPHeaderField: "Content-Type")
    
    // 3) Build body
    var body = Data()
    body.append("--\(boundary)\r\n")
    // Note: name="file" exactly
    body.append("Content-Disposition: form-data; name=\"file\"; filename=\"profile.jpg\"\r\n")
    body.append("Content-Type: image/jpeg\r\n\r\n")
    body.append(imageData)
    body.append("\r\n")
    body.append("--\(boundary)--\r\n")
    
    req.httpBody = body
    
    // Execute the request
    let (data, _) = try await APIClient.shared.request(for: req)
    return try SnakeCaseJSONDecoder().decode(ProfileImageResponse.self, from: data)
  }
  
  static func searchURL(query: String) throws -> URL {
    var parts = URLComponents(string: Env.API.baseURL + "users/filter")
    parts?.queryItems = [URLQueryItem(name: "query", value: query)]
    // Form decoding treats a literal plus as a space.
    let value = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    parts?.percentEncodedQuery = value
    guard let url = parts?.url else { throw URLError(.badURL) }
    return url
  }

  func searchUsers(query: String) async throws -> [User] {
    guard !query.isEmpty else { return [] }
    let (data, _) = try await APIClient.shared.request(url: Self.searchURL(query: query), method: "GET")
    return try SnakeCaseJSONDecoder().decode([User].self, from: data)
  }

  func updatePushToken(token: String, installation: String) async throws {
    guard !token.isEmpty else { return }
    guard let url = URL(string: Env.API.baseURL + "users/me/push-token") else { throw URLError(.badURL) }
    var request = URLRequest(url: url)
    request.httpMethod = "PUT"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(["push_token": token, "installation": installation])
    _ = try await APIClient.shared.request(for: request)
  }

  func confirmReminders(_ starts: [String: Int], owner: Int, installation: String) async throws {
    guard let url = URL(string: Env.API.baseURL + "users/me/reminder-schedule") else {
      throw URLError(.badURL)
    }
    var request = URLRequest(url: url, timeoutInterval: 5)
    request.httpMethod = "PUT"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: [
      "recipient_id": owner, "installation": installation, "starts": starts
    ])
    _ = try await APIClient.shared.request(for: request)
  }

  /// fetch user's trust stats
  func fetchTrustStats() async throws -> TrustStats {
    let urlString = Env.API.baseURL + "users/me/trust-stats"
    guard let url = URL(string: urlString) else {
      throw URLError(.badURL)
    }
    
    let (data, _) = try await APIClient.shared.request(url: url, method: "GET")
    return try SnakeCaseJSONDecoder().decode(TrustStats.self, from: data)
  }
  
  /// delete current user account
  func deleteAccount() async throws -> AccountProvider? {
    let urlString = Env.API.baseURL + "users/me"
    guard let url = URL(string: urlString) else {
      throw URLError(.badURL)
    }
    
    let (data, _) = try await APIClient.shared.request(url: url, method: "DELETE")
    struct Receipt: Decodable { let manualRevocation: AccountProvider? }
    return try? SnakeCaseJSONDecoder().decode(Receipt.self, from: data).manualRevocation
  }
}

extension Data {
  mutating func append(_ string: String) {
    if let d = string.data(using: .utf8) {
      append(d)
    }
  }
}
