import SwiftUI

struct NotificationListView: View {
  @Environment(\.friendManager) private var friends

  var body: some View {
    ScrollView { NotificationFriendSection() }
      .navigationTitle("Friend requests")
      .navigationBarTitleDisplayMode(.inline)
      .onAppear { Task { await friends.fetchReceivedInvites() } }
      .refreshable { await friends.fetchReceivedInvites() }
  }
}
