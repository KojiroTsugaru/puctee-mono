import MapKit
import Observation

struct PlaceMatch: Identifiable, Equatable {
  let location: Location
  let detail: String?
  var saved = false
  var id: String { location.pinKey }
}

@MainActor @Observable
final class PlaceSearch {
  typealias Lookup = @MainActor (String, MKCoordinateRegion) async throws -> [PlaceMatch]
  enum State: Equatable {
    case idle, loading, loaded([PlaceMatch]), unavailable
  }

  private let lookup: Lookup
  private let delay: Duration
  @ObservationIgnored private var operation: Task<Void, Never>?
  private(set) var input = ""
  private(set) var state: State = .idle
  var query: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }

  init(delay: Duration = .milliseconds(300), lookup: @escaping Lookup = PlaceSearch.mapKit) {
    self.lookup = lookup
    self.delay = delay
  }

  deinit { operation?.cancel() }

  func clear() {
    operation?.cancel()
    operation = nil
    input = ""
    state = .idle
  }

  /// Discard even a successful response if the query was superseded while
  /// the search provider was finishing. Results never move the map on arrival.
  @discardableResult
  func search(_ input: String, near region: MKCoordinateRegion) -> Task<Void, Never>? {
    clear()
    self.input = input
    let text = query
    guard !text.isEmpty else { return nil }
    state = .loading
    let task = Task { @MainActor [weak self, delay, lookup] in
      do {
        try await Task.sleep(for: delay)
        try Task.checkCancellation()
        let results = try await lookup(text, region)
        try Task.checkCancellation()
        self?.state = .loaded(results)
      } catch {
        if !Task.isCancelled { self?.state = .unavailable }
      }
    }
    operation = task
    return task
  }

  func matches(in visits: [Plan]) -> [PlaceMatch] {
    guard !query.isEmpty else { return [] }
    let saved = visits.filter {
      $0.location.name.range(of: query, options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive]) != nil
    }.map { PlaceMatch(location: $0.location, detail: $0.title, saved: true) }
    let remote: [PlaceMatch]
    if case let .loaded(results) = state { remote = results }
    else { remote = [] }
    // Preserve a matching custom name when a search service returns the same pin.
    var seen = Set<String>()
    return (saved + remote).filter { $0.location.isUsable && seen.insert($0.id).inserted }
  }

  private static func mapKit(_ query: String, near region: MKCoordinateRegion) async throws -> [PlaceMatch] {
    // The isolated simulator harness must never transmit typed test data.
    if Env.localJourney { throw URLError(.notConnectedToInternet) }
    let request = MKLocalSearch.Request()
    request.naturalLanguageQuery = query
    request.region = region
    request.resultTypes = [.address, .pointOfInterest]
    let search = MKLocalSearch(request: request)
    do {
      let response = try await withTaskCancellationHandler {
        try Task.checkCancellation()
        return try await search.start()
      } onCancel: {
        Task { @MainActor in search.cancel() }
      }
      return response.mapItems.compactMap { item in
        guard let name = item.name, !item.isCurrentLocation else { return nil }
        let coordinate: CLLocationCoordinate2D
        let address: String?
        if #available(iOS 26.0, *) {
          coordinate = item.location.coordinate
          address = item.address?.shortAddress
        } else {
          coordinate = item.placemark.coordinate
          address = item.placemark.title
        }
        return PlaceMatch(location: .init(name: name, latitude: coordinate.latitude, longitude: coordinate.longitude),
                          detail: address == name ? nil : address)
      }
    } catch let error as MKError where error.code == .placemarkNotFound {
      return []
    }
  }
}
