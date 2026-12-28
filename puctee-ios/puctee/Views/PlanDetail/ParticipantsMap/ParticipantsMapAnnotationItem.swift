import SwiftUI

struct ParticipantsMapAnnotationItem: View {
  let user: User
  let selected: Bool

  var body: some View {
    VStack(spacing: 3) {
      ProfilePortrait(user: user, size: 44)
        .overlay { if selected { Circle().stroke(Color(.accent), lineWidth: 3) } }
      Text(verbatim: user.displayName)
        .font(.caption.bold())
        .lineLimit(2)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .foregroundStyle(Color.passageInk)
        .background(Color.passageTicket, in: RoundedRectangle(cornerRadius: 7))
        .frame(maxWidth: 112)
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Text(verbatim: user.displayName))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
