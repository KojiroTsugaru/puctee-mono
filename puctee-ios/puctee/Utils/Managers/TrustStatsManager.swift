import SwiftUI

@Observable final class TrustStatsManager {
  enum State: Equatable {
    case idle, loading, loaded(TrustStats), failed
  }

  private var owner: Int?
  private var current = State.idle
  private var revision = UUID()
  private let load: () async throws -> TrustStats

  init(load: @escaping () async throws -> TrustStats = { try await UserService.shared.fetchTrustStats() }) {
    self.load = load
  }

  func state(for id: Int?) -> State {
    guard let id, owner == id else { return .idle }
    return current
  }

  @MainActor
  func fetchTrustStats(for account: AccountManager, refresh: Bool = false) async {
    guard let id = account.currentUser?.id else { return }
    guard refresh || state(for: id) == .idle else { return }
    let token = UUID()
    revision = token
    owner = id
    current = .loading
    // The same read serves Home and Profile, even when the initiating
    // screen disappears during navigation.
    let result = await Task { () -> State in
      do { return .loaded(try await load()) }
      catch { return .failed }
    }.value
    guard token == revision else { return }
    current = account.currentUser?.id == id ? result : .idle
  }
}

// MARK: Environment Key
extension EnvironmentValues {
  var trustStatsManager: TrustStatsManager {
    get {
      self[TrustStatsManagerKey.self]
    } set {
      self[TrustStatsManagerKey.self] = newValue
    }
  }
}

private struct TrustStatsManagerKey: EnvironmentKey {
  static let defaultValue: TrustStatsManager = TrustStatsManager()
}
