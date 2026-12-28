import SwiftUI

struct ReportContentSheet: View {
  let contentType: ContentReportType
  let contentId: Int
  let reportedUserId: Int?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accountManager) private var account
  @State private var selected: ContentReportReason = .inappropriate
  @State private var details = ""
  @State private var submitting = false
  @State private var receipt: Receipt?
  @FocusState private var editing: Bool

  private enum Receipt {
    case submitted, duplicate, unavailable, retry

    var title: LocalizedStringKey {
      switch self {
      case .submitted: "Report submitted"
      case .duplicate: "Already reported"
      case .unavailable: "Content unavailable"
      case .retry: "Report not sent"
      }
    }

    var message: LocalizedStringKey {
      switch self {
      case .submitted: "Thank you for helping keep Puctee safe."
      case .duplicate: "You already have a pending report for this content."
      case .unavailable: "This content is no longer available."
      case .retry: "Check your connection and try again."
      }
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      PassageSheetHeader(title: Text(contentType.title), closeID: "report.close") { dismiss() }
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Text("What’s wrong with this content?").font(.subheadline)
            .foregroundStyle(Color.passageSecondary).padding(.bottom, 12)
          ForEach(ContentReportReason.allCases, id: \.self) { reason in
            Button { selected = reason } label: {
              HStack {
                Text(reason.title).fontWeight(selected == reason ? .bold : .regular)
                  .multilineTextAlignment(.leading)
                Spacer()
                if selected == reason { Image(systemName: "checkmark").accessibilityHidden(true) }
              }
              .foregroundStyle(selected == reason ? Color(.accent) : Color.passageInk)
              .padding(.vertical, 10).frame(minHeight: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected == reason ? .isSelected : [])
            .accessibilityIdentifier("report.reason.\(reason.rawValue)")
            Divider()
          }
          Text("Details (optional)").font(.subheadline).foregroundStyle(Color.passageSecondary)
            .accessibilityHidden(true).padding(.top, 14).padding(.bottom, 6)
          TextField("", text: $details, axis: .vertical)
            .focused($editing).lineLimit(3...8)
            .padding(14)
            .background(Color.passageCanvas, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.passageSecondary.opacity(0.3)))
            .accessibilityLabel("Details (optional)")
            .accessibilityIdentifier("report.details")
          Text("You can find this report in Settings under My reports.").font(.footnote)
            .foregroundStyle(Color.passageSecondary).padding(.top, 12)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
      }
      .scrollDismissesKeyboard(.interactively)
      .scrollBounceBehavior(.basedOnSize)
      VStack(spacing: 4) {
        if editing {
          Button("Done") { editing = false }
            .buttonStyle(PassageButtonStyle(.quiet))
            .accessibilityIdentifier("report.keyboardDone")
        } else {
          Button(action: submit) {
            if submitting { ProgressView("Sending report…") }
            else { Text("Submit report") }
          }
          .buttonStyle(PassageButtonStyle())
          .accessibilityIdentifier("report.submit")
          Button("Cancel") { dismiss() }.buttonStyle(PassageButtonStyle(.quiet))
        }
      }
      .padding(.horizontal, 20).padding(.vertical, 8)
    }
    .disabled(submitting)
    .foregroundStyle(Color.passageInk)
    .background(Color.passageTicket)
    .presentationDragIndicator(contentType == .penaltyRequest ? .hidden : .visible)
    .interactiveDismissDisabled(submitting)
    .alert(receipt?.title ?? "", isPresented: Binding(
      get: { receipt != nil }, set: { if !$0 { receipt = nil } }
    ), presenting: receipt) { outcome in
      Button("OK", role: .cancel) { if outcome != .retry { dismiss() } }
    } message: { outcome in Text(outcome.message) }
  }

  private func submit() {
    guard !submitting, let owner = account.currentUser?.id, reportedUserId != owner else { return }
    let session = account.session
    let text = details.trimmingCharacters(in: .whitespacesAndNewlines)
    let report = ContentReportCreate(reportedUserId: reportedUserId, contentType: contentType,
                                     contentId: contentId, reason: selected, description: text.isEmpty ? nil : text)
    editing = false
    submitting = true
    Task {
      defer { submitting = false }
      guard account.session == session else { return }
      let outcome: Receipt
      do {
        try await ModerationService.shared.reportContent(report)
        outcome = .submitted
      } catch AuthError.serverError(400) {
        outcome = .duplicate
      } catch AuthError.serverError(let code) where code == 403 || code == 404 {
        outcome = .unavailable
      } catch {
        outcome = .retry
      }
      if account.session == session { receipt = outcome }
    }
  }
}
