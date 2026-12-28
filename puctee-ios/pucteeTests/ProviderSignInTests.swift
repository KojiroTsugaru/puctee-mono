import Foundation
import Testing
import SwiftUI
@testable import puctee

private final class ProviderAccount: AccountManager {
  var saves = 0
  var loads = 0
  var uploads = 0
  var identity: ProviderIdentity?
  var photoFails = false
  var loadFails = false

  override func saveProviderSession(_ token: AuthToken, identity: ProviderIdentity) async {
    #expect(token.tokenType == "bearer" && token.accessToken == "access" && token.refreshToken == "refresh")
    self.identity = identity
    saves += 1
  }

  override func uploadProfileImage(imageData: Data?) async throws {
    #expect(saves == 1 && imageData != nil)
    uploads += 1
    if photoFails { throw URLError(.cannotConnectToHost) }
  }

  override func fetchCurrentUser() async {
    #expect(saves == 1)
    loads += 1
    if loadFails { return }
    let email = identity?.provider == .apple ? "a@privaterelay.appleid.com" : "a@example.com"
    currentUser = User(id: 8, email: email, displayName: "Alex", username: "alex")
    isAuthenticated = true
  }
}

/// Drive AuthService through its HTTP boundary. This protocol exists only in the test bundle.
private final class ProviderHTTP: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    let fields = (try? JSONDecoder().decode([String: String].self, from: body())) ?? [:]
    let (status, result) = response(to: fields)
    let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                   headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: try! JSONEncoder().encode(result))
    client?.urlProtocolDidFinishLoading(self)
  }

  private func body() -> Data {
    if let data = request.httpBody { return data }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var bytes = [UInt8](repeating: 0, count: 2048)
    let count = stream.read(&bytes, maxLength: bytes.count)
    return Data(bytes.prefix(max(0, count)))
  }

  private func response(to fields: [String: String]) -> (Int, [String: String]) {
    let token = ["access_token": "access", "refresh_token": "refresh", "token_type": "bearer"]
    guard request.httpMethod == "POST", let url = request.url, url.path.hasPrefix("/api/auth/provider/"),
          request.value(forHTTPHeaderField: "Authorization") == nil else { return (400, [:]) }
    switch url.lastPathComponent {
    case "challenge":
      guard fields.count == 1, ["apple", "google"].contains(fields["provider"]) else { return (400, [:]) }
      return (200, ["challenge": "private", "nonce": "public"])
    case "exchange":
      let apple = fields["provider"] == "apple"
      guard fields["challenge"] == "private", apple || fields["provider"] == "google",
            fields["authorization_code"] == (apple ? "code" : nil),
            fields.count == (apple ? 4 : 3) else { return (400, [:]) }
      switch fields["identity_token"] {
      case "known": return (200, token)
      case "fresh":
        return (200, ["enrollment": "single-use", "email": apple ? "a@privaterelay.appleid.com" : "a@example.com"])
      case "missing", "unverified": return (422, ["detail": "verified_email_required"])
      case "collision": return (409, ["detail": "email_in_use"])
      default: return (401, ["detail": "invalid_provider_credential"])
      }
    case "enroll":
      if fields["username"] == "taken" { return (409, ["detail": "username_in_use"]) }
      guard fields == ["enrollment": "single-use", "username": "alex", "display_name": "Alex"] else {
        return (422, [:])
      }
      return (200, token)
    default: return (400, [:])
    }
  }
}

@MainActor
struct ProviderSignInTests {
  @Test func nativeButtonResourcesAndSeparateRegisteredSchemes() throws {
    let info = Bundle.main.infoDictionary
    let ios = try #require(info?["GIDClientID"] as? String)
    let server = try #require(info?["GIDServerClientID"] as? String)
    let types = try #require(info?["CFBundleURLTypes"] as? [[String: Any]])
    let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    let callback = try #require(GoogleAuthorization.scheme)
    #expect(schemes.contains(callback) && schemes.contains("puctee"))
    #expect(callback != "puctee" && ios != server && server.hasSuffix(".apps.googleusercontent.com"))
    #expect(GoogleProviderButton.mark != nil)
    #expect(GoogleAuthorization.configured)
    #expect(UIFont(name: "GoogleSans-Medium", size: 16) != nil)
  }

  @Test(arguments: [true, false])
  func duplicateCallbackCannotClearOrCreateAnInvitation(pending: Bool) async throws {
    let google = GoogleAuthorization()
    let scheme = try #require(GoogleAuthorization.scheme)
    let callback = try #require(URL(string: scheme + ":/oauthredirect"))
    let invite = try #require(URL(string: "puctee://invite#" + String(repeating: "a", count: 32)))
    let invitation = Invitation()
    let original = pending ? Invitation.token(from: invite).map(Invitation.Credential.token) : nil
    if let original { invitation.receive(original, signedIn: false) }
    var calls = 0
    func route(_ url: URL) {
      pucteeApp.route(url, invitation: invitation, signedIn: false) { incoming in
        google.handle(incoming, using: { _ in calls += 1; return true })
      }
    }
    await google.duringAuthorization {
      route(callback)
      route(callback)
      #expect(calls == 1)
      #expect(invitation.credential == original && !invitation.presenting)
    }
    route(callback)
    #expect(calls == 1 && invitation.credential == original)
    #expect(Invitation.token(from: callback) == nil)
    route(invite)
    #expect(invitation.credential != nil && calls == 1)
  }

  private func makeModel() -> AuthViewModel {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ProviderHTTP.self]
    return AuthViewModel(service: AuthService(session: URLSession(configuration: config)))
  }

  private func credential(_ provider: AccountProvider, _ token: String, nonce: String, name: String? = nil) -> ProviderCredential {
    #expect(nonce == "public")
    return ProviderCredential(identityToken: token, authorizationCode: provider == .apple ? "code" : nil, subject: "native", name: name)
  }

  @Test(arguments: [AccountProvider.apple, .google])
  func verifiedSignupSavesOnceAndRecoversPhoto(provider: AccountProvider) async throws {
    let vm = makeModel()
    let account = ProviderAccount()
    vm.path = [.signupName]
    await vm.signIn(provider, using: account) { credential(provider, "fresh", nonce: $0, name: " Alex ") }
    let draft = try #require(vm.providerDraft)
    #expect(vm.path == [.signupName, .providerProfile])
    let address = provider == .apple ? "a@privaterelay.appleid.com" : "a@example.com"
    #expect(draft.verified.email == address && draft.displayName == "Alex")
    #expect(!draft.valid && account.saves == 0)
    draft.username = "alex"
    for scheme in [ColorScheme.light, .dark] {
      let language = scheme == .light ? "en" : "ja"
      let form = ProviderProfileView(vm: vm, draft: draft)
        .environment(\.locale, Locale(identifier: language))
        .environment(\.dynamicTypeSize, scheme == .light ? .large : .xxxLarge)
      try recordScreen(form, named: "\(provider.rawValue)-profile-\(language)", scheme: scheme)
    }
    draft.username = "taken"
    await vm.signup(using: account)
    #expect(vm.error != nil && account.saves == 0 && !vm.busy)
    draft.username = " alex "
    await vm.photo.loadSyntheticPortrait()
    account.photoFails = true
    await vm.signup(using: account)
    #expect(vm.photoUploadFailed && account.saves == 1 && account.loads == 0)
    account.photoFails = false
    await vm.signup(using: account)
    await vm.signup(using: account)
    #expect(account.saves == 1 && account.loads == 1 && account.uploads == 2 && account.isAuthenticated)
    #expect(account.identity == ProviderIdentity(provider: provider, subject: "native"))
  }

  @Test(arguments: [AccountProvider.apple, .google])
  func returningWithoutProfileKeepsInvitationUntilExplicitJoin(provider: AccountProvider) async {
    let vm = makeModel()
    let account = ProviderAccount()
    let invitation = Invitation()
    invitation.receive(.token(String(repeating: "x", count: 32)), signedIn: false)
    vm.path = [.login]
    await vm.signIn(provider, using: account) { nonce in
      #expect(invitation.credential != nil && !invitation.presenting)
      return credential(provider, "known", nonce: nonce)
    }
    #expect(vm.providerDraft == nil && vm.providerIssue == nil)
    #expect(account.saves == 1 && account.loads == 1 && account.isAuthenticated)
    invitation.accountChanged(from: nil, to: account.currentUser?.id)
    #expect(invitation.credential != nil && invitation.presenting)
    invitation.accountChanged(from: account.currentUser?.id, to: nil)
    #expect(invitation.credential == nil && !invitation.presenting)
  }

  @Test(arguments: [AccountProvider.apple, .google])
  func interruptedReturnRetriesLoadingWithoutAnotherAuthorization(provider: AccountProvider) async {
    let vm = makeModel()
    let account = ProviderAccount()
    account.loadFails = true
    await vm.signIn(provider, using: account) { credential(provider, "known", nonce: $0) }
    #expect(vm.error != nil && !account.isAuthenticated)
    account.loadFails = false
    await vm.signIn(provider, using: account) { _ in
      Issue.record("The issued session must survive an interrupted profile load")
      throw ProviderFailure.cancelled
    }
    #expect(account.saves == 1 && account.loads == 2 && account.isAuthenticated)
  }

  @Test(arguments: [AccountProvider.apple, .google], ["missing", "unverified", "rejected", "collision"])
  func unsuccessfulExchangeNeverStartsAProfile(provider: AccountProvider, reason: String) async {
    let vm = makeModel()
    let account = ProviderAccount()
    await vm.signIn(provider, using: account) { credential(provider, reason, nonce: $0) }
    let expected: ProviderFailure = switch reason {
    case "collision": .emailInUse
    case "rejected": .failed
    default: .verifiedEmailRequired
    }
    #expect(vm.providerIssue?.failure == expected)
    #expect(vm.providerDraft == nil && account.saves == 0 && account.loads == 0)
    vm.chooseEmail(login: reason == "collision")
    #expect(vm.path == [reason == "collision" ? .login : .signupName])
  }

  @Test(arguments: [AccountProvider.apple, .google])
  func cancellationAndBackDuringAuthorizationCannotRegister(provider: AccountProvider) async throws {
    let vm = makeModel()
    let account = ProviderAccount()
    await vm.signIn(provider, using: account) { _ in throw ProviderFailure.cancelled }
    #expect(vm.providerDraft == nil && vm.providerIssue == nil && !vm.busy)
    vm.path = [.login]
    await vm.signIn(provider, using: account) { nonce in
      vm.path = []
      return credential(provider, "known", nonce: nonce)
    }
    #expect(account.saves == 0 && account.loads == 0 && !vm.busy)
    await vm.signIn(provider, using: account) { credential(provider, "fresh", nonce: $0) }
    let draft = try #require(vm.providerDraft)
    #expect(draft.displayName.isEmpty)
    vm.path.removeLast()
    #expect(vm.providerDraft == nil && vm.photo.data == nil && account.saves == 0)
  }
}
