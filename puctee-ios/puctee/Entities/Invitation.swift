import SwiftUI

@MainActor
final class Invitation: ObservableObject {
  static let shared = Invitation()
  @Published var presenting = false
  @Published var credential: String?

  nonisolated static func token(from url: URL) -> String? {
    guard url.scheme == "puctee", url.host == "invite", url.path.isEmpty,
          let token = url.fragment, token.count == 32,
          token.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { return nil }
    return token
  }

  func accountChanged(from previous: Int?, to current: Int?) {
    if previous != nil && previous != current {
      presenting = false
      credential = nil
    }
    if current != nil && credential != nil { presenting = true }
  }

  func enterCode() {
    credential = nil
    presenting = true
  }

  @discardableResult
  static func send(_ path: String, method: String = "POST", fields: [String: Any]? = nil) async throws -> Data {
    guard let url = URL(string: Env.API.baseURL + "plans/" + path) else { throw AuthError.badURL }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let fields { request.httpBody = try JSONSerialization.data(withJSONObject: fields) }
    return try await APIClient.shared.request(for: request).0
  }
}

private struct PreviewDetails: Decodable {
  let id: Int
  let title: String
  let host: String
  let startTime: Date
  let place: String?
  let penalty: String?
}

struct JoinPlan: View {
  let token: String?
  @Environment(\.planManager) private var plans
  @Environment(\.dismiss) private var dismiss
  @State private var code = ""
  @State private var preview: PreviewDetails?
  @State private var busy = false
  @State private var errorMessage: String?

  private var fields: [String: String] {
    if let token { return ["token": token] }
    return ["code": code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()]
  }

  var body: some View {
    NavigationStack {
      Form {
        if let preview {
          Section(preview.title) {
            LabeledContent("Host", value: preview.host)
            Text(preview.startTime.formatted())
            if let place = preview.place { Label(place, systemImage: "mappin") }
            if let penalty = preview.penalty { LabeledContent("Penalty", value: penalty) }
          }
          Button("Join") { submit(preview) }.accessibilityIdentifier("plan.join")
        } else {
          if token == nil {
            TextField("Invitation code", text: $code)
              .textInputAutocapitalization(.characters).autocorrectionDisabled()
              .accessibilityIdentifier("plan.code")
          }
          Button("Preview plan") { submit(nil) }
            .accessibilityIdentifier("plan.preview")
            .disabled(token == nil && code.isEmpty)
        }
        if busy { ProgressView() }
        if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
      }
      .disabled(busy)
      .navigationTitle("Join a plan")
      .toolbar { Button("Cancel") { dismiss() }.disabled(busy).accessibilityIdentifier("plan.cancel") }
      .interactiveDismissDisabled(busy)
      .onAppear { if token != nil && preview == nil { submit(nil) } }
    }
  }

  private func submit(_ plan: PreviewDetails?) {
    guard !busy else { return }
    busy = true
    errorMessage = nil
    Task {
      defer { busy = false }
      do {
        if let plan {
          try await Invitation.send("\(plan.id)/join", fields: fields)
          ArrivalCheckCoordinator.shared.refresh()
          await plans.fetchPlans(by: [.upcoming, .ongoing, .completed, .cancelled])
          dismiss()
        } else {
          let data = try await Invitation.send("preview", fields: fields)
          preview = try SnakeCaseJSONDecoder().decode(PreviewDetails.self, from: data)
        }
      } catch AuthError.serverError(403) {
        errorMessage = "You can’t join this plan. Check with the host or send them a friend request."
      } catch {
        errorMessage = "Check your connection or ask the host for a valid invitation."
      }
    }
  }
}

private struct Access: Decodable {
  let friendsOnly: Bool
  let code: String?
  let token: String?
}

struct ManageInvitation: View {
  let plan: Plan
  @Environment(\.dismiss) private var dismiss
  @Environment(\.planManager) private var plans
  @State private var access: Access?
  @State private var removed = Set<Int>()
  @State private var busy = false
  @State private var failed = false

  var body: some View {
    NavigationStack {
      Form {
        if let access {
          Section("Who can join") {
            Picker("Access", selection: Binding(get: { access.friendsOnly }, set: { update(["friends_only": $0]) })) {
              Text("Friends Only").tag(true)
              Text("Anyone with the link").tag(false)
            }.pickerStyle(.inline)
            Text("This setting also applies to the code. Invitations expire at the start time.")
              .font(.footnote)
          }
          Section("Invitation") {
            if let token = access.token, let code = access.code,
               let base = URL(string: Env.API.baseURL),
               let link = URL(string: "/invite#\(token)", relativeTo: base)?.absoluteURL {
              ShareLink("Share link", item: link)
              Text(code).monospaced().textSelection(.enabled).accessibilityIdentifier("share.code")
              ShareLink("Share code", item: code)
              Button("Revoke invitation", role: .destructive) { update(["action": "revoke"]) }
            }
            Button("Generate new link and code") { update(["action": "regenerate"]) }
          }
          Section("Participants") {
            ForEach(plan.participants.filter { $0.id != plan.hostId && !removed.contains($0.id) }, id: \.id) { member in
              Button("Remove \(member.displayName)", role: .destructive) { update(remove: member.id) }
            }
          }
        }
        if busy { ProgressView() }
        if failed { Button("Couldn’t update invitation. Reload") { update() } }
      }
      .disabled(busy)
      .navigationTitle("Share plan")
      .toolbar { Button("Done") { dismiss() } }
      .onAppear { update() }
    }
  }

  private func update(_ fields: [String: Any]? = nil, remove: Int? = nil) {
    guard !busy else { return }
    busy = true
    failed = false
    Task {
      defer { busy = false }
      do {
        if let remove {
          try await Invitation.send("\(plan.id)/members/\(remove)", method: "DELETE")
          removed.insert(remove)
          await plans.fetchPlans(by: [.upcoming, .ongoing, .completed, .cancelled])
        } else {
          let data = try await Invitation.send("\(plan.id)/share", method: fields == nil ? "GET" : "PUT", fields: fields)
          access = try SnakeCaseJSONDecoder().decode(Access.self, from: data)
        }
      } catch { failed = true }
    }
  }
}
