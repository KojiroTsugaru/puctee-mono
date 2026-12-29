import SwiftUI

struct UserProfileFriendListView: View {
  @Environment(\.friendManager) private var friends

  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        NavigationLink { FriendSearchView() } label: {
          PassageListRow(label: "Find people", icon: "magnifyingglass")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("friends.search")
        if friends.contacts.failed {
          Button("Retry loading friends") { Task { await friends.fetchFriends() } }
            .buttonStyle(PassageButtonStyle(.secondary)).padding(20)
        } else if !friends.contacts.loaded {
          ProgressView("Loading friends…").padding()
        } else if friends.contacts.rows.isEmpty {
          PeopleHint(icon: "person.2", title: "No friends", help: "Find someone by name or username.",
                     id: "friends.empty").padding(.top, 32)
        }
        ForEach(friends.contacts.rows) { user in
          UserProfileFriendListCell(user: user)
          Divider().padding(.horizontal, 20)
        }
      }
    }
    .foregroundStyle(Color.passageInk)
    .navigationTitle("Friends list")
    .navigationBarTitleDisplayMode(.inline)
    .background(Color.passageCanvas)
    .task { if !friends.contacts.loaded { await friends.fetchFriends() } }
    .refreshable { await friends.fetchFriends() }
  }
}
