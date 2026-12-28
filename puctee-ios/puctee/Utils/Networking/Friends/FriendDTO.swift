import Foundation

struct FriendInvite: Identifiable, Decodable, Equatable {
  let id: Int
  let senderId: Int
  let receiverId: Int
  let status: String
  let createdAt: Date?
  let sender: User?
}
