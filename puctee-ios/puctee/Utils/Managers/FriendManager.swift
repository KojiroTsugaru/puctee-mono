import SwiftUI

@MainActor @Observable final class FriendManager {
  let contacts = LatestList<User>()
  let blockedPeople = LatestList<User>()
  private(set) var changingBlock: Int?
  private(set) var blockRevision = UUID()
  let sent = LatestList<FriendInvite>()
  let received = LatestList<FriendInvite>()
  private(set) var working = Set<Int>()
  private(set) var failed = Set<Int>()
  private var active = true
  @ObservationIgnored private var receivedTask: Task<Void, Never>?
  private let loadReceived: () async throws -> [FriendInvite]

  init(loadReceived: @escaping () async throws -> [FriendInvite] = {
    try await FriendService.shared.fetchReceivedInvites()
  }) {
    self.loadReceived = loadReceived
  }

  var ready: Bool { contacts.loaded && sent.loaded && received.loaded }
  var loadFailed: Bool { contacts.failed || sent.failed || received.failed }

  func invalidate() {
    active = false
    invalidateReceivedRead()
    contacts.reset()
    blockedPeople.reset()
    changingBlock = nil
    sent.reset()
    received.reset()
    working.removeAll()
    failed.removeAll()
  }

  func fetchFriends() async {
    guard active else { return }
    await contacts.fetch { try await FriendService.shared.fetchFriends() }
  }

  func fetchReceivedInvites() async {
    guard active else { return }
    if let receivedTask { return await receivedTask.value }
    // A cold notification, scene activation and Home can all arrive during
    // the same read. Give every caller the same authoritative result.
    let task = Task {
      guard active, !Task.isCancelled else { return }
      await received.fetch(loadReceived)
      if !Task.isCancelled { receivedTask = nil }
    }
    receivedTask = task
    await task.value
  }

  private func invalidateReceivedRead() {
    receivedTask?.cancel()
    receivedTask = nil
  }

  private func fetchSentInvites() async {
    guard active else { return }
    await sent.fetch { try await FriendService.shared.fetchSentInvites() }
  }

  func loadRelationships(refresh: Bool = false) async {
    if refresh || !contacts.loaded { await fetchFriends() }
    if refresh || !sent.loaded { await fetchSentInvites() }
    if refresh || !received.loaded { await fetchReceivedInvites() }
  }

  func refreshActivity() async {
    await fetchReceivedInvites()
    if contacts.loaded || contacts.failed { await fetchFriends() }
    if sent.loaded || sent.failed { await fetchSentInvites() }
  }

  func setBlocked(_ value: Bool, user: User, plans: PlanManager) async throws {
    guard active, changingBlock == nil, working.insert(user.id).inserted else { throw CancellationError() }
    changingBlock = user.id
    defer {
      changingBlock = nil
      working.remove(user.id)
    }
    let service = ModerationService.shared
    do {
      if value { try await service.blockUser(userId: user.id) }
      else { try await service.unblockUser(userId: user.id) }
    } catch {
      // A committed mutation with a lost response should not be sent twice.
      guard active else { throw CancellationError() }
      if let status = try? await service.blockStatus(userId: user.id) {
        guard status.isBlocked == value else { throw error }
      } else if case AuthError.serverError(404) = error, !value {
        // A deleted account can no longer be in the blocked list.
      } else {
        throw error
      }
    }
    guard active else { throw CancellationError() }
    blockRevision = UUID()
    if blockedPeople.loaded {
      let others = blockedPeople.rows.filter { $0.id != user.id }
      blockedPeople.replace(value ? [user] + others : others)
    } else { blockedPeople.reset() }
    failed.remove(user.id)
    if value {
      invalidateReceivedRead()
      contacts.removeAll { $0.id == user.id }
      received.removeAll { $0.senderId == user.id }
      sent.removeAll { $0.receiverId == user.id }
    }
    await plans.blockChanged(peer: user.id, blocked: value)
  }

  func isUserFriend(_ user: User) -> Bool {
    contacts.rows.contains { $0.id == user.id }
  }

  func incoming(from user: User) -> FriendInvite? {
    received.rows.first { $0.senderId == user.id }
  }

  func isUserInvited(_ user: User) -> Bool {
    sent.rows.contains { $0.receiverId == user.id }
  }

  func respond(to invite: FriendInvite, accept: Bool) async {
    let peer = invite.senderId
    guard active, received.rows.contains(invite), working.insert(peer).inserted else { return }
    defer { working.remove(peer) }
    failed.remove(peer)
    do {
      try await FriendService.shared.respond(to: invite.id, accept: accept)
      guard active else { return }
      invalidateReceivedRead()
      received.replace(received.rows.filter { $0.id != invite.id })
      if accept { await fetchFriends() }
    } catch {
      invalidateReceivedRead()
      // A lost response can follow a committed decision. Read both sides
      // before offering another attempt, without posting a second time.
      await loadRelationships(refresh: true)
      if active && received.rows.contains(invite) { failed.insert(peer) }
    }
  }

  func changeFriendship(_ user: User, remove: Bool) async {
    guard active, ready, !loadFailed, isUserFriend(user) == remove,
          remove || (incoming(from: user) == nil && !isUserInvited(user)),
          working.insert(user.id).inserted else { return }
    defer { working.remove(user.id) }
    failed.remove(user.id)
    do {
      if remove {
        try await FriendService.shared.removeFriend(friendId: user.id)
        guard active else { return }
        contacts.replace(contacts.rows.filter { $0.id != user.id })
        await fetchFriends()
      } else {
        let invite = try await FriendService.shared.sendInvite(to: user.id)
        guard active else { return }
        sent.replace([invite] + sent.rows.filter { $0.receiverId != user.id })
      }
    } catch {
      invalidateReceivedRead()
      await loadRelationships(refresh: true)
      guard active else { return }
      if remove ? isUserFriend(user) : (!isUserFriend(user) && !isUserInvited(user) && incoming(from: user) == nil) {
        failed.insert(user.id)
      }
    }
  }
}

extension EnvironmentValues {
  var friendManager: FriendManager {
    get { self[FriendManagerKey.self] }
    set { self[FriendManagerKey.self] = newValue }
  }
}

@MainActor private struct FriendManagerKey: @preconcurrency EnvironmentKey {
  static let defaultValue = FriendManager()
}
