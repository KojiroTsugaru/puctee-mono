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
  private var inbox = InboxSummary()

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
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .task(id: user.id) {
          if userProfileType.isOwner {
            await trust.fetchTrustStats(for: account)
            if !friends.contacts.loaded { await friends.fetchFriends() }
          } else {
            await friends.loadRelationships()
          }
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
          if friends.contacts.failed {
            Button("Retry loading friends") { Task { await friends.fetchFriends() } }
              .frame(minHeight: 44)
          } else if friends.contacts.loaded {
            NavigationLink {
              UserProfileFriendListView()
            } label: {
              HStack(spacing: 6) {
                if friends.contacts.rows.count == 1 { Text("1 friend") }
                else { Text("\(friends.contacts.rows.count) friends") }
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
    return VStack(spacing: 0) {
      NavigationLink { NotificationListView() } label: {
        row("Notifications", badge: inbox.badge)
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
    if friends.loadFailed {
      Button("Retry loading friends") { Task { await friends.loadRelationships(refresh: true) } }
        .buttonStyle(PassageButtonStyle(.secondary))
    } else if friends.ready {
      if let invite = friends.incoming(from: user) {
        FriendRequestActions(invite: invite)
      } else {
        if friends.failed.contains(user.id) {
          Text("Couldn’t update your friends. Try again.").accessibilityIdentifier("friend.error")
        }
        if friends.isUserFriend(user) {
          Button("Unfriend") { Task { await friends.changeFriendship(user, remove: true) } }
            .buttonStyle(PassageButtonStyle(.quiet))
            .accessibilityIdentifier("friend.remove")
            .disabled(friends.working.contains(user.id))
        } else if friends.isUserInvited(user) {
          Text("Requested").font(.subheadline.bold()).foregroundStyle(Color(.accent))
            .padding(.horizontal, 24).padding(.vertical, 12)
            .background(Color.passageWash, in: RoundedRectangle(cornerRadius: 14))
            .accessibilityIdentifier("friend.requested")
            .frame(maxWidth: .infinity)
        } else {
          Button("Send friend request") { Task { await friends.changeFriendship(user, remove: false) } }
            .buttonStyle(PassageButtonStyle())
            .accessibilityIdentifier("friend.send")
            .disabled(friends.working.contains(user.id))
        }
      }
    } else {
      ProgressView("Loading friends…")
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
