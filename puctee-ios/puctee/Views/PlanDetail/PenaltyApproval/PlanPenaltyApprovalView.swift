import SwiftUI

@MainActor @Observable
final class PenaltyReviewModel {
  typealias Request = PenaltyApprovalRequestResponse
  enum Problem { case unavailable, network }

  struct Detail {
    let plan: Plan
    let request: Request
    let viewer: Int
    let author: User

    var canReview: Bool {
      request.status == .pending && author.id != viewer
    }

    init?(plan: Plan, request: Request, viewer: Int) {
      guard plan.id == request.planId,
            plan.access(for: viewer, at: .now) != .unavailable,
            let author = plan.participants.first(where: { $0.id == request.penaltyUserId }) else { return nil }
      self.plan = plan
      self.request = request
      self.viewer = viewer
      self.author = author
    }
  }

  private(set) var detail: Detail?
  private(set) var problem: Problem?
  private(set) var sending = false
  private(set) var decisionFailed = false
  private var revision = UUID()

  func load(id: Int, account: AccountManager, request: (Int) async throws -> Request,
            plan: (Int) async throws -> Plan) async {
    guard !sending else { return }
    let token = UUID()
    revision = token
    detail = nil
    problem = nil
    decisionFailed = false
    guard let owner = account.currentUser?.id, id > 0 else {
      problem = .unavailable
      return
    }
    do {
      // Revalidate the ID for both a row tap and a delivered notification.
      // The request endpoint checks both directions of the block relation.
      let proof = try await request(id)
      guard revision == token, !Task.isCancelled, owner == account.currentUser?.id else { return }
      guard proof.id == id else { throw AuthError.invalidResponse }
      let membership = try await plan(proof.planId)
      guard revision == token, !Task.isCancelled, owner == account.currentUser?.id else { return }
      detail = Detail(plan: membership, request: proof, viewer: owner)
      if detail == nil { problem = .unavailable }
    } catch {
      guard revision == token, !Task.isCancelled, owner == account.currentUser?.id else { return }
      switch error {
      case AuthError.serverError(403), AuthError.serverError(404), AuthError.invalidResponse:
        problem = .unavailable
      default: problem = .network
      }
    }
  }

  func decide(approve: Bool, account: AccountManager,
              send: (Int, Int, Bool) async throws -> Request) async -> Request? {
    guard let detail, detail.canReview, !sending, !decisionFailed,
          account.currentUser?.id == detail.viewer else { return nil }
    sending = true
    defer { sending = false }
    do {
      let result = try await send(detail.plan.id, detail.request.id, approve)
      guard account.currentUser?.id == detail.viewer, !Task.isCancelled else { return nil }
      guard result.id == detail.request.id, result.penaltyUserId == detail.author.id,
            result.status == (approve ? .approved : .declined), result.approverUserId == detail.viewer,
            let updated = Detail(plan: detail.plan, request: result, viewer: detail.viewer)
      else { throw AuthError.invalidResponse }
      self.detail = updated
      return result
    } catch {
      guard account.currentUser?.id == detail.viewer, !Task.isCancelled else { return nil }
      // Another reviewer may already have decided. Always read again
      // before offering to send a second decision.
      self.detail = nil
      switch error {
      case AuthError.serverError(403), AuthError.serverError(404): problem = .unavailable
      default: decisionFailed = true
      }
      return nil
    }
  }
}

struct PlanPenaltyApprovalView: View {
  let approvalRequestId: Int
  let close: () -> Void
  @Environment(\.accountManager) private var account
  @Environment(\.planManager) private var plans
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.scenePhase) private var scene
  @State private var model = PenaltyReviewModel()
  @State private var reporting = false

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Capsule().fill(Color.passageTrack).frame(width: 36, height: 5)
        .frame(maxWidth: .infinity).accessibilityHidden(true)
      HStack(spacing: 8) {
        Text("Penalty approval").font(.title3.bold()).accessibilityAddTraits(.isHeader)
        Spacer(minLength: 0)
        if let detail = model.detail, detail.viewer == account.currentUser?.id, detail.author.id != detail.viewer {
          Button { reporting = true } label: {
            Image(systemName: "flag").frame(width: 44, height: 44)
          }
          .foregroundStyle(Color(.accent))
          .accessibilityLabel("Report proof")
          .accessibilityIdentifier("review.report")
          .disabled(model.sending)
        }
        Button(action: close) {
          Image(systemName: "xmark").frame(width: 44, height: 44).background(Color.passageTrack, in: Circle())
        }
        .accessibilityLabel("Close").accessibilityIdentifier("review.close").disabled(model.sending)
      }

      if let detail = model.detail, detail.viewer == account.currentUser?.id {
        content(detail)
      } else if model.problem == .unavailable {
        Text("This request is no longer available.").accessibilityIdentifier("review.unavailable")
      } else if model.problem == .network || model.decisionFailed {
        Text(model.decisionFailed ? "Couldn’t confirm the decision. Reload to check the result."
                                  : "Couldn’t load this request. Check your connection and try again.")
          .foregroundStyle(Color.passageSecondary)
        Button("Retry") { Task { await load() } }
          .buttonStyle(PassageButtonStyle(.secondary))
          .accessibilityIdentifier("review.retry")
      } else {
        ProgressView("Loading request…").frame(maxWidth: .infinity)
          .accessibilityIdentifier("review.loading")
      }
      Button("Cancel", action: close).buttonStyle(PassageButtonStyle(.quiet)).disabled(model.sending)
    }
    .padding(.horizontal, 20).padding(.vertical, 16)
    .foregroundStyle(Color.passageInk)
    .background(Color.passageTicket, in: UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26))
    .task(id: approvalRequestId) { await load() }
    .onChange(of: scene) { _, value in
      if value == .active && !reporting && !model.sending { Task { await load() } }
    }
    // A card over the transparent review window exposes the underlying
    // plan behind a white status bar. Give this form its own opaque surface.
    .fullScreenCover(isPresented: $reporting) {
      if let detail = model.detail, detail.viewer == account.currentUser?.id, detail.author.id != detail.viewer {
        ReportContentSheet(contentType: .penaltyRequest, contentId: approvalRequestId, reportedUserId: detail.author.id)
      }
    }
  }

  @ViewBuilder
  private func content(_ detail: PenaltyReviewModel.Detail) -> some View {
    let request = detail.request
    Text(detail.plan.title).font(.subheadline).foregroundStyle(Color.passageSecondary)
    if let name = request.penaltyName { Text(name).font(.title.bold()) }
    HStack(spacing: 10) {
      ParticipantsStackView(for: [detail.author], size: 40).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(detail.author.displayName).font(.headline).accessibilityIdentifier("review.author")
        Text(request.createdAt, format: .dateTime.year().month().day().hour().minute())
          .font(.subheadline).foregroundStyle(Color.passageSecondary)
      }
    }
    if request.hasProofImage == true {
      ProofImage(request: request, reload: load).id(request.proofExpiresAt)
    } else if request.proofExpiresAt != nil {
      // The server may already have expired the photo even if this clock is behind.
      Text("Proof photo expired").foregroundStyle(Color.passageSecondary)
    }
    if let comment = request.comment, !comment.isEmpty {
      Text(comment).frame(maxWidth: .infinity, alignment: .leading)
        .padding(16).background(Color.passageCanvas, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityIdentifier("review.comment")
    }
    if model.sending {
      ProgressView("Saving decision…").frame(maxWidth: .infinity)
    } else if detail.canReview {
      let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
      layout {
        Button("Decline request") { decide(false) }
          .buttonStyle(PassageButtonStyle(.secondary)).accessibilityIdentifier("review.decline")
        Button("Approve") { decide(true) }
          .buttonStyle(PassageButtonStyle()).accessibilityIdentifier("review.approve")
      }
    } else {
      Text(request.status.title).font(.headline)
        .foregroundStyle(request.status == .approved ? Color.passageSuccess : Color(.accent))
        .accessibilityIdentifier("review.\(request.status.rawValue)")
    }
  }

  private func load() async {
    await model.load(id: approvalRequestId, account: account, request: {
      try await PlanService.shared.fetchPenaltyApprovalRequest(requestId: $0)
    }, plan: plans.fetchPlan(id:))
    if model.problem == .unavailable { await plans.refreshProof() }
  }

  private func decide(_ approve: Bool) {
    Task {
      guard let owner = model.detail?.viewer else { return }
      let committed = await model.decide(approve: approve, account: account) { plan, id, approval in
        try await PlanService.shared.reviewPenalty(planId: plan, requestId: id, approve: approval)
      }
      guard owner == account.currentUser?.id else { return }
      if let committed {
        await plans.proofChanged(committed, viewer: owner)
      } else if model.decisionFailed || model.problem == .unavailable {
        await plans.refreshProof()
      }
    }
  }
}

private struct ProofImage: View {
  let request: PenaltyApprovalRequestResponse
  let reload: () async -> Void
  @Environment(\.scenePhase) private var scene
  @State private var image: UIImage?
  @State private var failed = false
  @State private var attempt = UUID()
  @State private var expired = false

  var body: some View {
    VStack(spacing: 8) {
      if expired || request.photoExpired(at: .now) {
        Text("Proof photo expired").foregroundStyle(Color.passageSecondary)
      } else if failed {
        Button("Retry loading photo") { attempt = UUID() }
          .buttonStyle(PassageButtonStyle(.secondary))
      } else if let image, scene == .active {
        Image(uiImage: image).resizable().scaledToFit()
          .clipShape(RoundedRectangle(cornerRadius: 16))
          .frame(maxWidth: .infinity, maxHeight: 300)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityLabel("Proof photo")
          .accessibilityIdentifier("review.image")
        if let expiry = request.proofExpiresAt {
          Text("Photo expires \(expiry.formatted(date: .abbreviated, time: .shortened))")
            .font(.footnote).foregroundStyle(Color.passageSecondary)
        }
      } else {
        ProgressView("Loading photo…")
      }
    }
    .onChange(of: scene) { _, phase in
      if phase != .active { image = nil }
    }
    .task(id: attempt) {
      guard !request.photoExpired(at: .now) else { return }
      failed = false
      do {
        // Construct the authenticated route locally. Never send credentials to a stored URL.
        guard let url = URL(string: Env.API.baseURL + "plans/penalty-approval-requests/\(request.id)/image")
        else { throw AuthError.badURL }
        let (data, _) = try await APIClient.shared.request(url: url, method: "GET")
        try Task.checkCancellation()
        guard scene == .active, !request.photoExpired(at: .now) else { return }
        guard let photo = UIImage(data: data) else { throw AuthError.invalidResponse }
        image = photo
        // A peer may delete the meetup or block access while this sheet stays open.
        // Recheck metadata without downloading another copy of the receipt.
        while scene == .active && !expired {
          try await Task.sleep(for: .seconds(30))
          guard !expired, scene == .active else { return }
          let latest = try await PlanService.shared.fetchPenaltyApprovalRequest(requestId: request.id)
          try Task.checkCancellation()
          if latest != request {
            image = nil
            Task { await reload() }
            return
          }
        }
      } catch AuthError.serverError(let code) where code == 403 || code == 404 {
        if !Task.isCancelled { Task { await reload() } }
      } catch {
        if !Task.isCancelled { image = nil; failed = true }
      }
    }
    .task(id: request.proofExpiresAt) {
      guard let expiry = request.proofExpiresAt else { return }
      try? await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
      guard !Task.isCancelled else { return }
      image = nil
      expired = true
    }
  }
}
