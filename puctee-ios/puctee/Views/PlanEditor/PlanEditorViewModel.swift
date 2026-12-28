import CoreLocation
import SwiftUI

/// The two HTTP writes share the same validated fields. Creation includes
/// an idempotency key and an edit encodes an absent penalty as explicit null.
struct PlanSubmission {
  let planID: Int?
  let requestID: UUID
  let title: String
  let start: Date
  let location: LocationCreate
  let penalty: PenaltyCreate?

  var create: CreatePlanRequest {
    .init(request_id: requestID, title: title, penalty: penalty, start_time: start, location: location)
  }

  var update: PlanUpdateRequest {
    .init(title: title, status: nil, start_time: ISO8601DateFormatter().string(from: start),
          penalty: penalty, location: location)
  }
}

@MainActor @Observable
final class PlanEditorViewModel {
  let planId: Int?
  private let requestID = UUID()
  var titleText: String { didSet { titleError = nil } }
  var startTime: Date { didSet { dateError = nil } }
  var locationNameText: String { didSet { locationError = nil } }
  var selectedCoordinates: CLLocationCoordinate2D? { didSet { locationError = nil } }
  var penaltyText: String { didSet { penaltyError = nil } }
  private(set) var titleError: LocalizedStringKey?
  private(set) var dateError: LocalizedStringKey?
  private(set) var locationError: LocalizedStringKey?
  private(set) var penaltyError: LocalizedStringKey?
  private(set) var busy = false
  private(set) var saveFailed = false
  private(set) var saved = false

  init(plan: Plan? = nil, now: Date = .now) {
    planId = plan?.id
    titleText = plan?.title ?? ""
    let nextHour = floor(now.timeIntervalSince1970 / 60) * 60 + 3600
    startTime = plan?.startTime ?? Date(timeIntervalSince1970: nextHour)
    locationNameText = plan?.location.name ?? ""
    selectedCoordinates = plan?.location.coordinate
    penaltyText = plan?.penalties?.first?.content ?? ""
  }

  func payload(at now: Date) -> PlanSubmission? {
    let title = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = locationNameText.trimmingCharacters(in: .whitespacesAndNewlines)
    let penalty = penaltyText.trimmingCharacters(in: .whitespacesAndNewlines)
    let start = Date(timeIntervalSince1970: floor(startTime.timeIntervalSince1970))
    titleError = title.isEmpty ? "Enter a plan name." : title.unicodeScalars.count > 200 ? "Use 200 characters or fewer." : nil
    dateError = !start.timeIntervalSince1970.isFinite || start <= now ? "Choose a future date and time." : nil
    penaltyError = penalty.unicodeScalars.count > 500 ? "Use 500 characters or fewer." : nil
    guard !name.isEmpty, let coordinate = selectedCoordinates, CLLocationCoordinate2DIsValid(coordinate) else {
      locationError = "Choose a pin and name the meeting point."
      return nil
    }
    locationError = nil
    guard titleError == nil, dateError == nil, penaltyError == nil else { return nil }
    return PlanSubmission(planID: planId, requestID: requestID, title: title, start: start,
                          location: .init(name: name, latitude: coordinate.latitude, longitude: coordinate.longitude),
                          penalty: penalty.isEmpty ? nil : PenaltyCreate(content: penalty))
  }

  func save(at now: Date = .now, send: (PlanSubmission) async throws -> Plan, created: (Plan) -> Void) async {
    guard !busy, !saved else { return }
    saveFailed = false
    guard let request = payload(at: now) else { return }
    busy = true
    defer { busy = false }
    do {
      let result = try await send(request)
      saved = true
      if planId == nil { created(result) }
    } catch {
      saveFailed = true
    }
  }
}
