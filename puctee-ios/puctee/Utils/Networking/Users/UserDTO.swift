//
//  UserDTO.swift
//  puctee
//
//  Created by kj on 5/12/25.
//

import Foundation

struct UserAll: Codable {
  let id: Int
  let email: String
  let displayName: String
  let username: String
  let isActive: Bool
  let profileImageUrl: URL?
}

struct ProfileImageResponse: Codable {
  let message: String
  let url: URL
}

