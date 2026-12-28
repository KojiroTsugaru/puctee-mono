//
//  AccountManager.swift
//  puctee
//
//  Created by kj on 5/8/25.
//
import SwiftUI
import Observation
import Kingfisher
import AuthenticationServices

@Observable class AccountManager {
  var currentUser: User? = nil
  var isAuthenticated: Bool = false
  var didRestoreSession = false
  var manualRevocation: AccountProvider?

  func saveProviderSession(_ token: AuthToken, identity: ProviderIdentity) async {
    await AuthService.shared.saveTokens(token, identity: identity)
  }

  @MainActor
  func checkAppleCredential() async {
    guard let id = currentUser?.id, let identity = AuthService.providerIdentity,
          identity.provider == .apple else { return }
    guard let state = try? await ASAuthorizationAppleIDProvider().credentialState(forUserID: identity.subject),
          state == .revoked || state == .notFound,
          currentUser?.id == id, AuthService.providerIdentity == identity else { return }
    // A revoked Apple credential must also end this device's Puctee session when offline.
    await logout()
    if currentUser?.id == id, AuthService.providerIdentity == identity {
      AuthService.clearSession()
      currentUser = nil
      isAuthenticated = false
    }
  }
  
  func signup(username: String,
              displayName: String,
              email: String,
              password: String) async throws {
    let _ = try await AuthService.shared.signup(
      email: email,
      displayName: displayName,
      username: username,
      password: password
    )
  }
  
  /// login with email
  func login(email: String, password: String) async throws {
    _ = try await AuthService.shared.login(email: email, password: password)
    await fetchCurrentUser()
    guard currentUser != nil else { throw AuthError.invalidResponse }
  }
  
  /// login with username
  func login(username: String, password: String) async {
    do {
      let _ = try await AuthService.shared.login(username: username, password: password)
      await fetchCurrentUser()
    } catch {
      print("Login failed: \(error)")
    }
  }
  
  /// logout
  func logout() async {
    do {
      let provider = AuthService.providerIdentity?.provider
      try await AuthService.shared.logout()
      if provider == .google { await GoogleAuthorization.signOut() }
      currentUser = nil
      isAuthenticated = false
    } catch {
      print("Logout failed: \(error)")
    }
  }
  
  /// fetch current user -> refresh on main thread
  func fetchCurrentUser() async {
    do {
      let user = try await UserService.shared.fetchCurrentUser()
      await MainActor.run {
        self.currentUser = user
        self.isAuthenticated = true
      }
    } catch {
      print("Fetch current user failed: \(error)")
      
      /// If the user cannot be retrieved, send them to the login screen just in case.
      await MainActor.run {
        self.currentUser = nil
        self.isAuthenticated = false
      }
    }
  }
  
  /// fetch user by user id
  func fetchUser(id: Int) async -> User? {
    do {
      return try await UserService.shared.fetchUser(id: id)
    } catch {
      print("Fetch user \(id) failed: \(error)")
      return nil
    }
  }
  
  /// Upload a profile image and save the URL returned by the backend.
  func uploadProfileImage(imageData: Data?) async throws {
    guard let imageData else { return }

    // Cache cleanup is best-effort. Kingfisher can retain a cache key after the
    // corresponding file has already been evicted from disk.
    if let urlString = self.currentUser?.profileImageUrl?.absoluteString {
      try? await ImageCache.default.removeImage(forKey: urlString)
    }
    
    // make a request to update image
    let response = try await UserService.shared.uploadProfileImage(imageData: imageData)
    
    // add cacheBuster to fource refresh KFImage on all screens
    let cacheBuster = "?v=\(Int(Date().timeIntervalSince1970))"
    let bustedUrlString = response.url.absoluteString + cacheBuster
    guard let bustedUrl = URL(string: bustedUrlString) else { return }
    
    await MainActor.run {
      guard var user = self.currentUser else { return }
      user.profileImageUrl = bustedUrl
      // Replace the value so Observation invalidates every view reading
      // currentUser, rather than relying on a nested optional mutation.
      self.currentUser = user
    }
  }
  /// Called when the app starts or when ContentView appears.
  /// If the token is within its validity period, fetch the currentUser and set isAuthenticated = true without requiring a re-login.
  func restoreSession() async {
    
    // It's Ok to call fetchCurrentUser() only
    // This func is checking if refresh token (exp 30 days) is still valid.
    // If refresh token is not valid, then currentUser stays as nil and signup view appears.
    // If refresh token is valid, go to home view.
    await fetchCurrentUser()
    await MainActor.run { self.didRestoreSession = true }
    await checkAppleCredential()
  }
  
  /// delete account
  func deleteAccount() async throws {
    let identity = AuthService.providerIdentity
    var manual = try await UserService.shared.deleteAccount()
    AuthService.clearSession()
    if let identity, identity.provider == .google,
       !(await GoogleAuthorization.disconnect(identity: identity)) {
      manual = .google
    }
    let notice = manual
    await MainActor.run {
      self.manualRevocation = notice
      self.currentUser = nil
      self.isAuthenticated = false
    }
  }
}

// MARK: Environment Key
extension EnvironmentValues {
  var accountManager: AccountManager {
    get {
      self[AccountManagerKey.self]
    } set {
      self[AccountManagerKey.self] = newValue
    }
  }
}

private struct AccountManagerKey: EnvironmentKey {
  static let defaultValue: AccountManager = AccountManager()
}
