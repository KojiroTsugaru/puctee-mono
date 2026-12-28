//
//  FriendSearchView.swift
//  puctee
//
//  Created by kj on 6/8/25.
//

import SwiftUI

// MARK: - User Search View
struct FriendSearchView: View {
  @State private var query: String = ""
  @State private var searchResults: [User] = []
  
  @Environment(\.accountManager) private var accountManager
  
  var body: some View {
    VStack {
      ParticipantSearchBar(text: $query)
      
      ScrollView(.vertical) {
        ForEach(searchResults) { user in
          UserProfileFriendListCell(user: user)
          .contentShape(Rectangle())
          Divider()
        }
      }
      .padding(.vertical, 4)
      Spacer()
    }
    .listStyle(.plain)
    .navigationTitle("Find Users")
    .navigationBarTitleDisplayMode(.inline)
    .overlay(content: {
      if searchResults.isEmpty {
        ContentUnavailableView.search(text: query)
          .listRowBackground(Color.clear)
      }
    })
    .task(id: query) {
      let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
      searchResults = []
      guard !value.isEmpty else { return }
      do {
        try await Task.sleep(for: .milliseconds(200))
        let results = try await UserService.shared.searchUsers(query: value)
        guard !Task.isCancelled else { return }
        searchResults = results
      } catch {
        if !Task.isCancelled { searchResults = [] }
      }
    }
  }
}
