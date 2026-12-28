import Foundation

struct ModerationService {
  static let shared = ModerationService()

  private func request(_ path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
    guard let url = URL(string: Env.API.baseURL + "moderation/" + path) else { throw AuthError.badURL }
    return try await APIClient.shared.request(url: url, method: method, json: body).0
  }

  func reportContent(_ report: ContentReportCreate) async throws {
    _ = try await request("reports", method: "POST", body: JSONEncoder().encode(report))
  }

  func getMyReports() async throws -> [ContentReportResponse] {
    try await SnakeCaseJSONDecoder().decode([ContentReportResponse].self, from: request("reports/my-reports"))
  }

  func blockUser(userId: Int) async throws {
    let body = try JSONEncoder().encode(BlockUserCreate(blockedUserId: userId, reason: nil))
    _ = try await request("block", method: "POST", body: body)
  }

  func unblockUser(userId: Int) async throws {
    _ = try await request("block/\(userId)", method: "DELETE")
  }

  func getBlockedUsers() async throws -> [User] {
    try await SnakeCaseJSONDecoder().decode([User].self, from: request("blocked-users"))
  }

  func blockStatus(userId: Int) async throws -> BlockStatus {
    let data = try await request("is-blocked/\(userId)")
    let status = try SnakeCaseJSONDecoder().decode(BlockStatus.self, from: data)
    guard status.userId == userId else { throw AuthError.invalidResponse }
    return status
  }
}
