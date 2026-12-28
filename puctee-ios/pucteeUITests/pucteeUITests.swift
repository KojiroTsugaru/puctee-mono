//
//  pucteeUITests.swift
//  pucteeUITests
//
//  Created by kj on 5/8/25.
//

import XCTest

final class pucteeUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func startSignedOut(_ action: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        let button = app.buttons[action]
        XCTAssertTrue(button.waitForExistence(timeout: 12), "Use a signed-out simulator")
        let deny = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .alerts.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Don'")).firstMatch
        if deny.waitForExistence(timeout: 2) { deny.tap() }
        button.tap()
        return app
    }

    @MainActor
    func testSignupRequiresName() {
        let app = startSignedOut("Get Started")
        let name = app.textFields["Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        let next = app.buttons["Next"]
        XCTAssertFalse(next.isEnabled)
        name.tap()
        name.typeText("Alex")
        XCTAssertTrue(next.isEnabled)
        next.tap()
        XCTAssertTrue(app.textFields["Enter your username"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testLoginStartsDisabled() {
        let app = startSignedOut("Login")
        XCTAssertTrue(app.textFields["Enter your email address"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.secureTextFields["Password"].exists)
        XCTAssertFalse(app.buttons["Login"].isEnabled)
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}

final class SignedInJourneys: XCTestCase {
    private let base = URL(string: "http://127.0.0.1:18765")!

    private func get(_ path: String, as actor: String? = nil) async throws -> Any {
        var request = URLRequest(url: base.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(actor, forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONSerialization.jsonObject(with: data)
    }

    // A freshly booted simulator can take a few seconds to reach host loopback.
    // Retry only the read-only readiness probe, never a journey action.
    private func waitForServer() async throws {
        let url = base.appendingPathComponent("ready")
        for attempt in 1...3 {
            do {
                let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
                let (_, response) = try await URLSession.shared.data(for: request)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                return
            } catch let error as URLError where [.cannotConnectToHost, .timedOut, .networkConnectionLost].contains(error.code) {
                if attempt == 3 { throw error }
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    // An async XCTest can resume after a failed assertion during the next test.
    // Throw at UI transitions so a missing screen always unwinds this journey.
    @MainActor
    private func requireVisible(_ element: XCUIElement, timeout: TimeInterval = 15,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        _ = try XCTUnwrap(element.waitForExistence(timeout: timeout) ? element : nil,
                          "Expected \(element) to appear", file: file, line: line)
    }

    @MainActor
    func testPreviewJoinAndRestore() async throws {
        try await waitForServer()
        let response = try await get("fixture")
        let fixture = try XCTUnwrap(response as? [String: String])
        let app = XCUIApplication()
        app.launchArguments = ["-localJourney", "-freshJourney"]
        app.launch()
        defer { app.terminate() }
        let login = app.buttons["Login"]
        try requireVisible(login)
        login.tap()
        let email = app.textFields["Enter your email address"]
        try requireVisible(email)
        email.tap()
        email.typeText(fixture["email"]!)
        let password = app.secureTextFields["Password"]
        password.tap()
        password.typeText(fixture["password"]!)
        login.tap()
        let entry = app.buttons["plans.enterCode"]
        try requireVisible(entry, timeout: 45)
        for decision in ["Decline", "Accept"] {
            var invite = URLRequest(url: base.appendingPathComponent("api/friends/friend-invites"))
            invite.httpMethod = "POST"
            invite.setValue(fixture["host"], forHTTPHeaderField: "Authorization")
            invite.setValue("application/json", forHTTPHeaderField: "Content-Type")
            invite.httpBody = try JSONEncoder().encode(["receiver_id": Int(fixture["guestId"]!)!])
            let (_, sent) = try await URLSession.shared.data(for: invite)
            XCTAssertEqual((sent as? HTTPURLResponse)?.statusCode, 200)
            app.buttons["home.requests"].tap()
            let action = app.buttons[decision]
            try requireVisible(action)
            action.tap()
            XCTAssertTrue(action.waitForNonExistence(timeout: 6))
            app.navigationBars.buttons.firstMatch.tap()
        }
        for actor in ["host", "guest"] {
            let friends = try await get("api/friends/list", as: fixture[actor])
            XCTAssertEqual((friends as? [Any])?.count, 1)
        }
        for attempt in 0...1 {
            entry.tap()
            let code = app.textFields["plan.code"]
            try requireVisible(code)
            code.tap()
            code.typeText(fixture["code"]!)
            app.buttons["Preview plan"].tap()
            let join = app.buttons["plan.join"]
            try requireVisible(join)
            let pending = try await get("api/plans/arrival-reminders", as: fixture["guest"])
            XCTAssertEqual((pending as? [Any])?.count, 0)
            if attempt == 0 {
                app.buttons["Cancel"].tap()
            } else {
                join.tap()
                XCTAssertTrue(join.waitForNonExistence(timeout: 8))
            }
        }
        app.terminate()
        app.launchArguments = ["-localJourney"]
        let clock = base.appendingPathComponent("fixture").appendingPathComponent(fixture["id"]!)
        var schedule = URLRequest(url: clock.appendingPathComponent("schedule"))
        schedule.httpMethod = "POST"
        let (_, scheduled) = try await URLSession.shared.data(for: schedule)
        XCTAssertEqual((scheduled as? HTTPURLResponse)?.statusCode, 200)
        app.launch()
        try requireVisible(entry)
        try requireVisible(app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", fixture["title"]!)).firstMatch)
        for actor in ["host", "guest"] {
            let plan = try await get(fixture["path"]!, as: fixture[actor]) as? [String: Any]
            XCTAssertEqual((plan?["participants"] as? [Any])?.count, 2)
            let reminders = try await get("api/plans/arrival-reminders", as: fixture[actor])
            XCTAssertEqual((reminders as? [Any])?.count, 1)
        }
        let prompt = app.buttons["arrival.confirm"]
        try requireVisible(prompt, timeout: 20)
        let counts = "fixture/" + fixture["id"]! + "/submissions"
        let before = try await get(counts) as? [String: Int]
        XCTAssertEqual(before?["count"], 0)
        app.buttons["Decline"].tap()
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 5))
        let after = try await get(counts) as? [String: Int]
        XCTAssertEqual(after?["count"], 0)
        app.terminate()
        var expire = URLRequest(url: clock.appendingPathComponent("expire"))
        expire.httpMethod = "POST"
        let (_, settled) = try await URLSession.shared.data(for: expire)
        XCTAssertEqual((settled as? HTTPURLResponse)?.statusCode, 200)
        app.launch()
        let past = app.staticTexts["Past"]
        try requireVisible(past)
        past.tap()
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", fixture["title"]!)).firstMatch
        try requireVisible(row)
        row.tap()
        let complete = app.buttons["I Completed Penalty"]
        try requireVisible(complete)
        for decision in ["decline", "approval"] {
            complete.tap()
            let submit = app.buttons["penalty.submit"]
            try requireVisible(submit)
            submit.tap()
            let ok = app.alerts.buttons["OK"]
            try requireVisible(ok)
            ok.tap()
            let path = fixture["path"]!
            let requests = try await get(path + "/penalty-approval-requests", as: fixture["host"])
            let pending = (requests as? [[String: Any]])?.filter { $0["status"] as? String == "pending" }
            XCTAssertEqual(pending?.count, 1)
            let id = try XCTUnwrap(pending?.first?["id"] as? Int)
            let route = path + "/penalty-" + decision + "/" + String(id)
            var review = URLRequest(url: base.appendingPathComponent(route))
            review.httpMethod = "POST"
            review.setValue(fixture["host"], forHTTPHeaderField: "Authorization")
            let (_, response) = try await URLSession.shared.data(for: review)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            app.navigationBars.buttons.firstMatch.tap()
            row.tap()
            if decision == "decline" {
                try requireVisible(complete)
            } else {
                let status = try await get(path + "/me/penalty-status", as: fixture["guest"])
                XCTAssertEqual((status as? [String: Any])?["penalty_status"] as? String, "completed")
                XCTAssertFalse(complete.exists)
            }
        }
    }

    @MainActor
    func testSignupAndPasswordRules() async throws {
        try await waitForServer()
        let app = XCUIApplication()
        app.launchArguments = ["-localJourney", "-freshJourney"]
        app.launch()
        defer { app.terminate() }
        let start = app.buttons["Get Started"]
        try requireVisible(start)
        start.tap()
        let name = "case" + UUID().uuidString.prefix(6).lowercased()
        let next = app.buttons["Next"]
        for (field, value) in [("Name", "Casey"), ("Enter your username", name),
                               ("Enter your email address", name + "@example.com")] {
            let input = app.textFields[field]
            try requireVisible(input)
            input.tap()
            input.typeText(value)
            next.tap()
        }
        let password = app.secureTextFields["Password"]
        let confirm = app.secureTextFields["Confirm Password"]
        try requireVisible(password)
        password.tap()
        password.typeText("ABCDEF1a")
        confirm.tap()
        confirm.typeText("ABCDEF1")
        XCTAssertFalse(next.isEnabled)
        confirm.typeText("a")
        XCTAssertTrue(next.isEnabled)
        next.tap()
        let register = app.buttons["Register without setting a photo"]
        try requireVisible(register)
        register.tap()
        try requireVisible(app.buttons["plans.enterCode"])
        app.descendants(matching: .any)["home.account"].tap()
        let settings = app.buttons["Settings"]
        try requireVisible(settings)
        settings.tap()
        let logout = app.buttons["settings.logout"]
        try requireVisible(logout)
        logout.tap()
        app.buttons["Cancel"].tap()
        logout.tap()
        app.sheets.buttons["Log Out"].tap()
        try requireVisible(start)
        app.terminate()
        app.launchArguments = ["-localJourney"]
        app.launch()
        try requireVisible(start)
    }
}
