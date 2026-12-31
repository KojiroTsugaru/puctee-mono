import SwiftUI

struct InvitationAccess: Decodable {
  let friendsOnly: Bool
  let code: String?
  let token: String?

  var link: URL? {
    guard let token, let code, Invitation.Credential.typed(code) == .code(code),
          let deepLink = URL(string: "puctee://invite#" + token),
          Invitation.token(from: deepLink) == token,
          var url = URLComponents(string: Env.API.baseURL) else { return nil }
    url.path = "/invite"
    url.query = nil
    url.fragment = token
    return url.url
  }
}

struct ManageInvitation: View {
  private enum Change {
    case revoke, regenerate, remove(User)

    var title: LocalizedStringKey {
      switch self {
      case .revoke: "Revoke invitation?"
      case .regenerate: "Generate a new link and code?"
      case let .remove(member): "Remove \(member.displayName)?"
      }
    }

    var action: LocalizedStringKey {
      switch self {
      case .revoke: "Revoke invitation"
      case .regenerate: "Generate"
      case .remove: "Remove"
      }
    }

    var explanation: LocalizedStringKey {
      switch self {
      case .revoke: "The link and code will stop working. Existing participants will stay in the plan."
      case .regenerate: "The old link and code will stop working. Removed participants can use the new invitation if eligible."
      case .remove: "They’ll lose access and can’t rejoin unless you generate a new invitation."
      }
    }
  }

  let plan: Plan
  var afterCreation = false
  @Environment(\.dismiss) private var dismiss
  @Environment(\.planManager) private var plans
  @Environment(\.accountManager) private var account
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.scenePhase) private var scene
  @State private var access: InvitationAccess?
  @State private var members: [User] = []
  @State private var busy = false
  @State private var failed = false
  @State private var unavailable = false
  @State private var change: Change?

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if afterCreation {
            Text("Share with your friends")
              .font(.title2.bold())
              .frame(maxWidth: .infinity)
              .multilineTextAlignment(.center)
              .accessibilityAddTraits(.isHeader)
              .accessibilityIdentifier("created.heading")
          } else if !unavailable {
            VStack(alignment: .leading, spacing: 6) {
              Text(plan.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
              Text(plan.startTime, format: .dateTime.weekday().month().day().hour().minute())
                .foregroundStyle(Color.passageSecondary)
            }
          }
          if unavailable {
            ContentUnavailableView("Invitation unavailable", systemImage: "calendar.badge.exclamationmark")
              .accessibilityIdentifier("share.unavailable")
          } else if failed {
            Text("Couldn’t update the invitation. Reload to check its current status.")
              .foregroundStyle(Color(.accent))
            Button("Reload") { Task { await update() } }
              .buttonStyle(PassageButtonStyle(.secondary))
              .accessibilityIdentifier("share.retry")
          } else if let access {
            if afterCreation {
              CelebratePlanCreationModal(access: access) { restricted in
                Task { await update(policy: restricted) }
              }
            } else {
              policy(access)
              credential(access)
              management(access)
            }
          } else {
            ProgressView("Loading invitation…").frame(maxWidth: .infinity)
          }
          if afterCreation {
            Button("Close") { dismiss() }
              .buttonStyle(PassageButtonStyle(.quiet))
              .accessibilityIdentifier("created.close")
          }
        }
        .padding(20)
        .disabled(busy)
        .foregroundStyle(Color.passageInk)
      }
      .background(Color.passageTicket)
      .navigationTitle("Share plan")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        Button("Done") { dismiss() }
          .accessibilityIdentifier("share.done")
          .disabled(busy)
      }
      .toolbar(afterCreation ? .hidden : .visible, for: .navigationBar)
      .interactiveDismissDisabled(busy)
      .overlay {
        if busy && access != nil {
          ProgressView().padding().background(.regularMaterial, in: Circle())
        }
      }
      .alert(change?.title ?? "Share plan", isPresented: Binding(
        get: { change != nil }, set: { if !$0 { change = nil } }
      ), presenting: change) { proposed in
        Button(proposed.action, role: .destructive) {
          Task { await update(change: proposed) }
        }
        Button("Cancel", role: .cancel) {}
      } message: { proposed in Text(proposed.explanation) }
      .task { await update() }
      .task(id: plan.startTime) {
        do {
          while plan.startTime > Date() {
            try await Task.sleep(for: .seconds(max(0, min(86400, plan.startTime.timeIntervalSinceNow))))
          }
          try Task.checkCancellation()
          invalidate()
        } catch { return }
      }
      .onChange(of: scene) { _, value in
        if value == .active { Task { await update() } }
      }
    }
  }

  private func policy(_ access: InvitationAccess) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Who can join").font(.headline).accessibilityAddTraits(.isHeader)
      ForEach([true, false], id: \.self) { restricted in
        let selected = access.friendsOnly == restricted
        Button {
          if !selected { Task { await update(policy: restricted) } }
        } label: {
          HStack {
            Text(restricted ? "Friends only" : "Anyone with the link")
            Spacer()
            if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
          }
          .foregroundStyle(selected ? Color(.accent) : .passageInk)
          .font(.body.weight(selected ? .bold : .medium))
          .padding(.vertical, 8)
          .frame(minHeight: 48)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(restricted ? "share.friends" : "share.anyone")
        Divider()
      }
      Text("The link and code follow the same rule and expire when the plan starts.")
        .font(.footnote)
        .foregroundStyle(Color.passageSecondary)
        .padding(.top, 10)
    }
  }

  @ViewBuilder private func credential(_ access: InvitationAccess) -> some View {
    if let link = access.link, let code = access.code {
      Text(verbatim: code)
        .privacySensitive()
        .font(.headline.monospaced())
        .textSelection(.enabled)
        .multilineTextAlignment(.center)
        .padding(14)
        .frame(maxWidth: .infinity)
        .foregroundStyle(Color(.accent))
        .overlay(RoundedRectangle(cornerRadius: 14)
          .stroke(Color.passageSecondary.opacity(0.4), style: StrokeStyle(dash: [4, 3])))
        .accessibilityIdentifier("share.code")
      let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
      layout {
        ShareLink("Share link", item: link)
          .buttonStyle(PassageButtonStyle(.secondary))
          .accessibilityIdentifier("share.link")
        ShareLink("Share code", item: code)
          .buttonStyle(PassageButtonStyle(.secondary))
          .accessibilityIdentifier("share.sendCode")
      }
    } else {
      Label("Invitation revoked", systemImage: "link.badge.plus")
        .foregroundStyle(Color.passageSecondary)
        .accessibilityIdentifier("share.revoked")
    }
  }

  private func management(_ access: InvitationAccess) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if access.link != nil {
        action("Revoke invitation", image: "xmark", id: "share.revoke") { change = .revoke }
      }
      action("New link and code", image: "arrow.clockwise", id: "share.generate") { change = .regenerate }
      if !members.isEmpty {
        Text("Participants").font(.headline).padding(.top, 18).accessibilityAddTraits(.isHeader)
        ForEach(members) { member in
          action("Remove \(member.displayName)", image: "minus", id: "share.remove.\(member.id)") {
            change = .remove(member)
          }
        }
      }
    }
  }

  @ViewBuilder private func action(_ name: LocalizedStringKey, image: String, id: String,
                      perform: @escaping () -> Void) -> some View {
    Button(action: perform) {
      HStack {
        Label(name, systemImage: image)
        Spacer()
        Image(systemName: "chevron.right").accessibilityHidden(true)
      }
      .foregroundStyle(Color(.accent))
      .multilineTextAlignment(.leading)
      .padding(.vertical, 10)
      .frame(minHeight: 48)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier(id)
    Divider()
  }

  private func invalidate() {
    access = nil
    unavailable = true
    change = nil
  }

  private func update(policy: Bool? = nil, change: Change? = nil) async {
    guard !busy, !unavailable else { return }
    guard let owner = account.currentUser?.id, plan.access(for: owner, at: Date()) == .host else { return invalidate() }
    busy = true
    failed = false
    defer { busy = false }
    do {
      let fields: [String: Any]?
      switch change {
      case let .remove(member):
        try await Invitation.send("\(plan.id)/members/\(member.id)", method: "DELETE")
        guard owner == account.currentUser?.id, !Task.isCancelled else { return }
        members.removeAll { $0.id == member.id }
        await plans.fetchPlans()
        return
      case .regenerate: fields = ["action": "regenerate"]
      case .revoke: fields = ["action": "revoke"]
      case nil: fields = policy.map { ["friends_only": $0] }
      }
      let data = try await Invitation.send("\(plan.id)/share", method: fields == nil ? "GET" : "PUT", fields: fields)
      if fields == nil && !afterCreation {
        let current = try await plans.fetchPlan(id: plan.id)
        guard current.access(for: owner, at: Date()) == .host else { return invalidate() }
        members = current.participants.filter { $0.id != owner }
      }
      guard !Task.isCancelled, owner == account.currentUser?.id, !unavailable else { return }
      access = try SnakeCaseJSONDecoder().decode(InvitationAccess.self, from: data)
    } catch {
      access = nil
      switch error {
      case AuthError.serverError(403), AuthError.serverError(410): invalidate()
      case AuthError.serverError(404) where change == nil: invalidate()
      default:
        failed = true
        if case .remove = change { await plans.fetchPlans() }
      }
    }
  }
}
