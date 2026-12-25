//
//  ParticipantsMapSheetContent.swift
//  puctee
//
//  Created by kj on 7/2/25.
//

import SwiftUI
import Kingfisher

struct ParticipantsMapSheetContent: View {
  @Binding var currentDetent: PresentationDetent
  let locations: [LocationShare]
  
  var manager: LocationShareWSManager? = nil

  var body: some View {
    VStack {
      if let manager {
        Toggle("Share my location with this plan until it starts",
               isOn: Binding(get: { manager.isSharing }, set: { manager.setSharing($0) }))
          .font(.subheadline)
          .padding()
      } else {
        Text("Sharing is available in the last 15 minutes before the plan.")
          .font(.subheadline)
          .padding()
      }

      ScrollView([.horizontal], showsIndicators: false) {
        HStack(spacing: 20) {
          ForEach(locations, id: \.userId) { loc in
            VStack {
              KFImage(URL(string: loc.profileImageUrl ?? ""))
                .placeholder {
                  PlaceholderInitial()
                    .frame(width: 60, height: 60)
                }
                .resizable()
                .scaledToFill()
                .frame(width: 60, height: 60)
                .clipped()
                .clipShape(Circle())
                .overlay(Circle().stroke(.gray, lineWidth: 1.5))
              
              Text(loc.displayName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(4)
        .padding(.horizontal)
      }
    }
    .presentationDetents([.height(0.1), .fraction(0.20)], selection: $currentDetent)
    .interactiveDismissDisabled()
    .presentationBackgroundInteraction(.enabled)
  }
}

#Preview {
  VStack {
    Color.secondary.opacity(0.3)
      .ignoresSafeArea(.all)
  }
  .sheet(isPresented: Binding.constant(true)) {
    ParticipantsMapSheetContent(
      currentDetent: Binding.constant(.fraction(0.2)),
      locations: []
      )
  }
}
