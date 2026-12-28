//
//  FriendSearchListCell.swift
//  puctee
//
//  Created by kj on 6/8/25.
//

import SwiftUI

struct UserProfileFriendListCell: View {
  let user: User
  
  var body: some View {
    NavigationLink {
      UserProfileView(userProfileType: .other(user: user))
    } label: {
      HStack(spacing: 12) {
        ProfilePortrait(user: user)
        VStack(alignment: .leading, spacing: 2) {
          Text(user.displayName)
            .font(.body)
          Text("@\(user.username)")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer()
        
        Image(systemName: "chevron.forward")
          .foregroundStyle(.secondary)
          .padding(.horizontal)
      }
      .padding(.vertical, 4)
      .padding(.horizontal)
      .foregroundStyle(Color.passageInk)
    }
    .accessibilityIdentifier("friend.profile.\(user.id)")
  }
}
