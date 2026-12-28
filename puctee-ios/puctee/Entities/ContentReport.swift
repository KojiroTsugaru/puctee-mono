import SwiftUI

enum ContentReportType: String, Codable, CaseIterable {
  case penaltyRequest = "penalty_request"
  case plan
  case userProfile = "user_profile"

  var title: LocalizedStringKey {
    switch self {
    case .penaltyRequest: "Report penalty request"
    case .plan: "Report plan"
    case .userProfile: "Report user"
    }
  }
}

enum ContentReportReason: String, Codable, CaseIterable {
  case spam
  case harassment
  case inappropriate
  case hateSpeech = "hate_speech"
  case violence
  case other

  var title: LocalizedStringKey {
    switch self {
    case .spam: "Spam"
    case .harassment: "Harassment"
    case .inappropriate: "Inappropriate content"
    case .hateSpeech: "Hate speech"
    case .violence: "Violence"
    case .other: "Other"
    }
  }
}

struct ContentReportCreate: Encodable {
  let reportedUserId: Int?
  let contentType: ContentReportType
  let contentId: Int?
  let reason: ContentReportReason
  let description: String?

  enum CodingKeys: String, CodingKey {
    case reportedUserId = "reported_user_id"
    case contentType = "content_type"
    case contentId = "content_id"
    case reason, description
  }
}

struct ContentReportResponse: Decodable, Identifiable {
  let id: Int
  let contentType: ContentReportType
  let reason: ContentReportReason
  let status: String
  let createdAt: Date
}
