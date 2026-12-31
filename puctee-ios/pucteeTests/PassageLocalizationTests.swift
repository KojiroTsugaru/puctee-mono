import Foundation
import Testing

struct PassageLocalizationTests {
  // Read both bundles directly. A lookup with English fallback can hide missing translations.
  private func strings(_ name: String, _ language: String) throws -> [String: String] {
    let file = Bundle.main.bundleURL.appending(path: "\(language).lproj/\(name).strings")
    try #require(FileManager.default.fileExists(atPath: file.path), "Missing \(language) \(name) table")
    let data = try Data(contentsOf: file)
    return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
  }

  @Test func locationRequestsExplainEachPurposeInBothLanguages() throws {
    let info = try #require(Bundle.main.infoDictionary)
    let temporary = try #require(info["NSLocationTemporaryUsageDescriptionDictionary"] as? [String: String])
    let en = try strings("InfoPlist", "en")
    let ja = try strings("InfoPlist", "ja")
    for key in ["NSLocationWhenInUseUsageDescription", "NSLocationAlwaysAndWhenInUseUsageDescription", "ArrivalCheckIn"] {
      let fallback = try #require(temporary[key] ?? info[key] as? String)
      let translation = try #require(ja[key])
      #expect(en[key] == fallback)
      #expect(!fallback.isEmpty && !translation.isEmpty)
      #expect(translation != fallback)
    }
    #expect(ja["ArrivalCheckIn"]?.contains("100") == true)
  }

  @Test func localizedAppAndNotificationStringsStayTogether() throws {
    let en = try strings("Localizable", "en")
    let ja = try strings("Localizable", "ja")
    #expect(Set(en.keys) == Set(ja.keys))
    for key in en.keys {
      let value = try #require(ja[key])
      #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    // APNs title-loc-key and loc-key arrive from the API, outside of Swift extraction.
    for key in [
      "Plan updated", "The meeting time changed. Open Puctee for the new time.",
      "The meeting point changed. Open Puctee for directions.", "Open Puctee to see the updated plan.",
      "The host cancelled a plan.", "Open Puctee within one minute of the start to confirm your arrival.",
      "Friend request", "Open Puctee to respond.", "Review proof", "Open Puctee to review a submission.",
      "It's time to check in!", "%@ has started. Open Puctee within 1 minute to confirm your arrival."
    ] {
      #expect(en[key] == key)
      #expect(ja[key] != key)
    }
  }
}
