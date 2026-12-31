import SwiftUI

/// A list entry supplies the ID only. Membership, the pin and host privileges
/// must all come from a fresh member response.
@MainActor @Observable
final class PlanDetailModel {
  enum Problem { case network, unavailable }

  let id: Int?
  private(set) var plan: Plan?
  private(set) var loading = true
  private(set) var problem: Problem?
  private(set) var proof = ProofState.idle

  enum ProofState {
    case idle, loading, failed
    case loaded(Penalty.Status, [PenaltyApprovalRequestResponse])

    var status: Penalty.Status? {
      if case let .loaded(status, _) = self { return status }
      return nil
    }
  }
  private var viewer: Int?
  private var revision = UUID()

  init(id: Int?) { self.id = id }
  convenience init(plan: Plan) { self.init(id: plan.id) }

  func invalidate() {
    revision = UUID()
    plan = nil
    viewer = nil
    proof = .idle
    problem = .unavailable
    loading = false
  }

  func load(viewer: Int?, read: (Int) async throws -> Plan) async {
    guard let viewer, let id, id > 0 else { return invalidate() }
    let token = UUID()
    revision = token
    problem = nil
    proof = .idle
    loading = true
    defer { if revision == token { loading = false } }
    do {
      let result = try await read(id)
      guard revision == token, !Task.isCancelled else { return }
      guard result.id == id, result.access(for: viewer, at: .now) != .unavailable else {
        return invalidate()
      }
      self.viewer = viewer
      plan = result
    } catch {
      guard revision == token, !Task.isCancelled else { return }
      plan = nil
      switch error {
      case AuthError.serverError(403), AuthError.serverError(404), AuthError.invalidResponse, is DecodingError:
        problem = .unavailable
      default: problem = .network
      }
    }
  }

  func loadProof(read: (Int) async throws -> (Penalty.Status, [PenaltyApprovalRequestResponse])) async {
    guard let viewer, let plan, !loading, plan.status == .completed || plan.status == .ongoing,
          plan.penalties?.isEmpty == false else { return }
    let token = UUID()
    revision = token
    proof = .loading
    do {
      let (status, rows) = try await read(plan.id)
      guard revision == token, !Task.isCancelled else { return }
      // Detail responses do not include the list projection. Use the same
      // authorized proof snapshot for the ticket and the rows below it.
      self.plan?.viewerPenaltyStatus = status
      self.plan?.pendingReviewIds = rows.compactMap {
        $0.status == .pending && $0.penaltyUserId != viewer ? $0.id : nil
      }.sorted()
      proof = .loaded(status, rows)
    } catch {
      guard revision == token, !Task.isCancelled else { return }
      proof = .failed
    }
  }
}

struct PlanDetailView: View {
  private enum Sheet: Int, Identifiable {
    case created, share, report, proof
    var id: Int { rawValue }
  }
  @Environment(\.accountManager) private var account
  @Environment(\.planManager) private var plans
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.scenePhase) private var scene
  @State private var detail: PlanDetailModel
  @State private var sheet: Sheet?
  @State private var confirmation: Int?
  @State private var editing = false
  @State private var roster = false
  @State private var confirming = false
  @State private var sending = false
  @State private var failure: LocalizedStringKey?

  init(plan: Plan) { _detail = State(initialValue: PlanDetailModel(plan: plan)) }
  init(id: Int, confirmCreation: Bool = false) {
    _detail = State(initialValue: PlanDetailModel(id: id))
    _confirmation = State(initialValue: confirmCreation ? id : nil)
  }

  private var access: Plan.Access {
    detail.plan?.access(for: account.currentUser?.id, at: max(Date(), plans.scheduleTime)) ?? .unavailable
  }

  var body: some View {
    let confirmationTitle: LocalizedStringKey = access == .host ? "Delete plan?" : "Leave plan?"
    let confirmationAction: LocalizedStringKey = access == .host ? "Delete plan" : "Leave plan"
    presentedDetail
      .alert(confirmationTitle, isPresented: $confirming) {
        Button(confirmationAction, role: .destructive) {
          depart()
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        if access == .host { Text("This plan can’t be recovered.") }
        else { Text(detail.plan?.title ?? "") }
      }
      .alert("Couldn’t update the plan", isPresented: showingFailure, presenting: failure) { _ in
        Button("OK", role: .cancel) {}
      } message: { Text($0) }
  }

  private var showingFailure: Binding<Bool> {
    Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
  }

  private var presentedDetail: some View {
    detailPage
      .sheet(item: $sheet, onDismiss: { Task { await reload() } }) { item in
        if let plan = detail.plan, access != .unavailable {
          switch item {
          case .created:
            ManageInvitation(plan: plan, afterCreation: true)
              .presentationDetents(typeSize >= .xxLarge ? [.large] : [.medium, .large])
              .presentationBackground(Color.passageTicket)
          case .share: ManageInvitation(plan: plan)
          case .report: ReportContentSheet(contentType: .plan, contentId: plan.id, reportedUserId: plan.hostId)
          case .proof:
            PlanPenaltyApprovalRequestView(plan: plan)
              .presentationDetents(typeSize >= .xxLarge ? [.large] : [.height(640), .large])
              .presentationContentInteraction(.scrolls)
              .presentationDragIndicator(.visible)
              .interactiveDismissDisabled()
          }
        }
      }
      .fullScreenCover(isPresented: $editing, onDismiss: { Task { await reload() } }) {
        if let plan = detail.plan { PlanEditorView(plan: plan) }
      }
  }

  private var detailPage: some View {
    Group {
      if let plan = detail.plan, access != .unavailable {
        content(plan)
      } else if detail.loading {
        ProgressView("Loading plan…").accessibilityIdentifier("detail.loading")
      } else {
        ContentUnavailableView {
          Label(detail.problem == .unavailable ? "Plan unavailable" : "Couldn’t load plan",
                systemImage: "calendar.badge.exclamationmark")
            .accessibilityIdentifier("detail.problem")
        } description: {
          Text(detail.problem == .unavailable
               ? "This plan was removed or you no longer have access."
               : "Check your connection and try again.")
        } actions: {
          Button("Reload") { Task { await reload() } }
            .buttonStyle(PassageButtonStyle(.secondary))
            .accessibilityIdentifier("detail.reload")
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.passageCanvas)
    .foregroundStyle(Color.passageInk)
    .navigationTitle("Plan details")
    .navigationBarTitleDisplayMode(.inline)
    .toolbarBackground(Color.passageCanvas, for: .navigationBar)
    .toolbar {
      if access != .unavailable {
        ToolbarItem(placement: .topBarTrailing) { options }
      }
    }
    .navigationDestination(isPresented: $roster) {
      if let plan = detail.plan { PlanRoster(plan: plan) }
    }
    .task { await reload() }
    .onChange(of: detail.plan?.id) { _, id in
      if let id, id == confirmation, access == .host {
        confirmation = nil
        sheet = .created
      }
    }
    .onChange(of: scene) { _, phase in
      if phase == .active && !sending && !editing && sheet == nil {
        Task { await reload() }
      }
    }
    .onChange(of: plans.myPlans.first { $0.id == detail.id }?.status) { before, after in
      guard !sending else { return }
      if before != nil && after == nil {
        revoke()
      } else if after != detail.plan?.status && !detail.loading {
        Task { await reload() }
      }
    }
    .onChange(of: plans.proofRevision) { _, _ in
      if sheet == nil && !editing && !sending { Task { await reload() } }
    }
    .onChange(of: account.currentUser?.id) { _, _ in revoke() }
  }

  private var options: some View {
    Menu {
      Button("Participants", systemImage: "person.2") { roster = true }
        .accessibilityIdentifier("plan.showRoster")
      if access == .host {
        Button("Share plan", systemImage: "square.and.arrow.up") { sheet = .share }
        Button("Edit plan", systemImage: "pencil") { editing = true }
      }
      Button("Report plan", systemImage: "flag") { sheet = .report }
        .accessibilityIdentifier("plan.report")
        .disabled(detail.plan?.hostId == nil || detail.plan?.hostId == account.currentUser?.id)
      if access == .host || access == .guest {
        Button(access == .host ? "Delete plan" : "Leave plan", role: .destructive) {
          confirming = true
        }
        .accessibilityIdentifier(access == .host ? "plan.delete" : "plan.leave")
      }
    } label: {
      Label("Plan options", systemImage: "ellipsis").frame(minWidth: 44, minHeight: 44)
    }
    .accessibilityIdentifier("plan.options")
    .disabled(sending || detail.loading)
  }

  private func content(_ plan: Plan) -> some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          PlanDetailLocationCard(plan: plan) { roster = true }
          if let owner = account.currentUser?.id, plan.status != .cancelled,
             plan.startTime <= max(.now, plans.scheduleTime),
             (plan.arrivalEnabled ?? plans.myPlans.first { $0.id == plan.id }?.arrivalEnabled) != false {
            Button("View my check-in result") {
              ArrivalCheckCoordinator.shared.openResult(ArrivalReminder(
                planId: plan.id, userId: owner, title: plan.title, startTime: plan.startTime
              ))
            }
            .buttonStyle(PassageButtonStyle(.secondary))
            .accessibilityIdentifier("plan.arrivalResult")
          }
          PlanDetailPenaltySection(plan: plan, proof: detail.proof) { Task { await reload() } }
        }
        .padding(20)
      }
      .refreshable { await reload() }
      if access == .host {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 8))
                                          : AnyLayout(HStackLayout(spacing: 10))
        layout {
          Button("Edit plan") { editing = true }
            .buttonStyle(PassageButtonStyle(.secondary))
            .accessibilityIdentifier("plan.edit")
          Button("Share plan") { sheet = .share }
            .buttonStyle(PassageButtonStyle())
            .accessibilityIdentifier("plan.share")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color.passageCanvas)
        .disabled(sending || detail.loading)
      } else if detail.proof.status == .required {
        PlanDetailActionButtonSection { sheet = .proof }
      }
    }
    .disabled(sending)
    .overlay { if sending { ProgressView().padding().background(.regularMaterial, in: Circle()) } }
  }

  private func reload() async {
    let owner = account.currentUser?.id
    await detail.load(viewer: owner, read: plans.fetchPlan(id:))
    guard !Task.isCancelled, owner == account.currentUser?.id else { return }
    await detail.loadProof(read: plans.fetchProof(planId:))
  }

  private func revoke() {
    detail.invalidate()
    roster = false
    confirming = false
    sheet = nil
    editing = false
  }

  private func depart() {
    let role = access
    guard !sending, let plan = detail.plan, role == .host || role == .guest else { return }
    sending = true
    Task {
      defer { sending = false }
      do {
        if role == .host { try await plans.deletePlan(id: plan.id) }
        else { try await plans.leavePlan(id: plan.id) }
        dismiss()
      } catch {
        failure = role == .host ? "Couldn’t delete this plan. Try again." : "Couldn’t leave this plan. Try again."
        await reload()
      }
    }
  }
}
