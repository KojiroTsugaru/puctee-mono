import SwiftUI
import UIKit

struct CelebratePlanCreationModal: View {
  let access: InvitationAccess
  let update: (Bool) -> Void
  @State private var copied = false

  var body: some View {
    if let link = access.link {
      Toggle(isOn: Binding(get: { access.friendsOnly }, set: update)) {
        VStack(alignment: .leading, spacing: 3) {
          Text("Friends only").font(.headline)
          if !access.friendsOnly {
            Text("Anyone with the link")
              .font(.subheadline)
              .foregroundStyle(Color.passageSecondary)
          }
        }
        .frame(minHeight: 48, alignment: .leading)
      }
      .accessibilityIdentifier("created.friends")
      Text(verbatim: link.absoluteString)
        .privacySensitive()
        .font(.subheadline)
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.passageWash, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("created.link")
      Button {
        UIPasteboard.general.string = link.absoluteString
        copied = true
      } label: {
        Label(copied ? "Copied" : "Copy link", systemImage: copied ? "checkmark" : "doc.on.doc")
      }
      .buttonStyle(PassageButtonStyle())
      .accessibilityIdentifier("created.copy")
      .task(id: copied) {
        guard copied else { return }
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        copied = false
      }
    } else {
      Text("Invitation revoked")
    }
  }
}
