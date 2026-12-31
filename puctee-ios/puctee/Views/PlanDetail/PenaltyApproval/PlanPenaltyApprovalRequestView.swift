import PhotosUI
import SwiftUI

@MainActor @Observable
final class ProofDraft {
  let photo = PhotoSelection()
  var comment = ""
  private(set) var unavailable = false
  private(set) var sending = false
  private(set) var sent: PenaltyApprovalRequestResponse?
  private(set) var error: LocalizedStringKey?

  var tooLong: Bool { trimmed.unicodeScalars.count > 500 }
  var canSubmit: Bool {
    !unavailable && !sending && sent == nil && !tooLong && !photo.loading && !photo.failed && photo.item == nil
  }
  private var trimmed: String { comment.trimmingCharacters(in: .whitespacesAndNewlines) }

  func submit(plan: Plan, account: AccountManager,
              send: (Int, PenaltyApprovalRequest, Bool) async throws -> PenaltyApprovalRequestResponse) async
    -> PenaltyApprovalRequestResponse? {
    guard canSubmit, let owner = account.currentUser?.id,
          plan.access(for: owner, at: .now) != .unavailable else { return nil }
    sending = true
    error = nil
    defer { sending = false }
    let draft = PenaltyApprovalRequest(comment: trimmed, proof_image_data: photo.data?.base64EncodedString())
    do {
      let result = try await send(plan.id, draft, plan.participants.count == 1)
      guard !Task.isCancelled, owner == account.currentUser?.id else { return nil }
      guard result.planId == plan.id, result.penaltyUserId == owner else { throw AuthError.invalidResponse }
      sent = result
      return result
    } catch {
      guard !Task.isCancelled, owner == account.currentUser?.id else { return nil }
      switch error {
      case AuthError.serverError(400), AuthError.serverError(422):
        self.error = "Check the comment and photo, or reopen the plan to see the current status."
      case AuthError.serverError(403), AuthError.serverError(404):
        unavailable = true
        photo.clear()
        self.error = "This meetup is no longer available."
      default:
        self.error = "Couldn’t send proof. Check your connection and try again."
      }
      return nil
    }
  }
}

struct PlanPenaltyApprovalRequestView: View {
  let plan: Plan
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accountManager) private var account
  @Environment(\.planManager) private var plans
  @State private var draft = ProofDraft()
  @State private var showingReceipt = false
  @FocusState private var editing: Bool

  private var title: LocalizedStringKey {
    switch draft.sent?.status {
    case .approved: "Penalty completed"
    case .declined: "Request declined"
    default: "Sent for approval"
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      PassageSheetHeader(title: Text("Complete penalty"), closeID: "penalty.close") { dismiss() }
        .disabled(draft.sending || draft.sent != nil)
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Text(plan.title).font(.subheadline).foregroundStyle(Color.passageSecondary)
          if let name = plan.penalties?.first?.content { Text(name).font(.title.bold()) }
          if !editing { photoPicker }
          VStack(alignment: .leading, spacing: 8) {
            Text("Comment (optional)").font(.subheadline).foregroundStyle(Color.passageSecondary)
              .accessibilityHidden(true)
            TextField("", text: $draft.comment, axis: .vertical)
              .focused($editing).lineLimit(3...7)
              .padding(14)
              .background(Color.passageCanvas, in: RoundedRectangle(cornerRadius: 16))
              .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.passageSecondary.opacity(0.26)))
              .accessibilityLabel("Comment (optional)")
              .accessibilityIdentifier("penalty.comment")
            if draft.tooLong {
              Text("Use 500 characters or fewer.").font(.footnote).foregroundStyle(Color(.accent))
            }
          }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, editing ? 8 : 20)
        .disabled(draft.unavailable || draft.sending || draft.sent != nil)
      }
      .scrollDismissesKeyboard(.interactively)
      .scrollBounceBehavior(.basedOnSize)
      VStack(spacing: 8) {
        if editing {
          Button("Done") { editing = false }
            .buttonStyle(PassageButtonStyle(.quiet))
            .accessibilityIdentifier("penalty.keyboardDone")
        } else {
          if draft.sending {
            ProgressView("Sending proof…").accessibilityIdentifier("penalty.sending")
          } else if let problem = draft.error {
            Text(problem).font(.subheadline).foregroundStyle(Color(.accent)).accessibilityIdentifier("penalty.error")
          }
          Button(submitTitle, action: send)
            .buttonStyle(PassageButtonStyle())
            .disabled(!draft.canSubmit)
            .accessibilityIdentifier("penalty.submit")
          Button("Cancel") { dismiss() }.buttonStyle(PassageButtonStyle(.quiet))
            .disabled(draft.sending || draft.sent != nil)
        }
      }
      .padding(.horizontal, 20).padding(.vertical, 8)
    }
    .foregroundStyle(Color.passageInk)
    .background(Color.passageTicket)
    // The picker is out of the way during typing. Keep image preparation
    // attached to the form so opening the keyboard cannot interrupt it.
    .task(id: draft.photo.item) { await draft.photo.loadSelection() }
    .alert(title, isPresented: $showingReceipt) {
      Button("OK", role: .cancel) { dismiss() }
    }
  }

  private var submitTitle: LocalizedStringKey {
    if draft.error != nil { return "Retry" }
    return plan.participants.count == 1 ? "Complete penalty" : "Send for approval"
  }

  private var photoPicker: some View {
    @Bindable var photo = draft.photo
    let loading = photo.loading
    let photoHeight: CGFloat = draft.error == nil ? 160 : 116
    let preview = photo.data.flatMap { UIImage(data: $0) }
    return VStack(spacing: 8) {
      PhotosPicker(selection: $photo.item, matching: .images) {
        Group {
          if loading {
            ProgressView("Loading photo…")
          } else if let preview {
            Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: photoHeight)
              .padding(.horizontal, 48) // Keep the full receipt clear of the remove button.
              .accessibilityLabel("Change photo")
          } else {
            VStack(spacing: 10) {
              Image(systemName: "photo").font(.title).foregroundStyle(Color(.accent)).accessibilityHidden(true)
              Text("Add proof photo (optional)").font(.subheadline).foregroundStyle(Color.passageSecondary)
            }
          }
        }
        .frame(maxWidth: .infinity).frame(minHeight: photoHeight)
        .padding(8)
        .background(Color.passageCanvas, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
          RoundedRectangle(cornerRadius: 16)
            .stroke(Color.passageSecondary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
        .contentShape(Rectangle())
      }
      .accessibilityIdentifier("penalty.photo")
      .disabled(photo.loading)
      .overlay(alignment: .topTrailing) {
        if photo.data != nil || photo.failed {
          Button { photo.clear() } label: {
            Image(systemName: "trash")
              .frame(width: 48, height: 48).background(Color.passageTicket, in: Circle())
          }
          .accessibilityLabel("Remove photo")
          .padding(6)
        }
      }
      if photo.data != nil {
        Text("Approved photos are available for up to seven days.")
          .font(.footnote).foregroundStyle(Color.passageSecondary)
      }
      if photo.failed {
        Text("Couldn’t load that photo. Choose another.").foregroundStyle(Color(.accent))
      }
    }
  }

  private func send() {
    editing = false
    Task {
      guard let owner = account.currentUser?.id,
            let result = await draft.submit(plan: plan, account: account, send: { id, body, solo in
              try await PlanService.shared.requestPenaltyApproval(planId: id, request: body, isSolo: solo)
            }) else {
        if draft.unavailable { await plans.refreshProof() }
        return
      }
      showingReceipt = true
      await plans.proofChanged(result, viewer: owner)
    }
  }
}
