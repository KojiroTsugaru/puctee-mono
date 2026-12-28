import PhotosUI
import SwiftUI

@MainActor @Observable
final class ProofDraft {
  let photo = PhotoSelection()
  var comment = ""
  private(set) var sending = false
  private(set) var sent: PenaltyApprovalRequestResponse?
  private(set) var error: LocalizedStringKey?

  var tooLong: Bool { trimmed.unicodeScalars.count > 500 }
  var canSubmit: Bool {
    !sending && sent == nil && !tooLong && !photo.loading && !photo.failed && photo.item == nil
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
        self.error = "This request is no longer available."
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
      HStack {
        Text("Complete penalty").font(.title3.bold()).accessibilityAddTraits(.isHeader)
        Spacer()
        Button { dismiss() } label: {
          Image(systemName: "xmark").frame(width: 44, height: 44).background(Color.passageTrack, in: Circle())
        }
        .foregroundStyle(Color.passageInk).accessibilityLabel("Close")
        .accessibilityIdentifier("penalty.close")
      }
      .padding(.horizontal, 20).padding(.top, 16)
      .disabled(draft.sending || draft.sent != nil)
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Text(plan.title).font(.subheadline).foregroundStyle(Color.passageSecondary)
          if let name = plan.penalties?.first?.content { Text(name).font(.title.bold()) }
          photoPicker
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
        .padding(20)
        .disabled(draft.sending || draft.sent != nil)
      }
      .scrollDismissesKeyboard(.interactively)
      .scrollBounceBehavior(.basedOnSize)
      VStack(spacing: 8) {
        if draft.sending {
          ProgressView("Sending proof…").accessibilityIdentifier("penalty.sending")
        } else if let problem = draft.error, !editing {
          Text(problem).font(.subheadline).foregroundStyle(Color(.accent)).accessibilityIdentifier("penalty.error")
        }
        Button(submitTitle, action: send)
          .buttonStyle(PassageButtonStyle())
          .disabled(!draft.canSubmit)
          .accessibilityIdentifier("penalty.submit")
        if !editing {
          Button("Cancel") { dismiss() }.buttonStyle(PassageButtonStyle(.quiet))
            .disabled(draft.sending || draft.sent != nil)
        }
      }
      .padding(.horizontal, 20).padding(.vertical, 8)
    }
    .foregroundStyle(Color.passageInk)
    .background(Color.passageTicket)
    .toolbar {
      ToolbarItemGroup(placement: .keyboard) {
        Spacer()
        Button("Done") { editing = false }.accessibilityIdentifier("penalty.keyboardDone")
      }
    }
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
            Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 240)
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
      .task(id: photo.item) { await photo.loadSelection() }
      if photo.failed {
        Text("Couldn’t load that photo. Choose another.").foregroundStyle(Color(.accent))
      }
      if photo.data != nil || photo.failed {
        Button("Remove photo") { photo.clear() }.buttonStyle(PassageButtonStyle(.quiet))
      }
    }
  }

  private func send() {
    editing = false
    Task {
      guard let owner = account.currentUser?.id,
            let result = await draft.submit(plan: plan, account: account, send: { id, body, solo in
              try await PlanService.shared.requestPenaltyApproval(planId: id, request: body, isSolo: solo)
            }) else { return }
      showingReceipt = true
      await plans.proofChanged(result, viewer: owner)
    }
  }
}
