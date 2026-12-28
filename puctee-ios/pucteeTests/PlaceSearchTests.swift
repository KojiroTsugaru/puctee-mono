import SwiftUI
import MapKit
import Testing
@testable import puctee

@MainActor struct PlaceSearchTests {
  private func match(_ name: String, _ point: Double, detail: String? = nil) -> PlaceMatch {
    .init(location: .init(name: name, latitude: point, longitude: -0.1), detail: detail)
  }

  private func saved(_ name: String, at latitude: Double) -> Plan {
    Plan(id: 1, title: "Art club", startTime: .distantPast, status: .completed,
         location: match(name, latitude).location, createdAt: .distantPast,
         updatedAt: nil, participants: [], penalties: nil)
  }

  @Test(.timeLimit(.minutes(1))) func laterQueryWinsWhenTheFirstSearchIgnoresCancellation() async throws {
    let (started, signal) = AsyncStream<String>.makeStream()
    var events = started.makeAsyncIterator()
    var replies: [String: CheckedContinuation<[PlaceMatch], Never>] = [:]
    let search = PlaceSearch(delay: .zero) { input, _ in
      await withCheckedContinuation { continuation in
        replies[input] = continuation
        signal.yield(input)
      }
    }
    let draft = MeetingPointDraft(location: nil)
    let earlier = try #require(search.search("Ueno", near: draft.searchRegion))
    let first = await events.next()
    #expect(first == "Ueno" && search.state == .loading)
    let newer = try #require(search.search("上野", near: draft.searchRegion))
    let second = await events.next()
    #expect(second == "上野" && earlier.isCancelled)
    draft.name = "Manual"
    draft.move(to: .init(latitude: 7, longitude: -3))
    let manual = draft.value
    let response = match("上野駅", 1, detail: "公園口")
    replies.removeValue(forKey: "上野")?.resume(returning: [response])
    await newer.value
    #expect(search.matches(in: []) == [response])
    replies.removeValue(forKey: "Ueno")?.resume(returning: [match("Late result", 2)])
    await earlier.value
    #expect(search.query == "上野" && search.matches(in: []) == [response])
    #expect(draft.value == manual)
    draft.select(response.location)
    #expect(draft.value == response.location)
    #expect(draft.camera.region.center.latitude == response.location.latitude)
    signal.finish()
  }

  @Test(.timeLimit(.minutes(1))) func clearAndDismissRejectLateResponses() async throws {
    let (started, signal) = AsyncStream<Void>.makeStream()
    var events = started.makeAsyncIterator()
    var reply: CheckedContinuation<[PlaceMatch], Never>?
    let search = PlaceSearch(delay: .zero) { _, _ in
      await withCheckedContinuation { continuation in
        reply = continuation
        signal.yield()
      }
    }
    for explicitlyCleared in [true, false] {
      let pending = try #require(search.search("Ueno", near: MeetingPointDraft.fallback))
      _ = await events.next()
      if explicitlyCleared { search.search("   ", near: MeetingPointDraft.fallback) }
      else { search.clear() }
      #expect(pending.isCancelled && search.state == .idle)
      reply?.resume(returning: [match("Stale", 3)])
      await pending.value
      #expect(search.query.isEmpty && search.matches(in: []).isEmpty && search.state == .idle)
    }
    signal.finish()
  }

  @Test func customNamesRemainFirstWithoutDuplicateOrInvalidDestinations() async throws {
    let custom = saved("Ueno · fountain", at: 1.12345643)
    let second = match("Ueno Station", 3, detail: "Park Exit")
    let lookup = PlaceSearch(delay: .zero) { query, _ in
      #expect(query == "ueno")
      return [match("Ueno", 1.12345641), second, second, match("Broken", .nan), match(" ", 1.1)]
    }
    await lookup.search(" ueno ", near: MeetingPointDraft.fallback)?.value
    let matches = lookup.matches(in: [custom, saved("Library", at: 5)])
    #expect(matches.count == 2 && matches.last == second)
    #expect(matches.first?.location == custom.location && matches.first?.saved == true)
    #expect(matches.first?.location.latitude == custom.location.latitude)
    let view = PlaceSearchResults(search: lookup, visits: [custom], selected: custom.location,
                                  choose: { _ in }, retry: {}, back: {})
    try recordScreen(view.padding(20).frame(maxHeight: .infinity, alignment: .top)
      .background(Color.passageCanvas), named: "search-en", scheme: .light)
  }

  @Test func clearingWhileDebouncingDoesNotContactTheProvider() async throws {
    var calls = 0
    let search = PlaceSearch(delay: .seconds(10)) { _, _ in
      calls += 1
      return []
    }
    let request = try #require(search.search("Park", near: MeetingPointDraft.fallback))
    search.clear()
    await request.value
    #expect(calls == 0 && search.state == .idle)
  }

  @Test func noMatchFailureSavedResultsAndRetry() async throws {
    let previous = saved("上野公園の入口", at: 4)
    var attempts = 0
    let lookup = PlaceSearch(delay: .zero) { query, _ in
      attempts += 1
      if attempts == 1 { throw URLError(.notConnectedToInternet) }
      if query == "上野" { return [match("上野駅", 3, detail: "公園口")] }
      return []
    }
    await lookup.search("上野", near: MeetingPointDraft.fallback)?.value
    #expect(lookup.state == .unavailable && lookup.matches(in: [previous]).first?.saved == true)
    await lookup.search(lookup.input, near: MeetingPointDraft.fallback)?.value
    #expect(attempts == 2 && lookup.matches(in: [previous]).count == 2)
    let view = PlaceSearchResults(search: lookup, visits: [previous], selected: nil, choose: { _ in }, retry: {}, back: {})
    try recordScreen(view.padding(20).frame(maxHeight: .infinity, alignment: .top)
      .background(Color.passageCanvas)
      .environment(\.locale, Locale(identifier: "ja"))
      .environment(\.dynamicTypeSize, .accessibility1), named: "search-ja", scheme: .dark,
      size: CGSize(width: 375, height: 667))
    await lookup.search("Missing", near: MeetingPointDraft.fallback)?.value
    #expect(lookup.state == .loaded([]) && lookup.matches(in: [previous]).isEmpty)
    lookup.clear()
    #expect(lookup.state == .idle && lookup.query.isEmpty)
  }
}
