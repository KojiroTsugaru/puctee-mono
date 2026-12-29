import SwiftUI

/// Profile visibility is independent of friendship. If the peer is
/// unavailable, withhold contact actions even when an old list is loaded.
@MainActor @Observable final class ProfileSafety {
  enum Access { case loading, available, blocked, restricted, missing, retry }
  private(set) var access: Access = .loading
  var failure: LocalizedStringKey?
  private var revision = UUID()

  func load(_ user: User, account: AccountManager) async {
    let ticket = UUID()
    let session = account.session
    revision = ticket
    access = .loading
    let next: Access
    do {
      let status = try await ModerationService.shared.blockStatus(userId: user.id)
      next = status.isBlocked ? .blocked : status.canContact ? .available : .restricted
    } catch AuthError.serverError(404) {
      next = .missing
    } catch {
      next = .retry
    }
    guard session == account.session, ticket == revision, !Task.isCancelled else { return }
    access = next
  }

  func change(_ user: User, block: Bool, account: AccountManager, friends: FriendManager, plans: PlanManager) {
    guard let owner = account.currentUser?.id, owner != user.id, friends.changingBlock == nil else { return }
    let session = account.session
    revision = UUID()
    Task {
      guard session == account.session else { return }
      do {
        try await friends.setBlocked(block, user: user, plans: plans)
        guard session == account.session else { return }
        if block { access = .blocked }
        else { await load(user, account: account) }
      } catch AuthError.serverError(404) {
        access = .missing
      } catch {
        if session == account.session {
          failure = block ? "Couldn’t block this person" : "Couldn’t unblock this person"
        }
      }
    }
  }
}

struct UserActionMenu: View {
  private enum Action { case block, unblock, report }
  let user: User
  let safety: ProfileSafety
  @Environment(\.accountManager) private var account
  @Environment(\.friendManager) private var friends
  @Environment(\.planManager) private var plans
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var showing = false
  @State private var pending: Action?
  @State private var confirmBlock = false
  @State private var report = false

  var body: some View {
    Button { showing = true } label: {
      Image(systemName: "ellipsis").frame(width: 48, height: 48).contentShape(Rectangle())
    }
    .disabled(friends.working.contains(user.id) || safety.access == .loading || safety.access == .retry)
    .accessibilityLabel("Profile options")
    .accessibilityIdentifier("user.menu")
    .sheet(isPresented: $showing, onDismiss: selectAction) {
      VStack(spacing: 12) {
        PassageSheetHeader(title: Text(user.displayName), closeID: "user.close") { showing = false }
        ScrollView {
          VStack(spacing: 0) {
            Button { select(.report) } label: {
              PassageListRow(label: "Report user", icon: "flag")
            }.accessibilityIdentifier("user.report")
            if safety.access == .blocked {
              Button { select(.unblock) } label: {
                PassageListRow(label: "Unblock user", icon: "person.crop.circle.badge.checkmark")
              }.accessibilityIdentifier("user.unblock")
            } else {
              Button(role: .destructive) { select(.block) } label: {
                PassageListRow(label: "Block user", icon: "minus").foregroundStyle(Color(.accent))
              }.accessibilityIdentifier("user.block")
            }
            Button("Cancel") { showing = false }
              .buttonStyle(PassageButtonStyle(.quiet)).padding(.top, 12)
          }
          .buttonStyle(.plain)
        }
        .scrollBounceBehavior(.basedOnSize)
      }
      .foregroundStyle(Color.passageInk)
      .background(Color.passageTicket)
      .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(288), .large])
      .presentationDragIndicator(.visible)
    }
    .sheet(isPresented: $report) {
      ReportContentSheet(contentType: .userProfile, contentId: user.id, reportedUserId: user.id)
    }
    .confirmationDialog("Block \(user.displayName)?", isPresented: $confirmBlock, titleVisibility: .visible) {
      Button("Block", role: .destructive) {
        safety.change(user, block: true, account: account, friends: friends, plans: plans)
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("You’ll stop being friends and won’t see each other’s live locations. Shared plans stay in your schedule.")
    }
  }

  private func select(_ action: Action) {
    pending = action
    showing = false
  }

  private func selectAction() {
    defer { pending = nil }
    switch pending {
    case .report: report = true
    case .block: confirmBlock = true
    case .unblock: safety.change(user, block: false, account: account, friends: friends, plans: plans)
    case nil: break
    }
  }
}
