import Foundation
import Testing
@testable import puctee

struct LiveMapTests {
  @Test func filtersAndExpiresSnapshots() throws {
    let json = #"[{"plan_id":1,"user_id":2,"display_name":"Test","latitude":1,"longitude":2,"expires_at":105.5}]"#
    let rows = try JSONDecoder().decode([LocationShare].self, from: Data(json.utf8))
    let now = Date(timeIntervalSince1970: 100)
    #expect(LocationShareWSManager.markers(rows, plan: 1, viewer: 3, now: now)[2] != nil)
    #expect(LocationShareWSManager.markers(rows, plan: 2, viewer: 3, now: now).isEmpty)
    #expect(LocationShareWSManager.markers(rows, plan: 1, viewer: 2, now: now).isEmpty)
    #expect(LocationShareWSManager.markers(rows, plan: 1, viewer: 3, now: now.addingTimeInterval(6)).isEmpty)
  }
}
