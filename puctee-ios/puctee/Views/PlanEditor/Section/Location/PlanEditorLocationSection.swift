//
//  PlanEditorLocationSection.swift
//  puctee
//
//  Created by kj on 5/10/25.
//

import SwiftUI

struct PlanEditorLocationSection: View {
  @Binding var vm: PlanEditorViewModel
  @Binding var showCoordinatePicker: Bool
  
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Image(systemName: "mappin").foregroundStyle(.gray)
        UnderlinedTextField("Enter location name",
                            text: $vm.locationNameText,
                            font: .preferredFont(forTextStyle: .body))
      }
      
      Button {
        showCoordinatePicker = true
      } label: {
        if let coordinate = vm.selectedCoordinates {
          MeetingPointPreview(coordinate: coordinate)
        } else {
          Label("Choose a meeting point", systemImage: "plus.circle")
            .frame(maxWidth: .infinity, minHeight: 112)
            .background(Color.passageWash)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 12))
      .accessibilityLabel("Choose a meeting point")
      .accessibilityValue(vm.locationNameText)
      if let err = vm.locationError {
        Text(err)
          .font(.caption)
          .foregroundColor(.red)
      }
    }
  }
}
