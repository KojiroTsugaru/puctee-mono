import Observation

/// A refresh may finish after another read, a decision, or a change of
/// account. Only the latest operation may replace a known-good list.
@MainActor @Observable final class LatestList<Element> {
  private(set) var rows: [Element] = []
  private(set) var loaded = false
  private(set) var loading = false
  private(set) var failed = false
  private var revision = 0

  func fetch(_ read: () async throws -> [Element]) async {
    revision += 1
    let ticket = revision
    loading = true
    failed = false
    defer { if revision == ticket { loading = false } }
    do {
      let items = try await read()
      guard ticket == revision, !Task.isCancelled else { return }
      replace(items)
    } catch {
      if ticket == revision && !Task.isCancelled { failed = true }
    }
  }

  func replace(_ items: [Element]) {
    revision += 1
    rows = items
    loaded = true
    loading = false
    failed = false
  }

  func reset() {
    replace([])
    loaded = false
  }
}
