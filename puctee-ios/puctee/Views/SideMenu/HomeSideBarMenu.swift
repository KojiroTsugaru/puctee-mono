import SwiftUI

struct HomeSideBarMenu: View {
  enum Destination: Hashable { case profile, search, settings }
  let close: () -> Void
  let open: (Destination) -> Void
  @Environment(\.accountManager) private var account

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        if let user = account.currentUser {
          HStack(alignment: .top) {
            AccountPhotoButton(user: user, size: 68, identifier: "account.photo")
            Spacer()
            Button(action: close) {
              Image(systemName: "xmark").frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .accessibilityLabel("Close")
            .accessibilityIdentifier("account.close")
          }
          .padding(.top, 18).padding(.horizontal, 20)
          VStack(alignment: .leading, spacing: 2) {
            Text(user.displayName).font(.title.bold())
            Text(verbatim: "@\(user.username)").foregroundStyle(Color.passageSecondary)
          }
          .accessibilityElement(children: .combine)
          .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 24)
        }
        Button { open(.profile) } label: {
          PassageListRow(label: "My profile", icon: "person.crop.circle")
        }.accessibilityIdentifier("account.profile")
        Button { open(.search) } label: {
          PassageListRow(label: "Find people", icon: "magnifyingglass")
        }.accessibilityIdentifier("account.search")
        Button { open(.settings) } label: {
          PassageListRow(label: "Settings", icon: "slider.horizontal.3")
        }.accessibilityIdentifier("account.settings")
      }
      .padding(.bottom, 20)
    }
    .scrollBounceBehavior(.basedOnSize)
    .buttonStyle(.plain)
    .foregroundStyle(Color.passageInk)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background {
      UnevenRoundedRectangle(topTrailingRadius: 26)
        .fill(Color.passageTicket).ignoresSafeArea()
    }
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape, close)
  }
}
