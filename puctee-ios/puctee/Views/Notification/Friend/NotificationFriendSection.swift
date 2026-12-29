import SwiftUI

struct NotificationFriendSection: View {
  var showAll = false
  @Environment(\.friendManager) private var friends

  var body: some View {
    let received = friends.received
    VStack(spacing: 0) {
      if received.failed {
        PeopleHint(icon: "exclamationmark.circle", title: "Can’t load requests", id: "requests.error")
        Button("Reload requests") { Task { await friends.fetchReceivedInvites() } }
          .buttonStyle(PassageButtonStyle(.secondary))
          .accessibilityIdentifier("inbox.retryFriends")
          .padding(20)
      } else if !received.loaded {
        ProgressView("Loading requests…").padding()
      } else if received.rows.isEmpty && showAll {
        PeopleHint(icon: "person.2", title: "No friend requests",
                   help: "New requests will appear here.", id: "requests.empty").padding(.top, 32)
      }
      ForEach(showAll ? received.rows : Array(received.rows.prefix(1))) { invite in
        FriendInviteListCell(invite: invite)
        if showAll { Divider().padding(.horizontal, 20) }
      }
    }
  }
}
