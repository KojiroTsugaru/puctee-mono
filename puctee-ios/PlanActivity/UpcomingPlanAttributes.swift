import ActivityKit
import Foundation

struct UpcomingPlanAttributes: ActivityAttributes {
  let occurrence: String
  let planID: Int
  let recipient: Int

  var url: URL? { URL(string: "puctee://upcoming/\(recipient)/\(planID)") }

  struct ContentState: Codable, Hashable {
    enum Phase: String, Codable {
      case upcoming, checkIn, starting, confirmed, ended
    }
    var phase: Phase
    let title: String
    let location: String
    let start: Int
    let milestone: Int
    let arrivalEnabled: Bool

    var date: Date { Date(timeIntervalSince1970: Double(start)) }
    var deadline: Date? {
      switch phase {
      case .upcoming: date
      case .checkIn: date.addingTimeInterval(60)
      default: nil
      }
    }
  }
}
