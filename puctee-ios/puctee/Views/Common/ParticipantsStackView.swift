import SwiftUI
import Kingfisher

struct ParticipantsStackView: View {
  let participants: [User]
  let size: CGFloat

  init(for participants: [User], size: CGFloat = 32) {
    self.participants = participants
    self.size = size
  }

  var body: some View {
    HStack(spacing: -size * 0.25) {
      ForEach(participants.prefix(3)) { participant in
        KFImage(participant.profileImageUrl)
          .placeholder {
            Text(verbatim: String(participant.displayName.prefix(1)))
              .font(.caption.bold())
              .minimumScaleFactor(0.5)
              .foregroundStyle(Color.passageInk)
          }
          .resizable()
          .scaledToFill()
          .frame(width: size, height: size)
          .background(Color.passageTrack)
          .clipShape(Circle())
          .overlay(Circle().stroke(Color.passageTicket, lineWidth: 1))
      }
      if participants.count > 3 {
        Text(verbatim: "+\(participants.count - 3)")
          .font(.caption2.bold().monospacedDigit())
          .lineLimit(1)
          .minimumScaleFactor(0.5)
          .foregroundStyle(Color.passageInk)
          .frame(width: size, height: size)
          .background(Color.passageWash, in: Circle())
          .overlay(Circle().stroke(Color.passageTicket, lineWidth: 1))
      }
    }
    .fixedSize()
    .accessibilityElement()
    .accessibilityLabel("\(participants.count) participants")
  }
}
