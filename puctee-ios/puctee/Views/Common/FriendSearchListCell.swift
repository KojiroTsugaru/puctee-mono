//
//  FriendSearchListCell.swift
//  puctee
//
//  Created by kj on 6/8/25.
//

import SwiftUI

struct UserProfileFriendListCell: View {
  let user: User
  var role: LocalizedStringKey? = nil
  @Environment(\.accountManager) private var account
  
  var body: some View {
    if user.id == account.currentUser?.id {
      row
    } else {
      NavigationLink { UserProfileView(userProfileType: .other(user: user)) } label: { row }
        .buttonStyle(.plain)
        .accessibilityIdentifier("friend.profile.\(user.id)")
    }
  }

  private var row: some View {
    HStack(spacing: 12) {
      ProfilePortrait(user: user)
      VStack(alignment: .leading, spacing: 3) {
        Text(user.displayName).font(.headline)
        Text(verbatim: "@\(user.username)").font(.subheadline).foregroundStyle(Color.passageSecondary)
        if let role { Text(role).font(.caption.bold()).foregroundStyle(Color(.accent)) }
      }
      Spacer(minLength: 0)
      if user.id != account.currentUser?.id {
        Image(systemName: "chevron.forward").font(.caption)
          .foregroundStyle(Color.passageSecondary).accessibilityHidden(true)
      }
    }
    .padding(.vertical, 10)
    .padding(.horizontal, 20)
    .contentShape(Rectangle())
    .foregroundStyle(Color.passageInk)
  }
}

struct PeopleHint: View {
  let icon: String
  let title: LocalizedStringKey
  var help: LocalizedStringKey?
  let id: String

  var body: some View {
    VStack(spacing: 16) {
      Image(systemName: icon)
        .font(.title).foregroundStyle(Color(.accent))
        .frame(width: 72, height: 72)
        .background(Color.passageWash, in: Circle())
        .accessibilityHidden(true)
      Text(title).font(.title2.bold()).accessibilityIdentifier(id)
      if let help { Text(help).foregroundStyle(Color.passageSecondary) }
    }
    .multilineTextAlignment(.center)
    .frame(maxWidth: .infinity)
    .padding(20).padding(.top, 20)
  }
}
