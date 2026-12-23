//
//  ShowArrivalModal.swift
//  puctee
//
//  Created by kj on 5/20/25.
//

import SwiftUI

struct ArrivalResultPage: View {
  var title: String = ""
  let isArrived: Bool
  var onNext: () -> Void

  var body: some View {
    VStack(spacing: 16) {
      Image(systemName: isArrived ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
        .font(.system(size: 60))
        .foregroundStyle(isArrived ? .green : .yellow)
      
      Text(isArrived ? "You've arrived on time!" : "Could not arrive in time…")
        .font(.title)
        .fontWeight(.bold)
        .multilineTextAlignment(.center)
        .padding(.bottom, 12)
      
      Text(title)
        .font(.headline)
        .foregroundColor(.secondary)
        .lineLimit(2)
        .multilineTextAlignment(.center)
        .padding(.horizontal)

      Button {
        onNext()
      } label: {
        Text("Next")
      }
      .buttonStyle(CapsuleFillButtonStyle(.green))
    }
  }
}

struct ArrivalStatusModal_Previews: PreviewProvider {
  static var previews: some View {
    Group {
      ArrivalResultPage(isArrived: true, onNext: {})
      ArrivalResultPage(isArrived: false, onNext: {})
    }
    .previewLayout(.sizeThatFits)
  }
}
