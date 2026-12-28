import Foundation

struct FriendService {
  static let shared = FriendService()

  private func request(_ path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
    guard let url = URL(string: Env.API.baseURL + "friends/" + path) else { throw AuthError.badURL }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    request.httpMethod = method
    if let body {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    return try await APIClient.shared.request(for: request).0
  }

  func fetchFriends() async throws -> [User] {
    try await SnakeCaseJSONDecoder().decode([User].self, from: request("list"))
  }

  func fetchReceivedInvites() async throws -> [FriendInvite] {
    let data = try await request("friend-invites/received")
    return try SnakeCaseJSONDecoder().decode([FriendInvite].self, from: data)
  }

  func fetchSentInvites() async throws -> [FriendInvite] {
    let data = try await request("friend-invites/sent")
    return try SnakeCaseJSONDecoder().decode([FriendInvite].self, from: data)
  }

  func sendInvite(to receiverId: Int) async throws -> FriendInvite {
    let body = try JSONEncoder().encode(["receiver_id": receiverId])
    let data = try await request("friend-invites", method: "POST", body: body)
    return try SnakeCaseJSONDecoder().decode(FriendInvite.self, from: data)
  }

  func respond(to id: Int, accept: Bool) async throws {
    let action = accept ? "accept" : "decline"
    _ = try await request("friend-invites/\(id)/\(action)", method: "POST")
  }

  func removeFriend(friendId: Int) async throws {
    _ = try await request("\(friendId)", method: "DELETE")
  }
}
