import SwiftUI
import Kingfisher

struct ProfilePortrait: View {
  let user: User
  var size: CGFloat = 44

  var body: some View {
    KFImage(user.profileImageUrl)
      .cancelOnDisappear(true)
      .placeholder {
        Text(verbatim: String(user.displayName.prefix(1)).uppercased())
          .font(size >= 80 ? .largeTitle.bold() : size >= 60 ? .title2.bold() : .headline)
          .lineLimit(1).minimumScaleFactor(0.5)
          .dynamicTypeSize(...DynamicTypeSize.xxLarge)
          .frame(width: size * 0.78, height: size * 0.78)
          .foregroundStyle(Color.passageInk)
      }
      .resizable()
      .scaledToFill()
      .frame(width: size, height: size)
      .background(Color.passageWash)
      .clipShape(Circle())
      .overlay(Circle().stroke(Color.passageTicket, lineWidth: 2))
      .accessibilityHidden(true)
  }
}

struct HomeHeader: View {
  @Environment(\.accountManager) private var account
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var inbox = InboxSummary()
  @Binding var showSidebar: Bool
  let openProfile: () -> Void

  init(showSidebar: Binding<Bool>, openProfile: @escaping () -> Void) {
    self._showSidebar = showSidebar
    self.openProfile = openProfile
  }

  var body: some View {
    VStack(spacing: 4) {
      HStack(spacing: 6) {
        if let owner = account.currentUser {
          Button {
            withAnimation(reduceMotion ? nil : .easeInOut) { showSidebar.toggle() }
          } label: {
            ProfilePortrait(user: owner, size: 36).frame(width: 44, height: 44)
              .contentShape(Rectangle())
          }
          .accessibilityLabel("Account menu")
          .accessibilityIdentifier("home.account")
        }
        Spacer(minLength: 0)
        if typeSize < .xxLarge {
          HomeTrustStatsCardView(openProfile: openProfile)
          Spacer(minLength: 0)
        }
        Button { NotificationManager.shared.showInbox = true } label: {
          HomeNotificationIcon(pending: inbox.pending, unread: inbox.unread)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Notifications")
        .accessibilityValue(Text(inbox.value))
        .accessibilityIdentifier("home.requests")
      }
      if typeSize >= .xxLarge { HomeTrustStatsCardView(openProfile: openProfile) }
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 14)
    .foregroundStyle(Color.passageInk)
  }
}
