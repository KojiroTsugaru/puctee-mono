import SwiftUI

struct FriendInviteListCell: View {
  let invite: FriendInvite
  @State private var sender: User?
  @State private var busy = false
  @Environment(\.accountManager) private var account
  @Environment(\.friendManager) private var friends

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let sender {
        NavigationLink(destination: UserProfileView(userProfileType: .other(user: sender))) {
          Label(sender.displayName, systemImage: "person.circle").font(.headline)
        }
        HStack {
          Button("Accept") { respond(true) }.buttonStyle(.borderedProminent)
            .accessibilityIdentifier("friend.accept")
          Button("Decline") { respond(false) }.buttonStyle(.bordered)
            .accessibilityIdentifier("friend.decline")
        }.disabled(busy)
      } else {
        ProgressView("Loading request")
      }
    }
    .padding()
    .task(id: invite.id) { sender = await account.fetchUser(id: invite.senderId) }
  }

  private func respond(_ accept: Bool) {
    guard !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      if accept {
        await friends.acceptFriendInvite(invite)
        await friends.fetchFriends()
      } else {
        await friends.declineFriendInvite(invite)
      }
    }
  }
}
