import SwiftUI
import Testing
import UserNotifications
@testable import puctee

@MainActor
struct InboxTests {
  @Test func planAlertRoutesOnlyForTheIntendedAccount() async {
    let manager = NotificationManager()
    let content = UNMutableNotificationContent()
    content.categoryIdentifier = NotificationCategory.planUpdated
    content.userInfo = ["plan_id": 42, "recipient_id": 9]
    #expect(!manager.handleRemote(content, tapped: true))
    #expect(manager.planDestination == nil)
    manager.accountChanged(9)
    #expect(manager.planDestination == 42)
    manager.accountChanged(3)
    #expect(manager.planDestination == nil)
    #expect(!manager.handleRemote(content, tapped: true))
    #expect(manager.planDestination == nil)
    let result = await manager.backgroundUpdate([
      "aps": ["category": NotificationCategory.planUpdated], "plan_id": 42, "recipient_id": 9
    ])
    #expect(result == .noData)
    content.userInfo = ["plan_id": 42, "recipient_id": 3]
    #expect(manager.handleRemote(content, tapped: false))
    #expect(manager.planDestination == nil)
    content.categoryIdentifier = NotificationCategory.planArrival
    #expect(!manager.handleRemote(content, tapped: false))
  }

  @Test func backgroundEditRefreshesWithoutPromptingOrCheckingIn() async throws {
    var reads = 0
    let due = ArrivalReminder(planId: 87, userId: 201, title: "Lunch", startTime: .now - 3)
    let coordinator = ArrivalCheckCoordinator(loadReminders: {
      reads += 1
      return [due]
    }, locate: { _ in
      Issue.record("A background refresh requested location")
      throw CancellationError()
    }, submit: { _, _ in
      Issue.record("A background refresh attempted a check-in")
      throw CancellationError()
    })
    coordinator.accountChanged(201)
    try await coordinator.backgroundSync(recipient: 202)
    #expect(reads == 0)
    try await coordinator.backgroundSync(recipient: 201)
    #expect(reads == 1)
    #expect(!coordinator.presenting && coordinator.available.isEmpty)
  }

  @Test func onlyCurrentDevicePendingRequestsConfirmArrivalTimes() throws {
    let time = Date(timeIntervalSince1970: 2_000_000_000)
    let mine = ArrivalReminder(planId: 82, userId: 7, title: "Lunch", startTime: time)
    let other = ArrivalReminder(planId: 83, userId: 8, title: "Other", startTime: time)
    let stale = UNNotificationRequest(identifier: "wrong", content: try other.request().content, trigger: nil)
    let requests = try [mine.request(), other.request(), stale]
    #expect(ArrivalNotificationScheduler.confirmedStarts(requests, owner: 7) == ["82": 2_000_000_000])
    #expect(ArrivalNotificationScheduler.confirmedStarts([stale], owner: 8).isEmpty)
    #expect(ArrivalNotificationScheduler.confirmedStarts([], owner: 7).isEmpty)
  }

  private func eventually(_ matches: () -> Bool) async throws {
    for _ in 0..<150 where !matches() { try await Task.sleep(for: .milliseconds(10)) }
    try #require(matches())
  }

  @Test func explicitTapAfterSkippingOffersConsentAgainWithoutSubmitting() async throws {
    let active = ArrivalReminder(planId: 91, userId: 201, title: "Lunch", startTime: .now - 2)
    let other = ArrivalReminder(planId: 92, userId: 202, title: "Tea", startTime: .now - 1)
    var reads = 0, locations = 0, posts = 0
    let coordinator = ArrivalCheckCoordinator(loadReminders: {
      reads += 1
      return [active, other]
    }, locate: { _ in
      locations += 1
      throw CancellationError()
    }, submit: { _, _ in
      posts += 1
      throw CancellationError()
    }, modal: ModalCoordinator(deepLink: DeepLinkHandler()))
    defer { coordinator.accountChanged(nil) }
    coordinator.accountChanged(201)
    coordinator.sceneChanged(.active)
    try await eventually { coordinator.prompts == [active] }
    coordinator.respond(to: active, confirm: false)
    coordinator.tapped(other)
    coordinator.refresh()
    try await eventually { reads == 2 }
    #expect(coordinator.prompts.isEmpty)
    #expect(coordinator.available == [active])
    coordinator.tapped(active)
    try await eventually { reads == 3 }
    #expect(coordinator.prompts.isEmpty)
    coordinator.reopen(other)
    coordinator.reopen(active)
    coordinator.reopen(active)
    try await eventually { coordinator.prompts == [active] }
    #expect(reads == 4)
    coordinator.respond(to: active, confirm: false)
    coordinator.accountChanged(nil)
    #expect(coordinator.available.isEmpty)
    #expect(locations == 0 && posts == 0)
  }
}

extension InboxTests {
  private func person(_ id: Int) -> User {
    User(id: id, email: "", displayName: "Peer \(id)", username: "peer_\(id)")
  }

  @Test func earlierReadCannotReplaceNewerOrDismissedRows() async throws {
    let list = LatestList<User>()
    var resume: CheckedContinuation<[User], Never>?
    let delayed = Task { await list.fetch { await withCheckedContinuation { resume = $0 } } }
    try await eventually { resume != nil }
    #expect(list.loading && !list.loaded)
    await list.fetch { [person(2)] }
    resume?.resume(returning: [person(1)])
    await delayed.value
    #expect(list.rows == [person(2)] && list.loaded && !list.loading)
    await list.fetch { throw URLError(.notConnectedToInternet) }
    #expect(list.failed && list.rows == [person(2)])
    await list.fetch { [] }
    #expect(!list.failed && list.loaded && list.rows.isEmpty)

    resume = nil
    let search = Task { await list.fetch { await withCheckedContinuation { resume = $0 } } }
    try await eventually { resume != nil }
    search.cancel()
    list.reset()
    resume?.resume(returning: [person(9)])
    await search.value
    #expect(list.rows.isEmpty && !list.loaded && !list.failed && !list.loading)
  }

  @Test func friendSearchDoesNotTurnPunctuationIntoAnotherQuery() throws {
    let text = "A&B + #ち?="
    let url = try UserService.searchURL(query: text)
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    #expect(components.queryItems == [URLQueryItem(name: "query", value: text)])
    #expect(components.percentEncodedQuery?.contains("+") == false)
  }

  @Test func clearedSessionAndOutOfOrderReadsCannotResurrectARequest() async throws {
    let friends = FriendManager()
    let sender = person(9)
    let invite = FriendInvite(id: 4, senderId: sender.id, receiverId: 7, status: "pending", createdAt: nil, sender: sender)
    friends.received.replace([invite])
    #expect(friends.incoming(from: sender) == invite)
    var resume: CheckedContinuation<[FriendInvite], Never>?
    let refresh = Task { await friends.received.fetch { await withCheckedContinuation { resume = $0 } } }
    try await eventually { resume != nil }
    friends.invalidate()
    resume?.resume(returning: [invite])
    await refresh.value
    #expect(friends.received.rows.isEmpty && friends.incoming(from: sender) == nil)
    #expect(friends.contacts.rows.isEmpty && friends.sent.rows.isEmpty)
  }
}

extension InboxTests {
  @Test func messagesAndUnreadCountsBelongOnlyToTheirSession() async throws {
    let message = InboxMessage(id: 70, userId: 3, title: "Mail", content: "Body", isRead: false)
    var resume: CheckedContinuation<Data, Never>?
    var delay = false
    var changes: [String] = []
    let messages = InboxMessages { path, method in
      if path == "/unread-count" {
        return Data(#"{"unread_count":1}"#.utf8)
      }
      if method == "GET" {
        if delay { return await withCheckedContinuation { resume = $0 } }
        return Data(#"[{"id":70,"user_id":3,"title":"Mail","content":"Body","is_read":false}]"#.utf8)
      }
      changes.append(method + " " + path)
      return Data()
    }
    messages.changeAccount(3)
    await messages.refresh()
    #expect(messages.list.rows == [message] && messages.unread == 1)
    await messages.apply(.read(71))
    #expect(changes.isEmpty)
    delay = true
    let pending = Task { await messages.refresh() }
    try await eventually { resume != nil }
    messages.changeAccount(4)
    resume?.resume(returning: Data(#"[{"id":70,"user_id":3,"title":"Mail","content":"Body","is_read":false}]"#.utf8))
    await pending.value
    #expect(messages.list.rows.isEmpty && messages.unread == 0)
    #expect(!messages.list.failed && !messages.list.loaded && !messages.list.loading)
    await messages.apply(.delete(70))
    #expect(changes.isEmpty)
    delay = false
    await messages.refresh()
    #expect(messages.list.failed && messages.list.rows.isEmpty)
    messages.changeAccount(nil)
    #expect(messages.unread == 0 && !messages.list.failed)
  }

  @Test func duplicateActionsAndOtherAccountsAreExcludedFromInbox() {
    let now = Date()
    let invitation = PreviewDetails(id: 21, title: "Gallery", host: "Alex", startTime: now + 600,
                                    place: "Museum", penalty: nil)
    let reminder = ArrivalReminder(planId: 42, userId: 7, title: "Tea", startTime: now - 30)
    let expired = ArrivalReminder(planId: 43, userId: 7, title: "Past", startTime: now - 61)
    let foreign = ArrivalReminder(planId: 44, userId: 8, title: "Other", startTime: now - 1)
    func plan(_ id: Int, _ member: Int, _ status: Plan.Status, _ reviews: [Int]) -> Plan {
      Plan(id: id, title: "Plan \(id)", startTime: now - 900, status: status,
           location: Location(name: "Gate", latitude: 0, longitude: 0), createdAt: now - 1800,
           updatedAt: nil, participants: [person(member)], penalties: nil, pendingReviewIds: reviews)
    }
    let plans = [plan(6, 8, .completed, [31]), plan(5, 7, .cancelled, [21]),
                 plan(4, 7, .ongoing, [15]), plan(3, 7, .completed, [12, 12, 13, 0])]
    let actions = InboxActions(viewer: 7, plans: plans, arrivals: [expired, foreign, reminder, reminder],
                               previews: [invitation, invitation], now: now)
    #expect(actions.arrivals == [reminder] && actions.previews == [invitation])
    #expect(actions.reviews.map(\.id).sorted() == [12, 13, 15] && actions.count == 5)
    let signedOut = InboxActions(viewer: nil, plans: plans, arrivals: [reminder], previews: [invitation], now: now)
    #expect(signedOut.count == 0)
  }

  @Test func inboxAndPushOpenOneSharedReviewAndIgnoreInvalidIDs() {
    let links = DeepLinkHandler()
    let modal = ModalCoordinator(deepLink: links)
    let notifications = NotificationManager(links: links)
    notifications.accountChanged(7)
    let content = UNMutableNotificationContent()
    content.categoryIdentifier = NotificationCategory.penaltyApprovalRequest
    for payload in [["request_id": 8], ["request_id": -1, "recipient_id": 7], ["request_id": 8, "recipient_id": 5]] {
      content.userInfo = payload
      #expect(!notifications.handleRemote(content, tapped: true))
      #expect(modal.current == nil)
    }
    notifications.openReview(8, recipient: 7, tapped: true)
    content.userInfo = ["request_id": 8, "recipient_id": 7]
    #expect(notifications.handleRemote(content, tapped: true))
    #expect(modal.current == .penaltyApprovalRequest(requestId: 8))
    modal.dismissCurrent()
    #expect(modal.current == nil && links.pendingPenaltyRequestId == nil)
    notifications.accountChanged(5)
    #expect(!notifications.handleRemote(content, tapped: true) && modal.current == nil)
  }
}

extension InboxTests {
  @Test func pagingUnreadsAndActionsSurviveARefreshFailure() async throws {
    var rows = (1...51).map { id -> [String: Any] in
      ["id": id, "user_id": 7, "title": "News", "content": "Message \(id)", "is_read": false]
    }
    var fail = false
    var requests: [String] = []
    let messages = InboxMessages { path, method in
      if fail { throw URLError(.timedOut) }
      requests.append(method + " " + path)
      if path == "/unread-count" {
        return try JSONEncoder().encode(["unread_count": rows.filter { $0["is_read"] as? Bool == false }.count])
      }
      if method == "GET" {
        let offset = path.hasPrefix("?skip=50&") ? 50 : 0
        return try JSONSerialization.data(withJSONObject: Array(rows.dropFirst(offset).prefix(50)))
      }
      if path == "/read-all" { for index in rows.indices { rows[index]["is_read"] = true } }
      if path == "/51/read" { rows[50]["is_read"] = true }
      if path == "/1" && method == "DELETE" { rows.removeFirst() }
      return Data()
    }
    messages.changeAccount(7)
    await messages.refresh()
    #expect(messages.list.rows.count == 51 && messages.unread == 51)
    await messages.apply(.read(51))
    await messages.apply(.read(51))
    #expect(messages.unread == 50 && requests.filter { $0 == "PUT /51/read" }.count == 1)
    fail = true
    await messages.refresh()
    #expect(messages.unread == 50 && messages.list.failed && messages.list.rows.count == 51)
    fail = false
    await messages.apply(.delete(1))
    #expect(messages.unread == 49 && messages.list.rows.count == 50 && !messages.list.failed)
    await messages.apply(.readAll)
    #expect(messages.unread == 0 && messages.list.rows.allSatisfy(\.isRead))
  }

  @Test func declinedArrivalDisappearsAtItsDeadlineWithoutSubmitting() async throws {
    let item = ArrivalReminder(planId: 17, userId: 7, title: "Walk", startTime: Date() - 59.2)
    var snapshot = [item]
    let coordinator = ArrivalCheckCoordinator(loadReminders: { snapshot }, locate: { _ in
      Issue.record("Opening the inbox should not request GPS")
      throw CancellationError()
    }, submit: { _, _ in
      Issue.record("Expired prompt submitted")
      throw CancellationError()
    }, modal: ModalCoordinator(deepLink: DeepLinkHandler()))
    coordinator.accountChanged(7)
    coordinator.sceneChanged(.active)
    defer { coordinator.accountChanged(nil) }
    try await eventually { coordinator.available == [item] }
    coordinator.respond(to: item, confirm: false)
    try await eventually { coordinator.available.isEmpty }
    snapshot = []
    coordinator.reopen(item)
    #expect(!coordinator.presenting)
  }
}

extension InboxTests {
  @Test func coldFriendTapAndForegroundRefreshReadOneAuthorizedList() async throws {
    let invite = FriendInvite(id: 2, senderId: 6, receiverId: 7, status: "pending", createdAt: nil, sender: person(6))
    var reads = 0
    let friends = FriendManager {
      reads += 1
      try await Task.sleep(for: .milliseconds(45))
      return [invite]
    }
    let notifications = NotificationManager(links: DeepLinkHandler())
    var presentations = 0
    let observation = notifications.$showInbox.sink { if $0 { presentations += 1 } }
    defer { observation.cancel() }
    let content = UNMutableNotificationContent()
    content.categoryIdentifier = NotificationCategory.friendInvite
    content.userInfo = ["recipient_id": 7, "invite_id": 2]
    #expect(!notifications.handleRemote(content, tapped: true))
    notifications.accountChanged(7, friends: friends)
    #expect(notifications.handleRemote(content, tapped: true))
    await friends.fetchReceivedInvites()
    try await eventually { notifications.showInbox }
    #expect(reads == 1 && friends.received.rows == [invite])
    notifications.showInbox = false
    content.userInfo = ["recipient_id": 7, "invite_id": 9]
    #expect(notifications.handleRemote(content, tapped: true))
    try await eventually { reads == 2 && !friends.received.loading }
    #expect(!notifications.showInbox)
    #expect(presentations == 1)
    // A subsequent, explicit tap on the still-active request can reopen it.
    content.userInfo = ["recipient_id": 7, "invite_id": 2]
    #expect(notifications.handleRemote(content, tapped: true))
    try await eventually { notifications.showInbox && reads == 3 }
    #expect(presentations == 2)
    friends.invalidate()
    notifications.accountChanged(6, friends: FriendManager())
    #expect(!notifications.handleRemote(content, tapped: true))
    #expect(!notifications.showInbox && friends.received.rows.isEmpty)
  }
}

extension InboxTests {
  @Test func closingAPushWithoutDecidingRefreshesReviewCountsOffTheInbox() async {
    let account = AccountManager()
    let viewer = person(7)
    account.currentUser = viewer
    var saved = Plan(id: 1, title: "Walk", startTime: .now - 180, status: .completed,
                     location: Location(name: "North gate", latitude: 0, longitude: 0),
                     createdAt: .now - 600, updatedAt: nil, participants: [viewer],
                     penalties: nil, pendingReviewIds: [12])
    var reads = 0
    let plans = PlanManager(accountManager: account) { _ in
      reads += 1
      return [saved]
    }
    func count() -> Int {
      InboxActions(viewer: viewer.id, plans: plans.myPlans, arrivals: [], previews: [], now: .now).count
    }
    await plans.fetchPlans()
    #expect(count() == 1)
    let links = DeepLinkHandler()
    let modal = ModalCoordinator(deepLink: links)
    let notifications = NotificationManager(links: links)
    notifications.accountChanged(viewer.id)
    notifications.openReview(12, recipient: viewer.id, tapped: true)
    #expect(modal.current == .penaltyApprovalRequest(requestId: 12))
    saved.pendingReviewIds = [] // Another reviewer completed it.
    await modal.dismissReview(13, plans: plans)
    #expect(reads == 1 && modal.current != nil)
    await modal.dismissReview(12, plans: plans)
    await modal.dismissReview(12, plans: plans)
    #expect(modal.current == nil && reads == 2 && count() == 0)
  }
}

@MainActor
struct PlanActivityTests {
  @Test func activityRoutesAfterSessionRestore() throws {
    let manager = NotificationManager()
    let attributes = UpcomingPlanAttributes(occurrence: "example", planID: 42, recipient: 9)
    let url = try #require(attributes.url)
    #expect(manager.openActivity(url))
    #expect(manager.planDestination == nil)
    manager.accountChanged(9)
    #expect(manager.planDestination == 42)
    manager.accountChanged(3)
    #expect(manager.openActivity(url))
    #expect(manager.planDestination == nil)
    #expect(!manager.openActivity(URL(string: "puctee://upcoming/3/0")!))
    #expect(!manager.openActivity(URL(string: "puctee://invite/3/42")!))
  }

  @Test func payloadUsesOriginalStartForBothCountdowns() throws {
    let json = #"{"phase":"upcoming","milestone":900,"title":"Lunch","location":"Cafe","start":1800000000,"arrivalEnabled":true}"#
    var state = try JSONDecoder().decode(UpcomingPlanAttributes.ContentState.self, from: Data(json.utf8))
    #expect(state.deadline == Date(timeIntervalSince1970: 1800000000))
    state.phase = .checkIn
    #expect(state.deadline == Date(timeIntervalSince1970: 1800000060))
    state.phase = .confirmed
    #expect(state.deadline == nil)
    state.phase = .starting
    #expect(state.deadline == nil)
  }
}
