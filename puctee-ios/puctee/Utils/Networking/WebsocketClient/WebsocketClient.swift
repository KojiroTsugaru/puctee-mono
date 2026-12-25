import Foundation

/// The same Puctee bearer session authenticates the HTTP and WebSocket paths.
@MainActor
enum WebsocketClient {
  private static var authorizing: Task<String, Error>?

  static func request(plan: Int, method: String) async throws -> URLRequest {
    guard var components = URLComponents(string: Env.API.baseURL + "plans/\(plan)/live"),
          let scheme = components.scheme, ["https", "http"].contains(scheme) else {
      throw URLError(.badURL)
    }
    if method == "GET" { components.scheme = scheme == "https" ? "wss" : "ws" }
    guard let url = components.url else { throw URLError(.badURL) }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
    request.httpMethod = method
    // Concurrent plans must not rotate the same refresh token twice.
    if authorizing == nil {
      authorizing = Task {
        defer { authorizing = nil }
        var authorized = URLRequest(url: url)
        try await AuthService.shared.authorizedRequest(&authorized)
        guard let bearer = authorized.value(forHTTPHeaderField: "Authorization") else {
          throw URLError(.userAuthenticationRequired)
        }
        return bearer
      }
    }
    let bearer = try await authorizing!.value
    try Task.checkCancellation()
    request.setValue(bearer, forHTTPHeaderField: "Authorization")
    return request
  }
}
