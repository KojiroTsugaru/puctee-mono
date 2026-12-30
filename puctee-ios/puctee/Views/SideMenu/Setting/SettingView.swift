import SwiftUI

struct SettingView: View {
  private enum Action { case logout, delete }
  @Environment(\.accountManager) private var account
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var confirmLogout = false
  @State private var confirmDelete = false
  @State private var working: Action?
  @State private var failed: Action?

  private var appVersion: String {
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–"
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "–"
    return "\(version) (\(build))"
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        heading("Account")
        Button { confirmLogout = true } label: {
          PassageListRow(label: "Log Out", icon: "rectangle.portrait.and.arrow.right")
        }
        .accessibilityIdentifier("settings.logout")
        .confirmationDialog("Log out?", isPresented: $confirmLogout, titleVisibility: .visible) {
          Button("Log Out", role: .destructive) { perform(.logout) }
          Button("Cancel", role: .cancel) {}
        } message: {
          Text("You’ll need to log in again.")
        }
        Button(role: .destructive) { confirmDelete = true } label: {
          PassageListRow(label: "Delete account", icon: "trash").foregroundStyle(Color(.accent))
        }
        .accessibilityIdentifier("settings.delete")
        .confirmationDialog("Delete account?", isPresented: $confirmDelete, titleVisibility: .visible) {
          Button("Delete", role: .destructive) { perform(.delete) }
          Button("Cancel", role: .cancel) {}
        } message: {
          Text("Your account and the upcoming and completed meetups you host will be deleted. Outstanding penalties for those meetups will be cancelled. This can’t be undone.")
        }
        if let working {
          ProgressView(working == .delete ? "Deleting account…" : "Logging out…")
            .frame(maxWidth: .infinity).padding()
        }
        Text("Deleting your account is permanent.").font(.subheadline)
          .foregroundStyle(Color.passageSecondary).padding(.horizontal, 20).padding(.top, 12)
        heading("Safety")
        NavigationLink { BlockedPeopleView() } label: {
          PassageListRow(label: "Blocked people", icon: "person.crop.circle.badge.minus")
        }
        .accessibilityIdentifier("settings.blocked")
        NavigationLink { ReportHistoryView() } label: {
          PassageListRow(label: "My reports", icon: "flag")
        }
        .accessibilityIdentifier("settings.reports")
        heading("About Puctee")
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                                  : AnyLayout(HStackLayout())
        layout {
          Text("App version").frame(maxWidth: .infinity, alignment: .leading)
          Text(verbatim: appVersion).bold().monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.version")
        .padding(.horizontal, 20).padding(.top, 6)
      }
      .buttonStyle(.plain)
      .disabled(working != nil)
      .padding(.bottom, 20)
    }
    .foregroundStyle(Color.passageInk)
    .background(Color.passageCanvas)
    .navigationTitle("Settings")
    .navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(working != nil)
    .alert(failed == .delete ? "Deletion error" : "Couldn’t log out", isPresented: Binding(
      get: { failed != nil }, set: { if !$0 { failed = nil } }
    )) {
      Button("OK", role: .cancel) {}
    } message: { Text("Check your connection and try again.") }
  }

  private func heading(_ title: LocalizedStringKey) -> some View {
    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
      .padding(.horizontal, 20).padding(.top, 26).padding(.bottom, 4)
  }

  private func perform(_ action: Action) {
    guard working == nil else { return }
    working = action
    let session = account.session
    Task {
      defer { working = nil }
      guard session == account.session else { return }
      do {
        switch action {
        case .logout: try await account.logout()
        case .delete: try await account.deleteAccount()
        }
      } catch {
        if session == account.session { failed = action }
      }
    }
  }
}

private struct BlockedPeopleView: View {
  @Environment(\.friendManager) private var friends
  @Environment(\.planManager) private var plans
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var failed = false

  var body: some View {
    SafetyList(title: "Blocked people", empty: "No blocked people", emptyID: "blocked.empty",
               icon: "person.2", list: friends.blockedPeople, read: ModerationService.shared.getBlockedUsers) { user in
      let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                        : AnyLayout(HStackLayout(spacing: 12))
      layout {
        HStack(spacing: 10) {
          ProfilePortrait(user: user)
          VStack(alignment: .leading, spacing: 4) {
            Text(user.displayName).font(.headline)
            Text(verbatim: "@\(user.username)").font(.subheadline).foregroundStyle(Color.passageSecondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Button("Unblock") {
          Task {
            do { try await friends.setBlocked(false, user: user, plans: plans) }
            catch { failed = true }
          }
        }
        .buttonStyle(PassageButtonStyle(.secondary))
        .fixedSize(horizontal: typeSize < .xxLarge, vertical: true)
        .accessibilityLabel("Unblock \(user.displayName)")
        .accessibilityIdentifier("blocked.unblock.\(user.id)")
        .disabled(friends.changingBlock != nil)
      }
    }
    .alert("Couldn’t unblock this person", isPresented: $failed) {
      Button("OK", role: .cancel) {}
    } message: { Text("Check your connection and try again.") }
  }
}

private struct ReportHistoryView: View {
  @State private var reports = LatestList<ContentReportResponse>()

  var body: some View {
    SafetyList(title: "My reports", empty: "No reports yet", emptyID: "reports.empty",
               icon: "flag", list: reports, read: ModerationService.shared.getMyReports) { report in
      VStack(alignment: .leading, spacing: 6) {
        Text(report.reason.title).font(.headline)
        Group {
          switch report.contentType {
          case .plan: Text("Plan")
          case .penaltyRequest: Text("Penalty request")
          case .userProfile: Text("Profile")
          }
          Text(report.createdAt, format: .dateTime.year().month().day())
        }
        .font(.subheadline).foregroundStyle(Color.passageSecondary)
        if report.status == "pending" {
          Text("Submitted").font(.subheadline.bold()).foregroundStyle(Color(.accent))
        }
      }
    }
  }
}

private struct SafetyList<Item: Identifiable, Row: View>: View {
  let title: LocalizedStringKey
  let empty: LocalizedStringKey
  let emptyID: String
  let icon: String
  let list: LatestList<Item>
  let read: () async throws -> [Item]
  @ViewBuilder let row: (Item) -> Row

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        if list.failed {
          Text("Check your connection and try again.").padding(20)
          Button("Retry") { Task { await list.fetch(read) } }
            .buttonStyle(PassageButtonStyle(.secondary)).padding(.horizontal, 20)
        } else if !list.loaded {
          ProgressView().frame(maxWidth: .infinity).padding(20)
        } else if list.rows.isEmpty {
          PeopleHint(icon: icon, title: empty, id: emptyID)
        } else {
          ForEach(list.rows) { item in
            row(item).padding(.vertical, 14)
            Divider()
          }
          .padding(.horizontal, 20)
        }
      }
    }
    .foregroundStyle(Color.passageInk)
    .background(Color.passageCanvas)
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
    .task { await list.fetch(read) }
    .refreshable { await list.fetch(read) }
  }
}
