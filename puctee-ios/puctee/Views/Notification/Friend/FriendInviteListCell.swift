import SwiftUI

struct FriendInviteListCell: View {
  let invite: FriendInvite
  @State private var fallback: User?
  @State private var failed = false
  @Environment(\.accountManager) private var account

  var body: some View {
    VStack(spacing: 0) {
      if let sender = invite.sender ?? fallback, sender.id == invite.senderId {
        UserProfileFriendListCell(user: sender)
        Divider().padding(.horizontal, 20)
        FriendRequestActions(invite: invite).padding(20)
      } else if failed || invite.sender != nil {
        Button("Retry loading profile") { Task { await load() } }
          .buttonStyle(PassageButtonStyle(.secondary)).padding(20)
      } else {
        ProgressView("Loading request…").padding()
      }
    }
    .task(id: invite.id) { if invite.sender == nil { await load() } }
  }

  // Servers from before the public sender projection returned only the ID.
  private func load() async {
    failed = false
    let user = await account.fetchUser(id: invite.senderId)
    guard !Task.isCancelled, account.currentUser?.id == invite.receiverId else { return }
    fallback = user
    failed = user?.id != invite.senderId
  }
}

struct FriendRequestActions: View {
  let invite: FriendInvite
  @Environment(\.friendManager) private var friends
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10))
                                              : AnyLayout(HStackLayout(spacing: 10))
    VStack(spacing: 12) {
      if friends.failed.contains(invite.senderId) {
        Text("Couldn’t update your friends. Try again.").accessibilityIdentifier("friend.error")
      }
      layout {
        Button("Decline friend request") { Task { await friends.respond(to: invite, accept: false) } }
          .buttonStyle(PassageButtonStyle(.secondary))
          .accessibilityIdentifier("friend.decline")
        Button("Accept") { Task { await friends.respond(to: invite, accept: true) } }
          .buttonStyle(PassageButtonStyle())
          .accessibilityIdentifier("friend.accept")
      }
    }
    .disabled(friends.working.contains(invite.senderId) || friends.received.failed || friends.received.loading)
  }
}
