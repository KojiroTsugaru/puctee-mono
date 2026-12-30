import SwiftUI
import Testing
@testable import puctee

@MainActor
struct PenaltyProofTests {
  @Test func consecutivePushesAndDetailTapsKeepOneReviewPerRequest() async throws {
    let links = DeepLinkHandler()
    let modal = ModalCoordinator(deepLink: links)
    links.handlePenaltyApprovalRequest(requestId: 44)
    links.handlePenaltyApprovalRequest(requestId: 45)
    try await Task.sleep(for: .milliseconds(30))
    #expect(modal.current == .penaltyApprovalRequest(requestId: 44))
    #expect(!modal.enqueue(.penaltyApprovalRequest(requestId: 44)))
    modal.dismissCurrent()
    #expect(modal.current == .penaltyApprovalRequest(requestId: 45))
    modal.dismissCurrent()
    #expect(modal.current == nil && links.pendingPenaltyRequestId == nil)
  }
}

extension PenaltyProofTests {
  private typealias Proof = PenaltyApprovalRequestResponse

  private func member(_ id: Int) -> User {
    User(id: id, email: "", displayName: "Participant \(id)", username: "member\(id)")
  }

  private func plan(_ roster: [Int] = [1, 2, 3]) -> Plan {
    Plan(hostId: 1, id: 6, title: "Gallery visit", startTime: .now - 600, status: .completed,
         location: Location(name: "Entrance", latitude: 0, longitude: 0), createdAt: .now - 1200,
         updatedAt: nil, participants: roster.map(member), penalties: [Penalty(id: 8, content: "Coffee for everyone")])
  }

  private func proof(_ status: Proof.Status = .pending, id: Int = 44, reviewer: Int? = nil) -> Proof {
    Proof(id: id, planId: 6, penaltyUserId: 2, penaltyName: "Coffee for everyone",
          comment: "Coffee", status: status, approverUserId: reviewer,
          approvedAt: status == .approved ? .now : nil, createdAt: .now, updatedAt: nil)
  }

  @Test func proofPhotoDeadlineIsExclusive() throws {
    var receipt = proof(.approved)
    let deadline = Date(timeIntervalSince1970: 2_000_000_000)
    #expect(!receipt.photoExpired(at: deadline))
    receipt.proofExpiresAt = deadline
    #expect(!receipt.photoExpired(at: deadline - 1))
    #expect(receipt.photoExpired(at: deadline))
    #expect(receipt.photoExpired(at: deadline + 1))
  }

  @Test func photoFailureRetryAndDuplicateSubmissionKeepOneDraft() async throws {
    let account = AccountManager()
    account.currentUser = member(2)
    let draft = ProofDraft()
    #expect(draft.canSubmit)
    draft.comment = String(repeating: "飲", count: 501)
    #expect(!draft.canSubmit && draft.tooLong)
    draft.comment = " Coffee "
    let image = UIGraphicsImageRenderer(size: CGSize(width: 1900, height: 20)).image { context in
      UIColor.blue.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 1900, height: 20))
    }
    let png = try #require(image.pngData())
    await draft.photo.load { Data([1, 2, 3]) }
    #expect(draft.photo.failed && !draft.canSubmit)
    draft.photo.clear()
    await draft.photo.load {
      #expect(draft.photo.loading && !draft.canSubmit)
      return png
    }
    let prepared = try #require(draft.photo.data)
    let bitmap = try #require(UIImage(data: prepared)?.cgImage)
    #expect(bitmap.width == 1600 && draft.canSubmit)
    var posts = 0
    func send(_ planID: Int, _ body: PenaltyApprovalRequest, _ solo: Bool) async throws -> Proof {
      posts += 1
      #expect(planID == 6 && !solo)
      #expect(body.comment == "Coffee" && body.proof_image_data == prepared.base64EncodedString())
      #expect(draft.sending && !draft.canSubmit)
      if posts == 1 { throw AuthError.serverError(503) }
      try await Task.sleep(for: .milliseconds(40))
      // Everyone else is blocked. The response determines completion.
      return proof(.approved, reviewer: 2)
    }
    let first = await draft.submit(plan: plan(), account: account, send: send)
    #expect(first == nil && draft.error != nil && draft.canSubmit)
    #expect(draft.comment == " Coffee " && draft.photo.data == prepared)
    let retry = Task { await draft.submit(plan: plan(), account: account, send: send) }
    for _ in 0..<50 where !draft.sending { try await Task.sleep(for: .milliseconds(1)) }
    let duplicate = await draft.submit(plan: plan(), account: account, send: send)
    let result = await retry.value
    #expect(duplicate == nil && result?.status == .approved && posts == 2)
    #expect(draft.sent == result && draft.error == nil && !draft.canSubmit)
  }

  @Test func removedMeetupPreventsProofRetry() async {
    let account = AccountManager()
    account.currentUser = member(2)
    let draft = ProofDraft()
    let result = await draft.submit(plan: plan(), account: account) { _, _, _ in
      throw AuthError.serverError(404)
    }
    #expect(result == nil && draft.unavailable && !draft.canSubmit)
  }

  @Test func filteredCommentKeepsTheDraftAndAcceptsACorrection() async {
    let account = AccountManager()
    account.currentUser = member(2)
    let draft = ProofDraft()
    draft.comment = "Filtered text"
    let rejected = await draft.submit(plan: plan(), account: account) { _, _, _ in
      throw AuthError.serverError(400)
    }
    #expect(rejected == nil && draft.error != nil && draft.comment == "Filtered text" && draft.canSubmit)
    draft.comment = "Coffee"
    let result = await draft.submit(plan: plan(), account: account) { _, body, _ in
      #expect(body.comment == "Coffee")
      return proof()
    }
    #expect(result?.comment == "Coffee" && draft.error == nil && !draft.canSubmit)
  }

  @Test func cancelAndSwitchCannotRestoreAnOldPhotoOrSubmission() async {
    let draft = ProofDraft()
    let account = AccountManager()
    account.currentUser = member(2)
    await draft.photo.load {
      draft.photo.clear()
      return nil
    }
    #expect(!draft.photo.failed && draft.photo.data == nil)
    let result = await draft.submit(plan: plan([2]), account: account) { _, body, solo in
      #expect(solo && body.proof_image_data == nil && body.comment == "")
      account.currentUser = member(3)
      return proof(.approved, reviewer: 2)
    }
    #expect(result == nil && draft.sent == nil && !draft.sending)
  }

  @Test func hostPeerAuthorAndStaleReviewsUseTheSameDecisionCheck() async {
    let account = AccountManager()
    let model = PenaltyReviewModel()
    for viewer in [1, 2, 3, 4] {
      account.currentUser = member(viewer)
      for state in [Proof.Status.pending, .approved, .declined] {
        await model.load(id: 44, account: account, request: { _ in proof(state) }, plan: { _ in plan() })
        if viewer == 4 {
          #expect(model.problem == .unavailable && model.detail == nil)
        } else {
          #expect(model.detail?.author.id == 2)
          #expect(model.detail?.canReview == (viewer != 2 && state == .pending))
        }
        if viewer == 2 || viewer == 4 || state != .pending {
          let result = await model.decide(approve: true, account: account) { _, _, _ in
            Issue.record("Submitted a forbidden decision")
            return proof(.approved)
          }
          #expect(result == nil)
        }
      }
    }
    account.currentUser = member(3)
    for code in [403, 404, 503] {
      await model.load(id: 44, account: account, request: { _ in throw AuthError.serverError(code) },
                       plan: { _ in Issue.record("Read membership for denied proof"); return plan() })
      #expect(model.detail == nil)
      #expect(model.problem == (code == 503 ? .network : .unavailable))
    }
    await model.load(id: 44, account: account, request: { _ in proof(id: 999) }, plan: { _ in plan() })
    #expect(model.problem == .unavailable && model.detail == nil)
    await model.load(id: 44, account: account, request: { _ in proof() }, plan: { _ in
      account.currentUser = member(1)
      return plan()
    })
    #expect(model.detail == nil)
  }

  @Test func postFailureRequiresRevalidationAndTheFirstDecisionWins() async {
    let account = AccountManager()
    account.currentUser = member(3)
    let model = PenaltyReviewModel()
    var calls = 0
    await model.load(id: 44, account: account, request: { _ in proof() }, plan: { _ in plan() })
    let failed = await model.decide(approve: true, account: account) { _, _, _ in
      calls += 1
      throw URLError(.timedOut)
    }
    #expect(failed == nil && model.decisionFailed && model.detail == nil)
    _ = await model.decide(approve: true, account: account) { _, _, _ in calls += 1; return proof() }
    #expect(calls == 1)
    await model.load(id: 44, account: account, request: { _ in proof() }, plan: { _ in plan() })
    let deciding = Task {
      await model.decide(approve: false, account: account) { planID, requestID, approve in
        #expect(!approve && planID == 6 && requestID == 44)
        calls += 1
        try await Task.sleep(for: .milliseconds(40))
        return proof(.declined, reviewer: 3)
      }
    }
    for _ in 0..<50 where !model.sending { await Task.yield() }
    _ = await model.decide(approve: true, account: account) { _, _, _ in calls += 1; return proof() }
    let winner = await deciding.value
    #expect(winner?.status == .declined && calls == 2 && model.detail?.canReview == false)
    #expect(!model.decisionFailed)
  }

  @Test func proofDetailsHandleExemptionFailureAndNoPenaltySeparately() async throws {
    let detail = PlanDetailModel(id: 6)
    await detail.load(viewer: 2) { _ in plan() }
    await detail.loadProof { _ in throw URLError(.timedOut) }
    guard case .failed = detail.proof else { Issue.record("Lost the retry path"); return }
    await detail.loadProof { _ in (.exempted, []) }
    #expect(detail.proof.status == .exempted)
    #expect(detail.plan?.viewerPenaltyStatus == .exempted)
    await detail.loadProof { _ in (.pendingApproval, [proof()]) }
    #expect(detail.plan?.viewerPenaltyStatus == .pendingApproval)
    #expect(detail.plan?.pendingReviewIds == [])
    await detail.load(viewer: 1) { _ in plan() }
    await detail.loadProof { _ in (.none, [proof(), proof(.declined, id: 45)]) }
    #expect(detail.plan?.pendingReviewIds == [44])
    let withoutPenalty = Plan(hostId: 1, id: 6, title: "Walk", startTime: .now - 600, status: .completed,
                              location: Location(name: "Entrance", latitude: 0, longitude: 0),
                              createdAt: .now - 1200, updatedAt: nil, participants: [member(1)], penalties: [])
    await detail.load(viewer: 1) { _ in withoutPenalty }
    await detail.loadProof { _ in
      Issue.record("Requested proof for a plan with no penalties")
      return (.required, [])
    }
    guard case .idle = detail.proof else { Issue.record("Showed a penalty where none exists"); return }
    let account = AccountManager()
    account.currentUser = member(2)
    let manager = PlanManager(accountManager: account, load: { _ in throw URLError(.notConnectedToInternet) })
    var past = plan()
    past.viewerPenaltyStatus = .required
    manager.myPlans = [past]
    await manager.proofChanged(proof(.pending), viewer: 2)
    #expect(manager.myPlans.first?.viewerPenaltyStatus == .pendingApproval && manager.loadFailed)
    await manager.proofChanged(proof(.approved, reviewer: 1), viewer: 2)
    #expect(manager.myPlans.first?.viewerPenaltyStatus == .completed)
    account.currentUser = member(3)
    past.pendingReviewIds = [44, 45]
    manager.myPlans = [past]
    await manager.proofChanged(proof(.declined, reviewer: 3), viewer: 3)
    #expect(manager.myPlans.first?.pendingReviewIds == [45])
    await manager.proofChanged(proof(id: 45), viewer: 2)
    #expect(manager.myPlans.first?.viewerPenaltyStatus == .required)
    try recordScreen(PlanDetailPenaltySection(plan: past, proof: .loaded(.exempted, []), retry: {})
      .environmentObject(ModalCoordinator(deepLink: DeepLinkHandler()))
      .padding().background(Color.passageCanvas), named: "penalty-exempt", scheme: .light)
  }

  @Test func notificationRecipientAndSessionProtectForegroundAndColdReview() async throws {
    let links = DeepLinkHandler()
    let modal = ModalCoordinator(deepLink: links)
    var reads = 0
    let notifications = NotificationManager(links: links) { id in
      reads += 1
      if id == 99 { try? await Task.sleep(for: .milliseconds(60)) }
      return proof(id == 45 ? .declined : .pending, id: id)
    }
    notifications.openReview(0, recipient: 1, tapped: true)
    notifications.openReview(44, recipient: 1, tapped: true)
    notifications.openReview(44, recipient: 1, tapped: true)
    notifications.openReview(46, recipient: 2, tapped: true)
    #expect(modal.current == nil)
    notifications.accountChanged(1)
    #expect(modal.current == .penaltyApprovalRequest(requestId: 44))
    notifications.openReview(44, recipient: 1, tapped: false)
    notifications.openReview(44, recipient: 1, tapped: true)
    modal.dismissCurrent()
    #expect(modal.current == nil && reads == 0)
    notifications.openReview(45, recipient: 1, tapped: false)
    notifications.openReview(45, recipient: 1, tapped: false)
    try await Task.sleep(for: .milliseconds(20))
    #expect(modal.current == nil && reads == 1)
    notifications.openReview(45, recipient: 1, tapped: true)
    #expect(modal.current == .penaltyApprovalRequest(requestId: 45))
    modal.dismissCurrent()
    notifications.openReview(99, recipient: 1, tapped: false)
    await Task.yield()
    notifications.accountChanged(3)
    notifications.openReview(44, recipient: 1, tapped: true)
    try await Task.sleep(for: .milliseconds(80))
    #expect(modal.current == nil)
  }
}
