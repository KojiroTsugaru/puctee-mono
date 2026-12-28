//
//  FriendManager.swift
//  puctee
//
//  Created by kj on 6/8/25.
//

import Observation
import SwiftUI

@Observable class FriendManager {
  var friends: [User] = []
  var sentRequests: [FriendInvite] = []
  var receivedRequsts: [FriendInvite] = []
  
  private(set) var friendsLoaded = false
  private(set) var friendsFailed = false
  private(set) var sentLoaded = false
  private(set) var sentFailed = false
  private var friendsRevision = 0

  @MainActor func fetchFriends() async {
    friendsRevision += 1
    let revision = friendsRevision
    friendsFailed = false
    do {
      let result = try await FriendService.shared.fetchFriends()
      guard friendsRevision == revision, !Task.isCancelled else { return }
      friends = result
      friendsLoaded = true
    } catch {
      if friendsRevision == revision && !Task.isCancelled { friendsFailed = true }
    }
  }

  func sendFriendInvite(to user: User) async throws {
    let _ = try await FriendService.shared.sendInvite(to: user.id)
  }
  
  @MainActor func fetchSentInvites() async {
    sentFailed = false
    do {
      let result = try await FriendService.shared.fetchSentInvites()
      guard !Task.isCancelled else { return }
      sentRequests = result
      sentLoaded = true
    } catch {
      if !Task.isCancelled { sentFailed = true }
    }
  }

  private var inboxRevision = 0
  var inboxError = false

  @MainActor func fetchReceivedInvites() async {
    inboxRevision += 1
    let revision = inboxRevision
    inboxError = false
    do {
      let received = try await FriendService.shared.fetchReceivedInvites()
      guard revision == inboxRevision, !Task.isCancelled else { return }
      receivedRequsts = received
    } catch {
      guard revision == inboxRevision, !Task.isCancelled else { return }
      inboxError = true
    }
  }
  
  func acceptFriendInvite(_ invite: FriendInvite) async {
    do {
      try await FriendService.shared.acceptInvite(inviteId: invite.id)
      await self.fetchReceivedInvites()
    } catch {
      print("acceptFriendInvite error: \(error)")
    }
  }
  
  func declineFriendInvite(_ invite: FriendInvite) async {
    do {
      try await FriendService.shared.declineInvite(inviteId: invite.id)
      await self.fetchReceivedInvites()
    } catch {
      print("declineFriendInvite error: \(error)")
    }
  }
  
  func removeFriend(_ user: User) async throws {
    try await FriendService.shared.removeFriend(friendId: user.id)
  }

  func isUserFriend(_ user: User) -> Bool {
    return friends.contains(where: { $0.id == user.id })
  }
  
  func isUserInvited(_ user: User) -> Bool {
    return sentRequests.contains(where: { $0.receiverId == user.id })
  }
}

// MARK: Environment Key
extension EnvironmentValues {
  var friendManager: FriendManager {
    get {
      self[FriendManagerKey.self]
    } set {
      self[FriendManagerKey.self] = newValue
    }
  }
}

private struct FriendManagerKey: EnvironmentKey {
  static let defaultValue: FriendManager = FriendManager()
}

