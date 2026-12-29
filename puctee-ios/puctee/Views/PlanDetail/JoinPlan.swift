import SwiftUI

struct JoinPlan: View {
  @ObservedObject var invitation: Invitation
  @Environment(\.planManager) private var plans
  @Environment(\.accountManager) private var account
  @State private var code = ""

  private var validated: Invitation.Credential? { .typed(code) }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if let preview = invitation.preview {
            details(preview)
          } else if invitation.loading {
            ProgressView("Checking invitation…")
              .frame(maxWidth: .infinity, minHeight: 180)
              .accessibilityIdentifier("plan.checking")
          } else if let failure = invitation.failure {
            ContentUnavailableView {
              Label("Can’t open invitation", systemImage: "envelope.badge")
            } description: {
              Text(message(failure)).accessibilityIdentifier("plan.invitationError")
            } actions: {
              if failure == .network {
                Button("Retry") { Task { await invitation.load() } }
                  .buttonStyle(PassageButtonStyle())
                  .accessibilityIdentifier("plan.retry")
              } else {
                Button("Enter another code") { invitation.enterCode() }
                  .buttonStyle(PassageButtonStyle(.secondary))
                  .accessibilityIdentifier("plan.newCode")
              }
            }
            if failure == .network { dismissInvitation }
          } else if invitation.credential == nil {
            entry
          }
        }
        .padding(20)
        .foregroundStyle(Color.passageInk)
      }
      .scrollDismissesKeyboard(.interactively)
      .background(Color.passageCanvas)
      .navigationTitle(invitation.credential == nil && invitation.failure == nil ? "Join with a code" : "Invitation")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          if invitation.preview == nil {
            Button("Cancel", systemImage: "xmark", action: invitation.close)
              .labelStyle(.iconOnly)
              .accessibilityIdentifier("plan.cancel")
          } else {
            Button("Back", systemImage: "chevron.left", action: invitation.close)
              .labelStyle(.iconOnly)
              .accessibilityIdentifier("plan.back")
          }
        }
      }
      .disabled(invitation.joining)
      .interactiveDismissDisabled(invitation.joining)
      .task { await invitation.load() }
    }
  }

  private var entry: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Join a plan").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
      Text("Enter the 16-character invitation code from your host.")
        .foregroundStyle(Color.passageSecondary)
      PassageTicket {
        PassageField(label: "Invitation code", id: "plan.code", value: $code, capitalization: .characters)
          .privacySensitive()
          .textContentType(.oneTimeCode)
          .keyboardType(.asciiCapable)
          .submitLabel(.go)
          .onSubmit(enter)
          .padding(18)
      } footer: {
        Button(account.currentUser == nil ? "Continue to sign in" : "Preview plan", action: enter)
          .buttonStyle(PassageButtonStyle())
          .accessibilityIdentifier("plan.preview")
          .disabled(validated == nil)
          .padding(18)
      }
    }
  }

  private func enter() {
    guard let validated, invitation.credential == nil else { return }
    code = ""
    invitation.receive(validated, signedIn: account.currentUser != nil)
  }

  private func details(_ preview: PreviewDetails) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(preview.title).font(.largeTitle.bold())
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("preview.title")
      PassageTicket {
        VStack(alignment: .leading, spacing: 16) {
          Label("Hosted by \(preview.host)", systemImage: "person.crop.circle")
            .accessibilityIdentifier("preview.host")
          if let place = preview.place, !place.isEmpty {
            Label(place, systemImage: "mappin.and.ellipse")
              .font(.title3.bold())
              .accessibilityIdentifier("preview.place")
          }
          Text(preview.startTime, format: .dateTime.weekday().month().day().hour().minute())
            .font(.headline.monospacedDigit())
            .foregroundStyle(Color(.accent))
            .accessibilityIdentifier("preview.start")
          if let penalty = preview.penalty, !penalty.isEmpty {
            Text("Late penalty · \(penalty)")
              .foregroundStyle(Color.passageSecondary)
              .accessibilityIdentifier("preview.penalty")
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
      } footer: {
        VStack(spacing: 12) {
          if let failure = invitation.failure {
            Text(message(failure)).foregroundStyle(Color(.accent))
              .accessibilityIdentifier("plan.joinError")
          }
          Button {
            Task {
              guard await invitation.join() else { return }
              await plans.fetchPlans()
              if plans.loadFailed { ArrivalCheckCoordinator.shared.refresh() }
            }
          } label: {
            if invitation.joining {
              ProgressView().tint(Color.passageOnAccent).accessibilityLabel("Joining plan…")
            } else {
              Text("Join plan")
            }
          }
          .buttonStyle(PassageButtonStyle())
          .accessibilityIdentifier("plan.join")
        }
        .padding(18)
      }
      Button("Cancel", action: invitation.close)
        .buttonStyle(PassageButtonStyle(.quiet))
        .accessibilityIdentifier("plan.cancel")
      dismissInvitation
    }
  }

  private var dismissInvitation: some View {
    Button(action: invitation.discard) {
      Text("Dismiss invitation")
        .font(.subheadline.weight(.medium))
        .foregroundStyle(Color.passageSecondary)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }
    .accessibilityIdentifier("plan.dismiss")
  }

  private func message(_ error: Invitation.Failure) -> LocalizedStringKey {
    switch error {
    case .restricted: "You don’t have access. Check with the host about who can join."
    case .expired: "This invitation expired when the plan started."
    case .invalid: "This invitation is invalid or was revoked. Ask the host for a new one."
    case .network: "Check your connection and try again."
    }
  }
}
