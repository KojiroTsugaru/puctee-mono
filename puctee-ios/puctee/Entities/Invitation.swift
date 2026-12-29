import Foundation
import Combine

struct PreviewDetails: Identifiable, Decodable, Equatable {
  let id: Int
  let title: String
  let host: String
  let startTime: Date
  let place: String?
  let penalty: String?
}

/// Credentials and authorized previews live only in this sign-in session.
/// Presentation identity is independent of the secret, including for deep links.
@MainActor
final class Invitation: ObservableObject {
  static let shared = Invitation()
  typealias Post = @MainActor (String, [String: String]) async throws -> Data

  enum Credential: Equatable {
    case token(String)
    case code(String)

    static func typed(_ input: String) -> Self? {
      let compact = input.filter { !$0.isWhitespace }
      guard compact.utf8.count == 16, compact.utf8.allSatisfy({ $0 < 128 }) else { return nil }
      let code = compact.uppercased()
      guard code.allSatisfy({ "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".contains($0) }) else { return nil }
      return .code(code)
    }

    var fields: [String: String] {
      switch self {
      case let .code(code): ["code": code]
      case let .token(token): ["token": token]
      }
    }
  }

  enum Failure { case network, restricted, expired, invalid }
  private struct Entry {
    let revision = UUID()
    let preview: PreviewDetails
    let credential: Credential
  }
  private struct Accepted: Decodable { let id: Int }

  @Published private(set) var presenting = false
  @Published private(set) var presentationID = UUID()
  @Published private(set) var credential: Credential?
  @Published private(set) var preview: PreviewDetails?
  @Published private(set) var loading = false
  @Published private(set) var joining = false
  @Published private(set) var failure: Failure?
  @Published private var retained: [Int: Entry] = [:]
  @Published var destination: Int?
  private var accepted: Int?
  private var expected: Int?
  private var owner: Int?
  private let post: Post
  private let now: () -> Date

  init(now: @escaping () -> Date = { Date() },
       post: @escaping Post = { try await Invitation.send($0, fields: $1) }) {
    self.now = now
    self.post = post
  }

  nonisolated static func token(from url: URL) -> String? {
    guard url.scheme == "puctee", url.host == "invite", url.path.isEmpty, url.query == nil,
          url.user == nil, url.password == nil, url.port == nil,
          let token = url.fragment, token.utf8.count == 32,
          token.range(of: "^[A-Za-z0-9_-]{32}$", options: .regularExpression) != nil,
          url.absoluteString == "puctee://invite#" + token else { return nil }
    return token
  }

  var pendingSignIn: Bool { owner == nil && credential != nil }

  var previews: [PreviewDetails] {
    let date = now()
    return retained.values.map(\.preview).filter { $0.startTime > date }
      .sorted { ($0.startTime, $0.id) < ($1.startTime, $1.id) }
  }

  var nextExpiry: Date? { retained.values.map(\.preview.startTime).min() }

  func accountChanged(from previous: Int?, to current: Int?) {
    if previous != nil && previous != current {
      close()
      retained = [:]
      destination = nil
      accepted = nil
    }
    owner = current
    if current != nil && credential != nil { presenting = true }
  }

  /// Called for a verified URL format or a complete code. Before authentication
  /// only the request to review an invitation is shown.
  func receive(_ credential: Credential, signedIn: Bool) {
    guard !joining else { return }
    begin(credential, present: signedIn)
  }

  func enterCode() {
    guard !joining else { return }
    begin(nil, present: true)
  }

  func reopen(id: Int) {
    expire()
    guard owner != nil, !joining, let entry = retained[id] else { return }
    begin(entry.credential, present: true, expected: id)
  }

  /// Closing, including by an interactive swipe, preserves authorized entries.
  func close() {
    begin(nil, present: false)
  }

  func discard() {
    removeCurrent()
    close()
  }

  func didDismiss() {
    if let accepted {
      self.accepted = nil
      destination = accepted
    }
  }

  func expire() {
    let date = now()
    let expired = retained.filter { $0.value.preview.startTime <= date }.map(\.key)
    for id in expired {
      retained[id] = nil
      if expected == id || preview?.id == id {
        // A submission before the cutoff can still receive a valid acknowledgement.
        // Expire the private details immediately without losing that response.
        if joining {
          reject(.expired)
        } else {
          begin(nil, present: presenting)
          failure = .expired
        }
      }
    }
  }

  private func begin(_ key: Credential?, present: Bool, expected: Int? = nil) {
    presentationID = UUID()
    self.expected = expected
    credential = key
    preview = nil
    failure = nil
    loading = false
    joining = false
    presenting = present
  }

  private func removeCurrent() {
    if let id = expected ?? preview?.id { retained[id] = nil }
    if let credential { retained = retained.filter { $0.value.credential != credential } }
  }

  private func read(_ key: Credential, expected: Int?) async throws -> PreviewDetails {
    let data = try await post("preview", key.fields)
    let details = try SnakeCaseJSONDecoder().decode(PreviewDetails.self, from: data)
    guard details.id > 0, expected == nil || expected == details.id else { throw AuthError.serverError(422) }
    guard details.startTime > now() else { throw AuthError.serverError(410) }
    return details
  }

  /// A preview has a display name, not the host's account ID. Recheck
  /// permissions without opening the sheet or discarding unrelated invites.
  func recheckAccess() async {
    guard let owner else { return }
    for (id, entry) in retained {
      guard owner == self.owner, !Task.isCancelled else { return }
      guard retained[id]?.revision == entry.revision else { continue }
      do {
        let details = try await read(entry.credential, expected: id)
        guard retained[id]?.revision == entry.revision, !Task.isCancelled else { continue }
        retained[id] = Entry(preview: details, credential: entry.credential)
      } catch {
        guard retained[id]?.revision == entry.revision, !Task.isCancelled,
              let reason = rejection(error) else { continue }
        retained[id] = nil
        if expected == id && !joining { reject(reason) }
      }
    }
  }

  /// Every reopen revalidates the original credential before rendering details.
  func load() async {
    guard owner != nil, presenting, !loading, !joining, preview == nil, let credential else { return }
    let session = presentationID
    loading = true
    failure = nil
    defer { if session == presentationID { loading = false } }
    do {
      let details = try await read(credential, expected: expected)
      guard session == presentationID, !Task.isCancelled else { return }
      expected = details.id
      retained[details.id] = Entry(preview: details, credential: credential)
      preview = details
    } catch {
      if session == presentationID, !Task.isCancelled { handle(error) }
    }
  }

  func join() async -> Bool {
    expire()
    guard owner != nil, presenting, !loading, !joining, let credential, let preview else { return false }
    let session = presentationID
    joining = true
    failure = nil
    defer { if session == presentationID { joining = false } }
    do {
      let data = try await post("\(preview.id)/join", credential.fields)
      guard session == presentationID, !Task.isCancelled else { return false }
      let result = try JSONDecoder().decode(Accepted.self, from: data)
      guard result.id == preview.id else { throw AuthError.invalidResponse }
      removeCurrent()
      accepted = result.id
      close()
      return true
    } catch {
      if session == presentationID, !Task.isCancelled {
        if preview.startTime <= now() { reject(.expired) }
        else { handle(error) }
      }
      return false
    }
  }

  private func handle(_ error: Error) {
    if let reason = rejection(error) { reject(reason) }
    else { failure = .network }
  }

  private func rejection(_ error: Error) -> Failure? {
    switch error {
    case AuthError.serverError(403): .restricted
    case AuthError.serverError(404), AuthError.serverError(422): .invalid
    case AuthError.serverError(410): .expired
    default: nil
    }
  }

  private func reject(_ reason: Failure) {
    removeCurrent()
    expected = nil
    credential = nil
    preview = nil
    failure = reason
  }

  @discardableResult
  static func send(_ path: String, method: String = "POST", fields: [String: Any]? = nil) async throws -> Data {
    guard let url = URL(string: Env.API.baseURL + "plans/" + path) else { throw AuthError.badURL }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let fields { request.httpBody = try JSONSerialization.data(withJSONObject: fields) }
    return try await APIClient.shared.request(for: request).0
  }
}
