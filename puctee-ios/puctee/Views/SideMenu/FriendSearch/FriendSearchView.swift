import SwiftUI

struct FriendSearchView: View {
  @State private var query = ""
  @FocusState private var searching: Bool
  @State private var results = LatestList<User>()
  @Environment(\.friendManager) private var friends
  @Environment(\.scenePhase) private var phase

  var body: some View {
    VStack(spacing: 0) {
      PassageSearchField(placeholder: "Name or username", fieldID: "people.query",
                         clearID: "people.clear", text: $query, focused: $searching) {
        query = ""
        searching = false
      }
      .padding(20)
      ScrollView {
        VStack(spacing: 0) {
          if term.isEmpty {
            PeopleHint(icon: "magnifyingglass", title: "Find a friend", help: "Search by name or username.", id: "people.start")
          } else if results.failed {
            PeopleHint(icon: "exclamationmark.circle", title: "Couldn’t search for people",
                       help: "Check your connection and try again.", id: "people.failed")
            Button("Retry") { Task { await search() } }
              .buttonStyle(PassageButtonStyle(.secondary)).padding(20)
              .accessibilityIdentifier("people.retry")
          } else if results.loading || !results.loaded {
            ProgressView("Searching…").padding()
          } else if results.rows.isEmpty {
            PeopleHint(icon: "magnifyingglass", title: "No matches", help: "Try a different name or username.", id: "people.none")
          } else {
            if friends.loadFailed {
              Button("Retry loading friends") { Task { await friends.loadRelationships(refresh: true) } }
                .buttonStyle(PassageButtonStyle(.secondary)).padding(20)
            }
            ForEach(results.rows) { user in
              result(user)
              Divider().padding(.horizontal, 20)
            }
          }
        }
      }
      .scrollDismissesKeyboard(.interactively)
    }
    .foregroundStyle(Color.passageInk)
    .background(Color.passageCanvas)
    .navigationTitle("Find people")
    .navigationBarTitleDisplayMode(.inline)
    .task { await friends.loadRelationships() }
    .task(id: query) { await search() }
    .onChange(of: friends.blockRevision) { _, _ in results.reset() }
    .onChange(of: phase) { _, value in
      if value == .active && !term.isEmpty { Task { await search() } }
    }
  }

  private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func search() async {
    let value = term
    results.reset()
    guard !value.isEmpty else { return }
    await results.fetch {
      try await Task.sleep(for: .milliseconds(220))
      try Task.checkCancellation()
      return try await UserService.shared.searchUsers(query: value)
    }
  }

  @ViewBuilder private func result(_ user: User) -> some View {
    let role: LocalizedStringKey? = if friends.isUserFriend(user) { "Friends" }
      else if friends.isUserInvited(user) { "Requested" }
      else if friends.incoming(from: user) != nil { "Friend request" }
      else { nil }
    HStack(spacing: 0) {
      UserProfileFriendListCell(user: user, role: role)
      if role == nil && friends.ready && !friends.loadFailed {
        Button { Task { await friends.changeFriendship(user, remove: false) } } label: {
          Image(systemName: "person.badge.plus")
            .frame(width: 48, height: 48).contentShape(Rectangle())
        }
        .foregroundStyle(Color(.accent))
        .disabled(friends.working.contains(user.id))
        .accessibilityLabel("Send friend request to \(user.displayName)")
        .accessibilityIdentifier("people.send.\(user.id)")
        .padding(.trailing, 16)
      }
    }
    if friends.failed.contains(user.id) {
      Text("Couldn’t update your friends. Try again.").padding(.horizontal, 20)
    }
  }
}
