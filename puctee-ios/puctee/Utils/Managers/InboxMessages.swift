import Foundation
import Observation

struct InboxMessage: Identifiable, Decodable, Equatable {
  let id: Int
  let userId: Int
  let title: String
  let content: String
  var isRead: Bool
}

/// Stored account messages are independent of actionable friend and meetup
/// requests. The home screen only needs the unread count.
@MainActor @Observable final class InboxMessages {
  enum Change { case read(Int), readAll, delete(Int) }
  private struct Count: Decodable { let unreadCount: Int }
  private let request: (String, String) async throws -> Data
  private var owner: Int?
  private var countRevision = 0
  private var session = UUID()
  private let pageSize = 50
  let list = LatestList<InboxMessage>()
  private(set) var unread = 0
  private(set) var countFailed = false
  private(set) var changing = false
  private(set) var changeFailed = false

  init(request: @escaping (String, String) async throws -> Data = { path, method in
    guard let url = URL(string: Env.API.baseURL + "notifications/notifications" + path) else { throw AuthError.badURL }
    return try await APIClient.shared.request(url: url, method: method).0
  }) {
    self.request = request
  }

  func changeAccount(_ id: Int?) {
    guard owner != id else { return }
    owner = id
    session = UUID()
    countRevision += 1
    unread = 0
    countFailed = false
    changing = false
    changeFailed = false
    list.reset()
  }

  func fetchUnread() async {
    guard owner != nil else { return }
    countRevision += 1
    let revision = countRevision
    do {
      let data = try await request("/unread-count", "GET")
      let total = try SnakeCaseJSONDecoder().decode(Count.self, from: data)
      guard revision == countRevision, !Task.isCancelled else { return }
      unread = max(0, total.unreadCount)
      countFailed = false
    } catch {
      if revision == countRevision && !Task.isCancelled { countFailed = true }
    }
  }

  func refresh() async {
    guard let owner else { return }
    let started = session
    async let count: Void = fetchUnread()
    await list.fetch {
      var result: [InboxMessage] = []
      var ids = Set<Int>()
      var offset = 0
      while true {
        guard started == session else { throw CancellationError() }
        try Task.checkCancellation()
        let data = try await request("?skip=\(offset)&limit=\(pageSize)", "GET")
        let page = try SnakeCaseJSONDecoder().decode([InboxMessage].self, from: data)
        guard page.allSatisfy({ $0.userId == owner }) else { throw AuthError.invalidResponse }
        let added = page.filter { ids.insert($0.id).inserted }
        result.append(contentsOf: added)
        if page.count < pageSize || added.isEmpty { return result }
        offset += page.count
      }
    }
    await count
  }

  func apply(_ change: Change) async {
    guard owner != nil, !changing else { return }
    let started = session
    var rows = list.rows
    let path: String
    var method = "PUT"
    switch change {
    case .read(let id):
      guard let index = rows.firstIndex(where: { $0.id == id && !$0.isRead }) else { return }
      rows[index].isRead = true
      path = "/\(id)/read"
    case .readAll:
      guard unread > 0 else { return }
      for index in rows.indices { rows[index].isRead = true }
      path = "/read-all"
    case .delete(let id):
      guard rows.contains(where: { $0.id == id }) else { return }
      rows.removeAll { $0.id == id }
      path = "/\(id)"
      method = "DELETE"
    }

    changing = true
    changeFailed = false
    defer { if started == session { changing = false } }
    do {
      _ = try await request(path, method)
      guard started == session else { return }
      countRevision += 1
      list.replace(rows)
      unread = rows.filter { !$0.isRead }.count
    } catch {
      guard started == session else { return }
      changeFailed = true
    }
    await refresh()
  }
}
