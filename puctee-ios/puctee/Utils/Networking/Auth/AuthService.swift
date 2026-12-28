//
//  AuthService.swift
//  puctee
//
//  Created by kj on 5/8/25.
//
import Foundation

enum AuthError: Error {
  case badURL, invalidResponse, serverError(Int), invalidEmailFormat
}

actor AuthService {
  private var refreshing: (token: String, task: Task<AuthToken, Error>)?
  static let shared = AuthService()
  private let session: URLSession
  init(session: URLSession = .shared) { self.session = session }
  
  private let baseUrl = Env.API.baseURL + "auth"
  
  func challenge(_ provider: AccountProvider) async throws -> ProviderChallenge {
    try await providerRequest("challenge", ["provider": provider.rawValue])
  }

  func exchange(_ provider: AccountProvider, challenge: String,
                credential: ProviderCredential) async throws -> ProviderResponse {
    var fields = ["provider": provider.rawValue, "challenge": challenge,
                  "identity_token": credential.identityToken]
    fields["authorization_code"] = credential.authorizationCode
    return try await providerRequest("exchange", fields)
  }

  func enroll(_ enrollment: String, name: String, username: String) async throws -> AuthToken {
    try await providerRequest("enroll", ["enrollment": enrollment, "username": username, "display_name": name])
  }

  private func providerRequest<Response: Decodable>(
    _ action: String, _ fields: [String: String]
  ) async throws -> Response {
    guard let url = URL(string: baseUrl + "/provider/" + action) else { throw AuthError.badURL }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(fields)
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw AuthError.invalidResponse }
    guard (200..<300).contains(http.statusCode) else {
      throw ProviderFailure(response: data, status: http.statusCode)
    }
    return try SnakeCaseJSONDecoder().decode(Response.self, from: data)
  }

  /// Call /auth/signup to get a token
  func signup(
    email: String,
    displayName: String,
    username: String,
    password: String
  ) async throws -> AuthToken {
    // 1) Assemble the URL
    let urlString = baseUrl + "/signup"
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    // 2) Generate URLRequest
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    
    // 3) Set the JSON body
    let body = SignupRequest(email: email, display_name: displayName, username: username, password: password)
    req.httpBody = try JSONEncoder().encode(body)
    
    // 4) Execute the request
    let (data, resp) = try await session.data(for: req)
    
    // 5) Check the HTTP response
    guard let http = resp as? HTTPURLResponse else {
      throw AuthError.invalidResponse
    }
    guard (200...299).contains(http.statusCode) else {
      throw AuthError.serverError(http.statusCode)
    }
    
    // 6) Decode JSON
    let token = try SnakeCaseJSONDecoder().decode(AuthToken.self, from: data)
    
    // 7) Save the token to Keychain
    saveTokens(token)
    
    return token
  }
  
  /// Call /auth/login/username to get a token
  func login(username: String, password: String) async throws -> AuthToken {
    let urlString = baseUrl + "/login/username"
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    
    // Percent-encode the form data and set it in the body
    var components = URLComponents()
    components.queryItems = [
      URLQueryItem(name: "username", value: username),
      URLQueryItem(name: "password", value: password)
    ]
    request.httpBody = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
    
    // Request
    let (data, response) = try await session.data(for: request)
    
    guard let http = response as? HTTPURLResponse, (200...300).contains(http.statusCode) else {
      throw URLError(.badServerResponse)
    }
    
    let token = try SnakeCaseJSONDecoder().decode(AuthToken.self, from: data)
    // Save the token to Keychain
    saveTokens(token)
    
    return token
  }
  
  /// Call /auth/login/email to get a token
  func login(email: String, password: String) async throws -> AuthToken {
    let urlString = baseUrl + "/login/email"
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    
    // Percent-encode the form data and set it in the body
    var components = URLComponents()
    components.queryItems = [
      URLQueryItem(name: "email", value: email),
      URLQueryItem(name: "password", value: password)
    ]
    request.httpBody = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
    
    // Request
    let (data, response) = try await session.data(for: request)
    
    guard let http = response as? HTTPURLResponse else { throw AuthError.invalidResponse }
    guard (200..<300).contains(http.statusCode) else { throw AuthError.serverError(http.statusCode) }
    
    let token = try SnakeCaseJSONDecoder().decode(AuthToken.self, from: data)
    // Save the token to Keychain
    saveTokens(token)
    
    return token
  }
  
  /// Call /auth/logout to log out
  func logout() async throws {
    // 1) Assemble the URL
    let urlString = baseUrl + "/logout"
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    // 2) Generate the request
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    
    // 3) Create the JSON body
    guard let refreshToken = KeychainHelper.standard.readStr(service: "refreshToken", account: "com.puctee") else {
      throw AuthError.invalidResponse
    }
    
    let body = ["refresh_token": refreshToken]
    request.httpBody = try JSONEncoder().encode(body)
    
    // 4) Execute the request
    let (_, _) = try await APIClient.shared.request(for: request)
    
    // 5) Delete the token stored in KeyChain
    Self.clearSession()
  }
  
  /// Send the refresh token in the JSON body to get a new token
  func refresh(refreshToken: String) async throws -> AuthToken {
    // 1) Assemble the URL
    let urlString = baseUrl + "/refresh"
    guard let url = URL(string: urlString) else {
      throw AuthError.badURL
    }
    
    // 2) Generate the request
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    
    // 3) Create the JSON body
    let body = ["refresh_token": refreshToken]
    request.httpBody = try JSONEncoder().encode(body)
    
    // 4) Execute the request
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw AuthError.invalidResponse
    }
    guard (200...299).contains(http.statusCode) else {
      throw AuthError.serverError(http.statusCode)
    }
    
    // 5) Decode the response
    let newToken = try SnakeCaseJSONDecoder().decode(AuthToken.self, from: data)
    return newToken
  }
  
  /// Check the access token's expiration date, refresh if necessary, and add the Authorization header
  func authorizedRequest(_ req: inout URLRequest) async throws {
    let now = Date()
    // Read the access expiration from Keychain
    if let exp = KeychainHelper.standard.readDate(service: "accessExp", account: "com.puctee"),
       now >= exp {
      // Expired → Refresh
      guard let refreshToken = KeychainHelper.standard.readStr(service: "refreshToken", account: "com.puctee") else {
        throw AuthError.invalidResponse
      }
      if let existing = refreshing, existing.token == refreshToken {
        _ = try await existing.task.value
      } else {
        let task = Task {
          let token = try await refresh(refreshToken: refreshToken)
          guard KeychainHelper.standard.readStr(service: "refreshToken", account: "com.puctee") == refreshToken
            else { throw AuthError.invalidResponse }
          saveTokens(token, identity: Self.providerIdentity)
          return token
        }
        refreshing = (refreshToken, task)
        defer { if refreshing?.token == refreshToken { refreshing = nil } }
        _ = try await task.value
      }
    }
    // Set the latest access token in the header
    if let accessToken = KeychainHelper.standard.readStr(service: "accessToken", account: "com.puctee") {
      req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
    }
  }
  
  func validateUsername(_ username: String) async throws -> Bool {
    try await available(username, endpoint: "validate-username")
  }

  func validateEmail(_ email: String) async throws -> Bool {
    try await available(email, endpoint: "validate-email")
  }

  private func available(_ input: String, endpoint: String) async throws -> Bool {
    guard let base = URL(string: baseUrl) else { throw AuthError.badURL }
    let url = base.appending(component: endpoint).appending(component: input)
    let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw AuthError.invalidResponse }
    if endpoint == "validate-email", http.statusCode == 400 { throw AuthError.invalidEmailFormat }
    guard http.statusCode == 200 else { throw AuthError.serverError(http.statusCode) }
    return try JSONDecoder().decode(Availability.self, from: data).available
  }
}

extension AuthService {
  nonisolated static var providerIdentity: ProviderIdentity? {
    guard let data = KeychainHelper.standard.read(service: "providerIdentity", account: "com.puctee")
    else { return nil }
    return try? JSONDecoder().decode(ProviderIdentity.self, from: data)
  }

  nonisolated static func clearSession() {
    for service in ["accessToken", "accessExp", "refreshToken", "providerIdentity"] {
      KeychainHelper.standard.delete(service: service, account: "com.puctee")
    }
  }

  /// Save only Puctee tokens. The native subject is for credential state and revocation.
  func saveTokens(_ token: AuthToken, identity: ProviderIdentity? = nil) {
    if let identity, let data = try? JSONEncoder().encode(identity) {
      KeychainHelper.standard.save(data, service: "providerIdentity", account: "com.puctee")
    } else {
      KeychainHelper.standard.delete(service: "providerIdentity", account: "com.puctee")
    }
    // save access token
    KeychainHelper.standard.saveStr(token.accessToken,
                                    service: "accessToken", account: "com.puctee")
    
    // save refresh token
    KeychainHelper.standard.saveStr(token.refreshToken,
                                    service: "refreshToken", account: "com.puctee")
    
    // save access token expiration time
    do {
      let jwt = try JWT(jwtString: token.accessToken)
      if let expDate = jwt.expiresAt {
        KeychainHelper.standard.saveDate(
          expDate,
          service: "accessExp",
          account: "com.puctee"
        )
      }
    } catch {
      print("JWT decode failed:", error)
    }
  }
}
