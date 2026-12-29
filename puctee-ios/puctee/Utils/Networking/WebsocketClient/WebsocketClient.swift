import Foundation

/// AuthService coalesces refreshes within one account. Never reuse a bearer
/// across a session change or put personal data in a WebSocket URL.
enum WebsocketClient {
  static func request(plan: Int, start: Date, method: String) async throws -> URLRequest {
    // The local SQLite fixture has no relay. Do not send any device samples.
    guard !Env.localJourney else { throw URLError(.notConnectedToInternet) }
    var request = try prepare(plan: plan, start: start, method: method)
    try await AuthService.shared.authorizedRequest(&request)
    try Task.checkCancellation()
    guard request.value(forHTTPHeaderField: "Authorization") != nil else {
      throw URLError(.userAuthenticationRequired)
    }
    return request
  }

  static func prepare(plan: Int, start: Date, method: String) throws -> URLRequest {
    guard var components = URLComponents(string: Env.API.baseURL + "plans/\(plan)/live"),
          let scheme = components.scheme, ["https", "http"].contains(scheme) else {
      throw URLError(.badURL)
    }
    if method == "GET" { components.scheme = scheme == "https" ? "wss" : "ws" }
    guard let url = components.url else { throw URLError(.badURL) }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
    request.httpMethod = method
    request.setValue(String(Int(start.timeIntervalSince1970)), forHTTPHeaderField: "X-Plan-Start")
    return request
  }

  static func send(_ request: URLRequest) async throws -> Int {
    let (_, response) = try await URLSession.shared.data(for: request)
    guard let result = response as? HTTPURLResponse else { throw AuthError.invalidResponse }
    return result.statusCode
  }
}
