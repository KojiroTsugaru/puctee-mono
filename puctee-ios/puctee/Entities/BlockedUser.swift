import Foundation

struct BlockUserCreate: Encodable {
  let blockedUserId: Int
  let reason: String?

  enum CodingKeys: String, CodingKey {
    case blockedUserId = "blocked_user_id"
    case reason
  }
}

struct BlockStatus: Decodable, Equatable {
  let userId: Int
  let isBlocked: Bool
  let interactionAllowed: Bool?

  var canContact: Bool { !isBlocked && interactionAllowed != false }
}
