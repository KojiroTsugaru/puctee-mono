import AuthenticationServices
import Kingfisher
import SwiftUI

@MainActor @Observable class AccountManager {
  var currentUser: User? {
    didSet {
      if oldValue?.id != currentUser?.id {
        session = UUID()
        uploading = false
      }
    }
  }
  var isAuthenticated = false
  var didRestoreSession = false
  var manualRevocation: AccountProvider?
  private(set) var session = UUID()
  private var uploading = false
  private let readAccount: @MainActor () async throws -> User
  private let upload: @MainActor (Data) async throws -> URL

  init(readAccount: @escaping @MainActor () async throws -> User = {
    try await UserService.shared.fetchCurrentUser()
  }, upload: @escaping @MainActor (Data) async throws -> URL = {
    try await UserService.shared.uploadProfileImage(imageData: $0).url
  }) {
    self.readAccount = readAccount
    self.upload = upload
  }

  func saveProviderSession(_ token: AuthToken, identity: ProviderIdentity) async {
    await AuthService.shared.saveTokens(token, identity: identity)
  }

  func checkAppleCredential() async {
    let ticket = session
    guard currentUser != nil, let identity = AuthService.providerIdentity, identity.provider == .apple,
          let state = try? await ASAuthorizationAppleIDProvider().credentialState(forUserID: identity.subject),
          state == .revoked || state == .notFound,
          ticket == session, AuthService.providerIdentity == identity else { return }
    // Revocation ends this device’s session even if the network is unavailable.
    do { try await logout() } catch { await endSession(ticket) }
  }

  func signup(username: String, displayName: String, email: String, password: String) async throws {
    _ = try await AuthService.shared.signup(email: email, displayName: displayName,
                                            username: username, password: password)
  }

  func login(email: String, password: String) async throws {
    _ = try await AuthService.shared.login(email: email, password: password)
    await fetchCurrentUser()
    guard currentUser != nil else { throw AuthError.invalidResponse }
  }

  private func endSession(_ ticket: UUID) async {
    guard session == ticket else { return }
    await AuthService.shared.endSession()
    guard session == ticket else { return }
    currentUser = nil
    isAuthenticated = false
  }

  func logout() async throws {
    guard currentUser != nil else { return }
    let ticket = session
    let provider = AuthService.providerIdentity?.provider
    do {
      try await AuthService.shared.logout()
    } catch AuthError.serverError(401) {
      // A retry after a lost acknowledgement may already be signed out remotely.
    }
    guard ticket == session else { return }
    if provider == .google { GoogleAuthorization.signOut() }
    await endSession(ticket)
  }

  func fetchCurrentUser() async {
    let ticket = session
    do {
      let user = try await readAccount()
      guard session == ticket, !Task.isCancelled,
            currentUser == nil || currentUser?.id == user.id else { return }
      currentUser = user
      isAuthenticated = true
    } catch {
      guard session == ticket, !Task.isCancelled else { return }
      currentUser = nil
      isAuthenticated = false
    }
  }

  func fetchUser(id: Int) async -> User? {
    let ticket = session
    let profile = try? await UserService.shared.fetchUser(id: id)
    return session == ticket && !Task.isCancelled ? profile : nil
  }

  /// During signup the token is saved before the first profile read.
  /// Only a replacement by an existing owner changes a visible portrait.
  func uploadProfileImage(imageData: Data?) async throws {
    guard let imageData else { return }
    guard !uploading else { throw AuthError.invalidResponse }
    let ticket = session
    uploading = true
    defer { if ticket == session { uploading = false } }
    let saved = try await upload(imageData)
    guard ticket == session else { throw CancellationError() }
    guard var user = currentUser else { return }
    let old = user.profileImageUrl
    var components = URLComponents(url: saved, resolvingAgainstBaseURL: false)
    var items = (components?.queryItems ?? []).filter { $0.name != "v" }
    items.append(URLQueryItem(name: "v", value: UUID().uuidString))
    components?.queryItems = items
    user.profileImageUrl = components?.url ?? saved
    currentUser = user
    // The store can replace bytes at a stable URL. Evict both the displayed
    // variant and the canonical URL used by a fresh profile or roster read.
    for url in Set([old, saved].compactMap({ $0 })) {
      try? await ImageCache.default.removeImage(forKey: url.absoluteString)
    }
  }

  func restoreSession() async {
    await fetchCurrentUser()
    didRestoreSession = true
    await checkAppleCredential()
  }

  func deleteAccount() async throws {
    guard currentUser != nil else { throw AuthError.invalidResponse }
    let ticket = session
    let identity = AuthService.providerIdentity
    var manual = try await UserService.shared.deleteAccount()
    guard ticket == session else { return }
    if let identity, identity.provider == .google,
       !(await GoogleAuthorization.disconnect(identity: identity)) {
      manual = .google
    }
    guard ticket == session else { return }
    manualRevocation = manual
    await endSession(ticket)
  }
}

extension EnvironmentValues {
  var accountManager: AccountManager {
    get { self[AccountManagerKey.self] }
    set { self[AccountManagerKey.self] = newValue }
  }
}

@MainActor private struct AccountManagerKey: @preconcurrency EnvironmentKey {
  static let defaultValue = AccountManager()
}
