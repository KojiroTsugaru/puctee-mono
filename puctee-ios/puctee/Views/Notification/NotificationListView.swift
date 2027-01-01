import SwiftUI

struct NotificationListView: View {
  @Environment(\.accountManager) private var account
  @Environment(\.friendManager) private var friends
  @Environment(\.planManager) private var plans
  @AppStorage(PlanActivityCoordinator.preference) private var upcomingActivities = true
  private let notifications = NotificationManager.shared
  private var inbox = InboxSummary()

  var body: some View {
    let actions = inbox.actions
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        Toggle("Upcoming plan Live Activities", isOn: $upcomingActivities)
          .padding(.horizontal, 20).padding(.vertical, 12)
          .onChange(of: upcomingActivities) { _, _ in PlanActivityCoordinator.shared.refresh() }
        requests
        NotificationFriendSection()
        if plans.loadFailed {
          Button("Retry loading plans") { Task { await plans.fetchPlans() } }
            .buttonStyle(PassageButtonStyle(.secondary))
            .accessibilityIdentifier("inbox.retryPlans")
            .padding(20)
        } else if !plans.hasSnapshot {
          ProgressView("Loading plans…").padding(20)
        }
        if actions.count > 0 {
          meetups(actions)
        } else if friends.received.loaded && !friends.received.failed && friends.received.rows.isEmpty &&
                    plans.hasSnapshot && !plans.loadFailed {
          Text("No pending actions").foregroundStyle(Color.passageSecondary)
            .frame(maxWidth: .infinity).padding(.vertical, 36)
            .accessibilityIdentifier("inbox.empty")
        }
        InboxMessageSection(messages: notifications.messages)
      }
      .padding(.vertical, 12)
    }
    .background(Color.passageCanvas)
    .foregroundStyle(Color.passageInk)
    .navigationTitle("Notifications")
    .navigationBarTitleDisplayMode(.inline)
    .task { await refresh() }
    .refreshable { await refresh() }
  }

  private func refresh() async {
    async let invites: Void = friends.fetchReceivedInvites()
    async let schedule: Void = plans.fetchPlans()
    async let messages: Void = notifications.messages.refresh()
    _ = await (invites, schedule, messages)
  }

  private var requests: some View {
    NavigationLink {
      ScrollView { NotificationFriendSection(showAll: true) }
        .background(Color.passageCanvas)
        .foregroundStyle(Color.passageInk)
        .navigationTitle("Friend requests")
        .navigationBarTitleDisplayMode(.inline)
        .task { await friends.fetchReceivedInvites() }
        .refreshable { await friends.fetchReceivedInvites() }
    } label: {
      PassageListRow(label: "Friend requests", icon: "person.2",
                     value: friends.received.loaded ? Text(verbatim: String(friends.received.rows.count)) : nil)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("inbox.requests")
  }

  private func meetups(_ actions: InboxActions) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Meetups").font(.headline).accessibilityAddTraits(.isHeader)
        .padding(.horizontal, 20).padding(.top, 8)
      ForEach(actions.arrivals, id: \.planId) { reminder in
        Button { ArrivalCheckCoordinator.shared.reopen(reminder) } label: {
          PassageListRow(label: "Check in for \(reminder.title)", icon: "clock",
                         value: Text(reminder.startTime, style: .time), chevron: false)
        }
        .accessibilityIdentifier("inbox.arrival.\(reminder.planId)")
      }
      ForEach(actions.previews) { preview in
        Button { Invitation.shared.reopen(id: preview.id) } label: {
          PassageListRow(label: "Invitation to \(preview.title)", icon: "calendar")
        }
        .accessibilityIdentifier("inbox.invitation.\(preview.id)")
      }
      ForEach(actions.reviews) { request in
        Button {
          if let viewer = account.currentUser?.id {
            notifications.openReview(request.id, recipient: viewer, tapped: true)
          }
        } label: {
          PassageListRow(label: "Review proof for \(request.title)", icon: "checkmark.circle")
        }
        .accessibilityIdentifier("inbox.review.\(request.id)")
      }
    }
    .buttonStyle(.plain)
  }
}

private struct InboxMessageSection: View {
  let messages: InboxMessages
  @State private var delete: InboxMessage?
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if messages.list.failed || messages.countFailed {
        Button("Reload messages") { Task { await messages.refresh() } }
          .buttonStyle(PassageButtonStyle(.secondary))
          .accessibilityIdentifier("inbox.retryMessages")
      } else if !messages.list.loaded && messages.list.loading {
        ProgressView("Loading messages…")
      }
      if messages.changeFailed {
        Text("Couldn’t confirm the change. Check your messages and try again.")
          .foregroundStyle(Color.passageSecondary)
      }
      if !messages.list.rows.isEmpty {
        Text("Messages").font(.headline).accessibilityAddTraits(.isHeader)
        if messages.unread > 1 {
          Button("Mark all as read") { Task { await messages.apply(.readAll) } }
            .buttonStyle(PassageButtonStyle(.secondary))
            .disabled(messages.changing)
            .accessibilityIdentifier("inbox.readAll")
        }
        ForEach(messages.list.rows) { message in
          messageRow(message)
          Divider()
        }
      }
    }
    .padding(20)
    .confirmationDialog("Delete message?", isPresented: Binding(
      get: { delete != nil }, set: { if !$0 { delete = nil } }
    ), titleVisibility: .visible, presenting: delete) { selected in
      Button("Delete", role: .destructive) { Task { await messages.apply(.delete(selected.id)) } }
        .accessibilityIdentifier("inbox.confirmDelete")
      Button("Cancel", role: .cancel) {}
    }
  }

  private func messageRow(_ message: InboxMessage) -> some View {
    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                              : AnyLayout(HStackLayout(spacing: 12))
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        if !message.isRead {
          Circle().fill(Color(.accent)).frame(width: 9, height: 9).accessibilityLabel("Unread")
        }
        Text(message.title).font(.headline)
      }
      Text(message.content).foregroundStyle(Color.passageSecondary)
      layout {
        if !message.isRead {
          Button { Task { await messages.apply(.read(message.id)) } } label: {
            Text("Mark as read").frame(minHeight: 48).contentShape(Rectangle())
          }
          .accessibilityIdentifier("inbox.read.\(message.id)")
        }
        Button(role: .destructive) { delete = message } label: {
          Label("Delete message", systemImage: "trash")
            .labelStyle(.iconOnly).frame(width: 44, height: 44)
        }
        .accessibilityIdentifier("inbox.delete.\(message.id)")
      }
      .disabled(messages.changing)
    }
    .padding(.top, 8)
  }
}
