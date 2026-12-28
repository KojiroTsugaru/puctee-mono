//
//  PlanDetailLocationCard.swift
//  puctee
//
//  Created by kj on 5/18/25.
//

import SwiftUI

/// A static map that centers on the given coordinates and does not accept any user interaction.
struct PlanDetailLocationCard: View {
  let plan: Plan
  
  @Environment(\.planManager) private var planManager
  
  private var isLocationShareDisabled: Bool {
    planManager.getWebsocket(planId: plan.id) == nil
  }
  
  var body: some View {
    VStack(spacing: 16) {
      HStack {
        Label(plan.location.name, systemImage: "mappin.and.ellipse")
          .font(.subheadline)
          .foregroundColor(.secondary)
        Spacer()
      }
      
      MeetingPointPreview(coordinate: plan.location.coordinate)
        .clipShape(RoundedRectangle(cornerRadius: 16))

      actionButtons
      
      if isLocationShareDisabled {
        Text("Location check is available 15 min before the plan starts")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
    }
    .padding()
    .background(.regularMaterial)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .shadow(color: .black.opacity(0.1), radius: 6, x: 0, y: 3)
  }
  
  private var actionButtons: some View {
    HStack(spacing: 12) {
      // Button to check everyone's location
      NavigationLink {
        PlanDetailParticipantsMapView(plan: plan)
      } label: {
        Label("Their Location", systemImage: "antenna.radiowaves.left.and.right")
          .font(.subheadline.bold())
          .frame(maxWidth: .infinity)
          .padding(.vertical, 12)
          .background(Color(.green).gradient)
          .foregroundColor(.white)
          .clipShape(Capsule())
      }
      .buttonStyle(PlainButtonStyle())
      .shadow(color: .black.opacity(0.05), radius: 2, x: 0, y: 1)
      .disabled(isLocationShareDisabled)
      
      if plan.canRoute { RouteButton(location: plan.location) }
    }
    .padding(.top, 12)
  }
}
