import SwiftUI

extension PenaltyApprovalRequestResponse.Status {
  var title: LocalizedStringKey {
    switch self {
    case .pending: "Awaiting approval"
    case .approved: "Approved"
    case .declined: "Declined"
    }
  }
}

struct ApprovalRequestRow: View {
  let request: PenaltyApprovalRequestResponse
  let author: User?
  let open: () -> Void

  var body: some View {
    Button(action: open) {
      HStack(spacing: 12) {
        if let author {
          ParticipantsStackView(for: [author], size: 40).accessibilityHidden(true)
        }
        VStack(alignment: .leading, spacing: 5) {
          if let author {
            Text(author.displayName).font(.headline)
          } else {
            Text("Former participant").font(.headline)
          }
          if let comment = request.comment, !comment.isEmpty {
            Text(comment).font(.subheadline).lineLimit(3).foregroundStyle(Color.passageSecondary)
          }
          if request.hasProofImage == true && !request.photoExpired(at: .now) {
            Label("Proof photo", systemImage: "photo").font(.caption).foregroundStyle(Color.passageSecondary)
          }
          Text(request.status == .pending ? "View request" : request.status.title)
            .font(.subheadline.bold())
            .foregroundStyle(request.status == .approved ? Color.passageSuccess : Color(.accent))
          Text(request.createdAt, format: .dateTime.month().day().hour().minute())
            .font(.caption).foregroundStyle(Color.passageSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        Image(systemName: "chevron.right").foregroundStyle(Color.passageSecondary).accessibilityHidden(true)
      }
      .frame(minHeight: 44)
      .contentShape(Rectangle())
      .padding(.vertical, 8)
    }
    .buttonStyle(.plain)
    .multilineTextAlignment(.leading)
    .accessibilityValue(request.status == .pending ? Text("Awaiting approval") : Text(""))
    .accessibilityIdentifier("penalty.request.\(request.id)")
  }
}
