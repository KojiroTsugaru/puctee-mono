import SwiftUI
import Testing
@testable import puctee

// These local HTTP cases share the app’s real session store.
@Suite(.serialized) @MainActor
struct AccountSafetyTests {
  @Test(arguments: ContentReportType.allCases)
  func reportMatchesAPI(_ type: ContentReportType) throws {
    let report = ContentReportCreate(reportedUserId: 41, contentType: type, contentId: 82,
                                     reason: .hateSpeech, description: "Example")
    let data = try JSONEncoder().encode(report)
    let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(body["reported_user_id"] as? Int == 41)
    #expect(body["content_type"] as? String == type.rawValue)
    #expect(body["content_id"] as? Int == 82)
    #expect(body["reason"] as? String == "hate_speech")
    #expect(body["description"] as? String == "Example")
  }

  @Test func blockMatchesAPI() throws {
    let data = try JSONEncoder().encode(BlockUserCreate(blockedUserId: 41, reason: nil))
    let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Int])
    #expect(body == ["blocked_user_id": 41])
  }
}

extension AccountSafetyTests {
  private var first: User { User(id: 11, email: "", displayName: "Blair", username: "blair") }
  private var other: User { User(id: 12, email: "", displayName: "Casey", username: "casey") }

  @Test func statusAcceptsMixedFieldsAndNoContactInEitherDirection() throws {
    for mine in [true, false] {
      let data = try JSONSerialization.data(withJSONObject:
        ["is_blocked": mine, "user_id": 12, "interaction_allowed": false])
      let status = try SnakeCaseJSONDecoder().decode(BlockStatus.self, from: data)
      #expect(status.userId == 12 && status.isBlocked == mine && !status.canContact)
    }
  }

  @Test func previousSessionCannotRestoreItsProfileOrPhoto() async throws {
    let url = try #require(URL(string: "https://example.org/portrait.jpg"))
    var portrait: CheckedContinuation<URL, Never>?
    var profile: CheckedContinuation<User, Never>?
    let account = AccountManager(readAccount: {
      await withCheckedContinuation { profile = $0 }
    }, upload: { _ in
      await withCheckedContinuation { portrait = $0 }
    })
    account.currentUser = first
    let read = Task { await account.fetchCurrentUser() }
    let save = Task { try? await account.uploadProfileImage(imageData: Data([0])) }
    while portrait == nil || profile == nil { await Task.yield() }
    account.currentUser = nil
    account.currentUser = other
    portrait?.resume(returning: url)
    await save.value
    #expect(account.currentUser == other)
    profile?.resume(returning: first)
    await read.value
    #expect(account.currentUser == other)
  }

  @Test func photoRetryProcessesOneSubmissionAtATimeAndKeepsQuery() async throws {
    let url = try #require(URL(string: "https://example.org/portrait?size=small"))
    var attempts = 0
    var pending: CheckedContinuation<URL, Never>?
    let account = AccountManager(upload: { _ in
      attempts += 1
      if attempts == 1 { throw URLError(.notConnectedToInternet) }
      if attempts > 2 { return url }
      return await withCheckedContinuation { pending = $0 }
    })
    account.currentUser = first
    try await account.uploadProfileImage(imageData: nil)
    #expect(attempts == 0)
    do {
      try await account.uploadProfileImage(imageData: Data([1]))
      Issue.record("An upload failure must keep the sheet open for retry")
    } catch { #expect(account.currentUser == first) }
    let retry = Task { try await account.uploadProfileImage(imageData: Data([1])) }
    while pending == nil { await Task.yield() }
    try? await account.uploadProfileImage(imageData: Data([1]))
    pending?.resume(returning: url)
    try await retry.value
    #expect(attempts == 2)
    let saved = try #require(account.currentUser?.profileImageUrl)
    let query = URLComponents(url: saved, resolvingAgainstBaseURL: false)?.queryItems
    #expect(query?.first?.value == "small")
    #expect(query?.last?.name == "v")
    #expect(account.currentUser?.id == first.id)
  }
}

extension PhotoSelection {
  func loadSyntheticPortrait() async {
    let portrait = UIGraphicsImageRenderer(size: CGSize(width: 72, height: 72)).image { context in
      UIColor.systemTeal.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 72, height: 72))
      UIColor.white.setFill()
      context.cgContext.fillEllipse(in: CGRect(x: 20, y: 20, width: 32, height: 32))
    }
    await load { portrait.pngData() }
    #expect(data != nil && !failed)
  }
}

extension AccountSafetyTests {
  /// Exercise the app's multipart encoder, authentication, storage failure
  /// and subsequent account read with a synthetic image and local account.
  @Test func profilePhotoAcrossRetryAndRelaunch() async throws {
    try #require(Env.localJourney && Env.API.baseURL == "http://127.0.0.1:18765/api/")
    let failure = try #require(URL(string: "http://127.0.0.1:18765/fixture/fail-account/photo"))
    let name = "photo" + UUID().uuidString.prefix(10).lowercased()
    let account = AccountManager()
    defer { AuthService.clearSession() }
    try await account.signup(username: name, displayName: "Blair", email: name + "@example.com",
                             password: "Fixture1" + name)
    await account.fetchCurrentUser()
    let owner = try #require(account.currentUser?.id)
    let selection = PhotoSelection()
    await selection.loadSyntheticPortrait()
    let jpeg = try #require(selection.data)
    _ = try await APIClient.shared.request(url: failure, method: "POST")
    do {
      try await account.uploadProfileImage(imageData: jpeg)
      Issue.record("The failed upload must not be acknowledged")
    } catch AuthError.serverError(503) {}
    #expect(selection.data == jpeg && account.currentUser?.profileImageUrl == nil)
    try await account.uploadProfileImage(imageData: jpeg)
    let current = try #require(account.currentUser?.profileImageUrl)
    let restored = AccountManager()
    await restored.restoreSession()
    let saved = try #require(restored.currentUser?.profileImageUrl)
    #expect(restored.currentUser?.id == owner && saved.path == current.path)
    try #require(saved.host == "127.0.0.1" && saved.port == 18765)
    let (data, _) = try await URLSession.shared.data(from: saved)
    #expect(UIImage(data: data) != nil)
    try await restored.logout()
    let signedOut = AccountManager()
    await signedOut.restoreSession()
    #expect(signedOut.currentUser == nil && signedOut.didRestoreSession && !signedOut.isAuthenticated)
  }
}

extension AccountSafetyTests {
  @Test func blockingWhileFriendsAreOfflineDoesNotEraseUnrelatedFriends() async throws {
    try #require(Env.localJourney && Env.API.baseURL == "http://127.0.0.1:18765/api/")
    func seed() async throws -> [String: String] {
      let url = try #require(URL(string: "http://127.0.0.1:18765/fixture/profile"))
      let (data, _) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
      return try JSONDecoder().decode([String: String].self, from: data)
    }
    let first = try await seed()
    let other = try await seed()
    let peer = User(id: try #require(Int(other["hostId"] ?? "")), email: "", displayName: "Casey", username: "casey")
    let account = AccountManager()
    defer { AuthService.clearSession() }
    try await account.login(email: try #require(first["email"]), password: try #require(first["password"]))
    let friends = FriendManager()
    await friends.contacts.fetch { throw URLError(.notConnectedToInternet) }
    try await friends.setBlocked(true, user: peer, plans: PlanManager(accountManager: account))
    #expect(!friends.ready && friends.contacts.failed)
    await friends.loadRelationships()
    #expect(friends.ready && !friends.loadFailed)
    let existingFriend = try #require(Int(first["hostId"] ?? ""))
    #expect(friends.contacts.rows.map(\.id) == [existingFriend])
    try await account.logout()
  }

  @Test func japaneseSafetyControlsAtLargeSizes() throws {
    let account = AccountManager()
    account.currentUser = User(id: 9, email: "", displayName: "ひまわりとシナモンの散歩仲間",
                               username: "morning_coffee_group")
    let language = Locale(identifier: "ja")
    try recordScreen(HomeSideBarMenu(close: {}, open: { _ in })
      .environment(\.accountManager, account)
      .environment(\.locale, language)
      .environment(\.dynamicTypeSize, .accessibility1),
      named: "account-large-ja", scheme: .dark, size: CGSize(width: 320, height: 812))
    try recordScreen(ReportContentSheet(contentType: .penaltyRequest, contentId: 21, reportedUserId: 14)
      .environment(\.locale, language)
      .environment(\.dynamicTypeSize, .accessibility1),
      named: "report-large-ja", scheme: .dark, size: CGSize(width: 375, height: 812))
  }
}
