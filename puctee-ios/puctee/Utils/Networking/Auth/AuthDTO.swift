//
//  AuthDTO.swift
//  puctee
//
//  Created by kj on 5/12/25.
//

import Foundation

// ───────────────────────────────
// Request body for Signup
// ───────────────────────────────
struct SignupRequest: Codable {
  let email: String
  let display_name: String
  let username: String
  let password: String
}

// ───────────────────────────────
// Common token response for signup/login
// ───────────────────────────────
struct AuthToken: Codable {
  let accessToken: String
  let tokenType: String
  let refreshToken: String
}

struct Availability: Decodable {
  let available: Bool
}


enum AccountProvider: String, Codable {
  case apple, google
}

struct ProviderIdentity: Codable, Equatable {
  let provider: AccountProvider
  let subject: String
}

struct ProviderCredential {
  let identityToken: String
  let authorizationCode: String?
  let subject: String
  let name: String?
}

struct ProviderChallenge: Decodable {
  let challenge: String
  let nonce: String
}

struct ProviderEnrollment: Decodable {
  let enrollment: String
  let email: String
}

enum ProviderResponse: Decodable {
  case session(AuthToken)
  case profile(ProviderEnrollment)

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let token = try? container.decode(AuthToken.self) {
      self = .session(token)
    } else {
      let profile = try container.decode(ProviderEnrollment.self)
      guard !profile.enrollment.isEmpty, !profile.email.isEmpty else { throw AuthError.invalidResponse }
      self = .profile(profile)
    }
  }
}

enum ProviderFailure: Error, Equatable {
  case cancelled, verifiedEmailRequired, emailInUse, usernameInUse, invalidProfile, failed

  init(response: Data, status: Int) {
    struct Detail: Decodable { let detail: String }
    let code = try? JSONDecoder().decode(Detail.self, from: response).detail
    switch (status, code) {
    case (422, "verified_email_required"): self = .verifiedEmailRequired
    case (422, _): self = .invalidProfile
    case (409, "email_in_use"): self = .emailInUse
    case (409, "username_in_use"): self = .usernameInUse
    default: self = .failed
    }
  }
}
