import SwiftUI

enum UserProfileType {
  case me(openPast: () -> Void)
  case other(user: User)

  func user(in account: AccountManager) -> User? {
    if case .other(let user) = self { return user }
    return account.currentUser
  }

  var isOwner: Bool {
    if case .me = self { return true }
    return false
  }
}

struct UserProfileView: View {
  let userProfileType: UserProfileType
  @Environment(\.friendManager) private var friends
  @Environment(\.accountManager) private var account
  @Environment(\.trustStatsManager) private var trust
  @Environment(\.planManager) private var plans
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var photoPicker = false
  @State private var changingFriendship = false
  @State private var actionFailed = false
  @State private var alreadyRequested = false

  var body: some View {
    ScrollView {
      if let user = userProfileType.user(in: account), account.currentUser != nil {
        VStack(alignment: .leading, spacing: 22) {
          identity(user)
          switch userProfileType {
          case .me(let openPast):
            UserProfileTrustStatsView()
            ownerLinks(openPast)
          case .other:
            friendship(user)
          }
        }
        .padding(20)
        .task(id: user.id) {
          if userProfileType.isOwner { await trust.fetchTrustStats(for: account) }
          if !friends.friendsLoaded { await friends.fetchFriends() }
          if !userProfileType.isOwner && !friends.sentLoaded { await friends.fetchSentInvites() }
        }
      }
    }
    .background(Color.passageCanvas)
    .foregroundStyle(Color.passageInk)
    .navigationTitle(userProfileType.isOwner ? "My profile" : "Profile")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarBackground(Color.passageCanvas, for: .navigationBar)
    .sheet(isPresented: $photoPicker) {
      HomeSideBarProfileIconPicker(isShowingPhotoPicker: $photoPicker)
    }
    .alert("Check your friend requests", isPresented: $alreadyRequested) {
      Button("OK", role: .cancel) {}
    }
  }

  private func identity(_ user: User) -> some View {
    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                                              : AnyLayout(HStackLayout(spacing: 18))
    return layout {
      if userProfileType.isOwner {
        Button { photoPicker = true } label: {
          ProfilePortrait(user: user, size: 88)
            .overlay(alignment: .bottomTrailing) {
              Image(systemName: "plus")
                .font(.caption.bold()).foregroundStyle(Color.passageOnAccent)
                .frame(width: 26, height: 26)
                .background(Color(.accent), in: Circle())
                .overlay(Circle().stroke(Color.passageTicket, lineWidth: 2))
            }
        }
        .accessibilityLabel("Change photo")
        .accessibilityIdentifier("profile.photo")
      } else {
        ProfilePortrait(user: user, size: 88)
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(user.displayName).font(.largeTitle.bold()).accessibilityIdentifier("profile.name")
        if userProfileType.isOwner {
          if friends.friendsFailed {
            Button("Retry loading friends") { Task { await friends.fetchFriends() } }
              .frame(minHeight: 44)
          } else if friends.friendsLoaded {
            NavigationLink {
              UserProfileFriendListView()
            } label: {
              HStack(spacing: 6) {
                if friends.friends.count == 1 { Text("1 friend") }
                else { Text("\(friends.friends.count) friends") }
                Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
              }
              .font(.headline).foregroundStyle(Color(.accent)).frame(minHeight: 44)
            }
            .accessibilityIdentifier("profile.friends")
          } else {
            ProgressView()
          }
        } else {
          Text("@\(user.username)").foregroundStyle(Color.passageSecondary)
        }
      }
    }
  }

  private func ownerLinks(_ openPast: @escaping () -> Void) -> some View {
    let pending = plans.schedule(at: plans.scheduleTime).pending
    let reviews = pending.reduce(0) { $0 + ($1.pendingReviewIds?.count ?? 0) }
    let requests = friends.receivedRequsts.count
    return VStack(spacing: 0) {
      NavigationLink { NotificationListView() } label: {
        row("Notifications", badge: requests > 0 ? "\(requests) new" : nil)
      }
      .accessibilityIdentifier("profile.notifications")
      Divider()
      NavigationLink { ProfilePenalties() } label: {
        row("Penalties & approvals", badge: reviews > 0 ? "\(reviews) to review" : nil)
      }
      .accessibilityIdentifier("profile.penalties")
      Divider()
      Button(action: openPast) { row("Past plans") }.accessibilityIdentifier("profile.past")
      Divider()
      NavigationLink { FriendSearchView() } label: { row("Find people") }
        .accessibilityIdentifier("profile.search")
      Divider()
      NavigationLink { SettingView() } label: { row("Settings") }
        .accessibilityIdentifier("profile.settings")
    }
    .buttonStyle(.plain)
  }

  private func row(_ title: LocalizedStringKey, badge: LocalizedStringKey? = nil) -> some View {
    HStack(spacing: 10) {
      let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                                : AnyLayout(HStackLayout(spacing: 10))
      layout {
        Text(title).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
        if let badge { Text(badge).font(.subheadline.bold()).foregroundStyle(Color(.accent)) }
      }
      Image(systemName: "chevron.right").font(.caption)
        .foregroundStyle(Color.passageSecondary).accessibilityHidden(true)
    }
    .padding(.vertical, 12)
    .frame(minHeight: 56)
    .contentShape(Rectangle())
  }

  @ViewBuilder
  private func friendship(_ user: User) -> some View {
    if friends.friendsFailed || friends.sentFailed {
      Button("Retry loading friends") {
        Task {
          await friends.fetchFriends()
          await friends.fetchSentInvites()
        }
      }
      .buttonStyle(PassageButtonStyle(.secondary))
    } else if friends.friendsLoaded && friends.sentLoaded {
      if actionFailed { Text("Couldn’t update your friends. Try again.") }
      if friends.isUserFriend(user) {
        Button("Unfriend") { changeFriendship(user, remove: true) }
          .buttonStyle(PassageButtonStyle(.secondary))
          .accessibilityIdentifier("friend.remove")
          .disabled(changingFriendship)
      } else if friends.isUserInvited(user) {
        Text("Requested").font(.headline).foregroundStyle(Color.passageSecondary)
          .accessibilityIdentifier("friend.requested")
      } else {
        Button("Send friend request") { changeFriendship(user, remove: false) }
          .buttonStyle(PassageButtonStyle())
          .accessibilityIdentifier("friend.send")
          .disabled(changingFriendship)
      }
    } else {
      ProgressView()
    }
  }

  private func changeFriendship(_ user: User, remove: Bool) {
    guard !changingFriendship, let owner = account.currentUser?.id else { return }
    changingFriendship = true
    actionFailed = false
    Task {
      defer { changingFriendship = false }
      do {
        if remove { try await friends.removeFriend(user) }
        else { try await friends.sendFriendInvite(to: user) }
        guard owner == account.currentUser?.id else { return }
        if remove { await friends.fetchFriends() }
        else { await friends.fetchSentInvites() }
      } catch FriendServiceError.inviteAlreadyExist(statusCode: 400) {
        alreadyRequested = true
      } catch {
        actionFailed = true
      }
    }
  }
}

private struct ProfilePenalties: View {
  @Environment(\.planManager) private var plans

  var body: some View {
    let pending = plans.schedule(at: plans.scheduleTime).pending
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        if plans.loadFailed {
          Text("Couldn’t load plans.")
          Button("Retry") { Task { await plans.fetchPlans() } }
            .buttonStyle(PassageButtonStyle(.secondary))
        } else if !plans.hasSnapshot {
          ProgressView("Loading plans…")
        } else if pending.isEmpty {
          Text("No pending penalties").foregroundStyle(Color.passageSecondary)
            .accessibilityIdentifier("penalties.empty")
        }
        PlanRows("Pending penalties", plans: pending)
      }
      .padding(20)
    }
    .refreshable { await plans.fetchPlans() }
    .task { if !plans.hasSnapshot && !plans.loading { await plans.fetchPlans() } }
    .navigationTitle("Penalties & approvals")
    .navigationBarTitleDisplayMode(.inline)
    .background(Color.passageCanvas)
  }
}
