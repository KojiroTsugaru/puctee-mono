//
//  pucteeUITests.swift
//  pucteeUITests
//
//  Created by kj on 5/8/25.
//

import XCTest

extension XCUIApplication {
    @MainActor
    func launchJourney(fresh: Bool, language: String = "en", contentSize: UIContentSizeCategory = .large) {
        launchArguments = ["-localJourney", "-AppleLanguages", "(\(language))",
                           "-AppleLocale", language == "ja" ? "ja_JP" : "en_US",
                           "-UIPreferredContentSizeCategoryName", contentSize.rawValue]
        if fresh { launchArguments.append("-freshJourney") }
        launch()
    }
}

extension XCTestCase {
    @MainActor
    func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}

final class pucteeUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func startSignedOut(_ action: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchJourney(fresh: true, language: "ja")
        let button = app.buttons[action]
        XCTAssertTrue(button.waitForExistence(timeout: 12), "Missing \(action) on fresh launch")
        XCTAssertFalse(button.label.isEmpty)
        XCTAssertTrue(button.isHittable)
        button.tap()
        return app
    }

    @MainActor
    func testSignupRequiresName() {
        let app = startSignedOut("auth.signup")
        let name = app.textFields["signup.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        let next = app.buttons["signup.next"]
        XCTAssertFalse(next.isEnabled)
        name.tap()
        name.typeText("   ")
        XCTAssertFalse(next.isEnabled, "Whitespace is not a display name")
        name.typeText("Alex")
        XCTAssertTrue(next.isEnabled)
        next.tap()
        XCTAssertTrue(app.textFields["signup.username"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual((name.value as? String)?.trimmingCharacters(in: .whitespaces), "Alex")
        capture(app, "signup-ja")
    }

    @MainActor
    func testLoginStartsDisabled() {
        let app = startSignedOut("auth.login")
        XCTAssertTrue(app.textFields["login.email"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.secureTextFields["login.password"].exists)
        XCTAssertFalse(app.buttons["login.submit"].isEnabled)
        capture(app, "login-ja")
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            let app = XCUIApplication()
            app.launchJourney(fresh: true)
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
    func testStagingBadgeDoesNotCoverWelcome() throws {
        let app = XCUIApplication()
        app.launchJourney(fresh: true, language: "ja", contentSize: .accessibilityExtraExtraExtraLarge)
        defer { app.terminate() }
        let mark = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Puctee")).firstMatch
        let badge = app.staticTexts["STAGING"]
        try requireVisible(mark)
        try requireVisible(badge)
        XCTAssertEqual(badge.label, "テスト環境")
        XCTAssertFalse(mark.frame.intersects(badge.frame))
        capture(app, "welcome-largest-ja")
    }

    @MainActor
    func testWelcomeAtAccessibilitySize() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        for language in ["en", "ja"] {
            app.launchJourney(fresh: true, language: language, contentSize: .accessibilityMedium)
            let signup = app.buttons["auth.signup"]
            let login = app.buttons["auth.login"]
            try requireVisible(signup)
            try requireVisible(login)
            XCTAssertEqual(signup.label, language == "ja" ? "メールアドレスで登録" : "Sign up with email")
            XCTAssertTrue(login.label.contains(language == "ja" ? "ログイン" : "Log in"))
            XCTAssertGreaterThanOrEqual(signup.frame.height, 44)
            XCTAssertGreaterThanOrEqual(login.frame.height, 44)
            XCTAssertFalse(signup.frame.intersects(login.frame))
            capture(app, "welcome-large-" + language)
            if !signup.isHittable || !login.isHittable || login.frame.maxY > app.frame.maxY {
                app.swipeUp()
            }
            XCTAssertTrue(signup.isHittable)
            XCTAssertTrue(login.isHittable)
            capture(app, "actions-large-" + language)
            app.terminate()
        }
    }

    @MainActor
    func testAccessibleFormFieldsAndDismissal() throws {
        let app = XCUIApplication()
        app.launchJourney(fresh: true, language: "ja")
        defer { app.terminate() }
        let login = app.buttons["auth.login"]
        try tapReachable(login, in: app)
        let email = app.textFields["login.email"], password = app.secureTextFields["login.password"]
        try requireVisible(email)
        try requireVisible(password)
        XCTAssertLessThanOrEqual(email.frame.maxY, password.frame.minY)
        for (control, label) in [(email, "メールアドレス"), (password, "パスワード")] {
            XCTAssertEqual(control.label, label)
            assertTarget(control)
        }
        XCTAssertFalse(app.buttons["login.submit"].isEnabled)
        try app.performAccessibilityAudit(for: [.hitRegion, .sufficientElementDescription, .textClipped])
        email.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).tap()
        email.typeText("test")
        XCTAssertEqual(email.label, "メールアドレス")
        app.navigationBars.buttons.firstMatch.tap()
        try requireVisible(login)
        try tapReachable(app.buttons["auth.enterCode"], in: app)
        let entry = app.textFields["plan.code"]
        try requireVisible(entry)
        XCTAssertEqual(entry.label, "招待コード")
        assertTarget(entry)
        XCTAssertFalse(app.buttons["plan.preview"].isEnabled)
        try app.performAccessibilityAudit(for: [.hitRegion, .sufficientElementDescription, .textClipped])
        try tapReachable(app.buttons["plan.cancel"], in: app)
        XCTAssertTrue(entry.waitForNonExistence(timeout: 8))
        try tapReachable(login, in: app)
        try requireVisible(email)
        XCTAssertTrue(email.isHittable)
    }

    @MainActor
    func testGoogleEntryPointsAndUnavailableService() throws {
        let app = XCUIApplication()
        app.launchJourney(fresh: true)
        defer { app.terminate() }
        let google = app.buttons["auth.google"]
        try requireVisible(google, timeout: 6)
        XCTAssertTrue(google.isHittable)
        XCTAssertGreaterThanOrEqual(google.frame.height, 44)
        XCTAssertEqual(google.label, "Continue with Google")
        XCTAssertFalse(google.frame.intersects(app.buttons["auth.apple"].frame))
        capture(app, "providers-welcome")
        google.tap()
        try requireVisible(app.buttons["provider.retry"])
        capture(app, "google-error")
        app.buttons["provider.cancel"].tap()
        app.buttons["auth.login"].tap()
        try requireVisible(app.textFields["login.email"])
        XCTAssertTrue(google.isHittable)
        XCTAssertEqual(google.label, "Sign in with Google")
        capture(app, "providers-login")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["auth.signup"].tap()
        try requireVisible(app.textFields["signup.name"])
        XCTAssertTrue(google.isHittable)
        XCTAssertEqual(google.label, "Sign up with Google")
        capture(app, "providers-signup")
    }

    @MainActor
    func testAppleEntryPointsAndUnavailableService() throws {
        let app = XCUIApplication()
        app.launchJourney(fresh: true)
        defer { app.terminate() }
        let apple = app.buttons["auth.apple"]
        try requireVisible(apple, timeout: 6)
        XCTAssertTrue(apple.isHittable)
        XCTAssertGreaterThanOrEqual(apple.frame.height, 44)
        capture(app, "apple-welcome")
        apple.tap()
        let retry = app.buttons["provider.retry"]
        try requireVisible(retry)
        capture(app, "apple-error")
        retry.tap()
        try requireVisible(app.buttons["provider.email"])
        app.buttons["provider.email"].tap()
        try requireVisible(app.textFields["signup.name"])
        XCTAssertTrue(apple.isHittable)
        capture(app, "apple-signup")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["auth.login"].tap()
        try requireVisible(app.textFields["login.email"])
        XCTAssertTrue(apple.isHittable)
        capture(app, "apple-login")
        apple.tap()
        try requireVisible(app.buttons["provider.cancel"])
        app.buttons["provider.cancel"].tap()
        try requireVisible(app.textFields["login.email"])
        XCTAssertFalse(app.buttons["plans.enterCode"].exists)

        app.terminate()
        app.launchJourney(fresh: true, language: "ja", contentSize: .accessibilityMedium)
        try requireVisible(apple)
        for _ in 0..<3 where !apple.isHittable { app.swipeUp() }
        XCTAssertTrue(apple.isHittable)
        apple.tap()
        try requireVisible(retry)
        XCTAssertEqual(retry.label, "再試行")
        capture(app, "apple-error-ja")
    }

    @MainActor
    func testSignupAvailabilityAndFailedLogin() async throws {
        try await waitForServer()
        let response = try await get("fixture")
        let fixture = try XCTUnwrap(response as? [String: String])
        let address = try XCTUnwrap(fixture["email"])
        let taken = String(address.prefix { $0 != "@" })
        let app = XCUIApplication()
        app.launchJourney(fresh: true)
        defer { app.terminate() }
        let login = app.buttons["auth.login"]
        try requireVisible(login)
        login.tap()
        let email = app.textFields["login.email"]
        try requireVisible(email)
        email.tap()
        email.typeText(address)
        let password = app.secureTextFields["login.password"]
        password.tap()
        password.typeText("Wrongpass1")
        app.buttons["login.submit"].tap()
        let error = app.staticTexts["auth.error"]
        try requireVisible(error)
        XCTAssertTrue(error.label.contains("email and password"))
        XCTAssertFalse(app.buttons["plans.enterCode"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["auth.signup"].tap()
        let name = app.textFields["signup.name"]
        try requireVisible(name)
        name.tap()
        name.typeText("Casey")
        let next = app.buttons["signup.next"]
        next.tap()
        let username = app.textFields["signup.username"]
        try requireVisible(username)
        username.tap()
        username.typeText(taken)
        next.tap()
        try requireVisible(error)
        XCTAssertTrue(error.label.contains("username"))
        username.tap()
        username.typeText("2")
        next.tap()
        let signupEmail = app.textFields["signup.email"]
        try requireVisible(signupEmail)
        signupEmail.tap()
        signupEmail.typeText(taken)
        next.tap()
        try requireVisible(error)
        XCTAssertTrue(error.label.contains("valid"))
        signupEmail.tap()
        signupEmail.typeText("@example.com")
        next.tap()
        try requireVisible(error)
        XCTAssertTrue(error.label.contains("already"))
        XCTAssertFalse(app.secureTextFields["signup.password"].exists)
    }

    @MainActor
    private func signIn(_ app: XCUIApplication, fixture: [String: String]) throws {
        app.launchJourney(fresh: true)
        try submitCredentials(app, fixture: fixture)
        try requireVisible(app.buttons["plans.enterCode"], timeout: 45)
    }

    @MainActor
    private func submitCredentials(_ app: XCUIApplication, fixture: [String: String]) throws {
        let login = app.buttons["auth.login"]
        try tapReachable(login, in: app)
        let email = app.textFields["login.email"]
        try requireVisible(email)
        email.tap()
        email.typeText(try XCTUnwrap(fixture["email"]))
        let password = app.secureTextFields["login.password"]
        password.tap()
        password.typeText(try XCTUnwrap(fixture["password"]))
        app.buttons["login.submit"].tap()
    }

    @MainActor
    private func assertNoPrivateProfileData(_ app: XCUIApplication,
                                           file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(app.descendants(matching: .any)["profile.metrics"].exists, file: file, line: line)
        let privateText = NSPredicate(format: """
            label CONTAINS[c] 'Trust score' OR label CONTAINS[c] 'streak' OR label CONTAINS[c] 'late rate' OR
            label CONTAINS '82%' OR label CONTAINS '25%' OR label CONTAINS '@example.com' OR
            label CONTAINS '@privaterelay.appleid.com' OR value CONTAINS '82%' OR value CONTAINS '25%'
            """)
        XCTAssertFalse(app.descendants(matching: .any).matching(privateText).firstMatch.exists,
                       file: file, line: line)
    }

    @MainActor
    func testOnlyOwnerSeesOneSharedRecord() async throws {
        try await waitForServer()
        let response = try await get("fixture/profile")
        let fixture = try XCTUnwrap(response as? [String: String])
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        let summary = app.buttons["home.summary"]
        try requireVisible(summary)
        XCTAssertTrue(summary.label.contains("82%") && summary.label.contains("3") && summary.label.contains("25%"))
        let avatar = app.buttons["home.account"]
        XCTAssertFalse(summary.frame.intersects(avatar.frame))
        for target in [avatar, summary, app.buttons["home.requests"]] {
            XCTAssertGreaterThanOrEqual(target.frame.width, 44)
            XCTAssertGreaterThanOrEqual(target.frame.height, 44)
        }
        capture(app, "home-profile-en")
        summary.tap()
        let metrics = app.descendants(matching: .any)["profile.metrics"]
        try requireVisible(metrics)
        XCTAssertTrue(metrics.label.contains("82%") && metrics.label.contains("3") && metrics.label.contains("25%"))
        let friends = app.buttons["profile.friends"]
        try requireVisible(friends)
        XCTAssertTrue(friends.label.contains("1"))
        for name in ["notifications", "penalties", "past", "search", "settings", "photo"] {
            XCTAssertTrue(app.buttons["profile." + name].exists)
        }
        capture(app, "profile-owner-en")
        friends.tap()
        let peer = app.buttons["friend.profile." + fixture["hostId"]!]
        try requireVisible(peer)
        assertNoPrivateProfileData(app)
        peer.tap()
        let remove = app.buttons["friend.remove"]
        try requireVisible(remove)
        assertNoPrivateProfileData(app)
        capture(app, "profile-friend")
        let reads = try await get("fixture/profile/reads", as: fixture["guest"]) as? [String: Int]
        XCTAssertEqual(reads?["/api/users/me/trust-stats"], 1)
        XCTAssertEqual(reads?["/api/friends/list"], 1)
        remove.tap()
        try requireVisible(app.buttons["friend.send"])
        assertNoPrivateProfileData(app)
        var block = URLRequest(url: base.appendingPathComponent("api/moderation/block"))
        block.httpMethod = "POST"
        block.setValue(fixture["guest"], forHTTPHeaderField: "Authorization")
        block.setValue("application/json", forHTTPHeaderField: "Content-Type")
        block.httpBody = try JSONEncoder().encode(["blocked_user_id": Int(fixture["hostId"]!)!])
        let (_, blocked) = try await URLSession.shared.data(for: block)
        XCTAssertEqual((blocked as? HTTPURLResponse)?.statusCode, 201)
        assertNoPrivateProfileData(app)
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        try requireVisible(metrics)
        app.buttons["profile.penalties"].tap()
        try requireVisible(app.staticTexts["penalties.empty"])
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["profile.past"].tap()
        let past = app.buttons["schedule.past"]
        try requireVisible(past)
        XCTAssertTrue(past.isSelected)
        XCTAssertFalse(metrics.exists)
        avatar.tap()
        try requireVisible(app.buttons["account.profile"])
        XCTAssertFalse(metrics.exists)
        app.buttons["account.profile"].tap()
        try requireVisible(metrics)
        let after = try await get("fixture/profile/reads", as: fixture["guest"]) as? [String: Int]
        XCTAssertEqual(after?["/api/users/me/trust-stats"], 1)
        XCTAssertEqual(after?["/api/friends/list"], 2, "Only removal should refresh the friends list")
        app.terminate()
        app.launchJourney(fresh: false, language: "ja", contentSize: .extraExtraLarge)
        try requireVisible(summary)
        XCTAssertTrue(summary.label.contains("82%"))
        capture(app, "home-profile-ja")
        summary.tap()
        try requireVisible(metrics)
        XCTAssertTrue(metrics.label.contains("25%"))
        capture(app, "profile-owner-ja")
        app.terminate()
        let another = try await get("fixture")
        try signIn(app, fixture: XCTUnwrap(another as? [String: String]))
        try requireVisible(summary)
        XCTAssertFalse(summary.label.contains("82%"))
        XCTAssertTrue(summary.label.contains("60%") && summary.label.contains("0%"))
    }

    private func mutate(_ path: String, as actor: String? = nil, method: String = "POST",
                        expected: Int = 200, body: [String: Any]? = nil) async throws {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue(actor, forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, expected)
    }

    @MainActor
    private func confirmDeparture(_ app: XCUIApplication, host: Bool, cancel: Bool = false) throws {
        let options = app.buttons["plan.options"]
        try requireVisible(options)
        options.tap()
        let action = app.buttons[host ? "plan.delete" : "plan.leave"]
        try requireVisible(action)
        XCTAssertTrue(app.buttons["plan.report"].exists)
        XCTAssertEqual(app.buttons["plan.report"].isEnabled, !host)
        XCTAssertFalse(app.buttons[host ? "plan.leave" : "plan.delete"].exists)
        action.tap()
        let confirm = app.alerts.buttons[cancel ? "Cancel" : host ? "Delete plan" : "Leave plan"]
        try requireVisible(confirm)
        confirm.tap()
    }

    @MainActor
    private func tapReachable(_ element: XCUIElement, in app: XCUIApplication,
                              file: StaticString = #filePath, line: UInt = #line) throws {
        try requireVisible(element, file: file, line: line)
        // A full-screen flick can send a short row past the pinned header.
        // Move it toward the center in small increments on compact phones.
        for _ in 0..<6 where !element.isHittable {
            let point = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.56))
            let distance = max(-app.frame.height * 0.23, min(app.frame.height * 0.23,
                                                            app.frame.midY - element.frame.midY))
            point.press(forDuration: 0.05, thenDragTo: point.withOffset(CGVector(dx: 0, dy: distance)),
                        withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        XCTAssertTrue(element.isHittable, file: file, line: line)
        element.tap()
    }

    @MainActor
    private func chooseMapPin(_ app: XCUIApplication) throws {
        let map = app.maps.firstMatch
        try requireVisible(map)
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.58, dy: 0.45)).tap()
    }

    @MainActor
    private func assertTarget(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(element.label.isEmpty, element.identifier, file: file, line: line)
        XCTAssertGreaterThanOrEqual(element.frame.height, 44, element.identifier, file: file, line: line)
        XCTAssertGreaterThanOrEqual(element.frame.width, 44, element.identifier, file: file, line: line)
    }

    @MainActor
    func testEditorAccessibilityAndSearchLabels() async throws {
        try await waitForServer()
        let response = try await get("fixture/schedule")
        let fixture = try XCTUnwrap(response as? [String: String])
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        try requireVisible(app.buttons["schedule.ticket"])
        for id in ["schedule.upcoming", "schedule.past", "schedule.ticket", "plan.route"] {
            assertTarget(app.buttons[id])
        }
        try tapReachable(app.buttons["plans.create"], in: app)
        let location = app.buttons["editor.location"]
        let title = app.textFields["editor.title"]
        try requireVisible(location)
        try requireVisible(title)
        XCTAssertLessThanOrEqual(location.frame.maxY, title.frame.minY)
        for id in ["location", "date", "time", "addPenalty", "submit"] {
            assertTarget(app.buttons["editor." + id])
        }
        assertTarget(title)
        XCTAssertEqual(title.label, "Plan name")
        try app.performAccessibilityAudit(for: [.hitRegion, .sufficientElementDescription, .textClipped])
        try tapReachable(app.buttons["editor.addPenalty"], in: app)
        try requireVisible(app.textFields["editor.penalty"])
        assertTarget(app.textFields["editor.penalty"])
        let remove = app.buttons["editor.removePenalty"]
        assertTarget(remove)
        try tapReachable(remove, in: app)
        try tapReachable(location, in: app)
        let search = app.textFields["picker.search"]
        try requireVisible(search)
        XCTAssertEqual(search.label, "Search stations or places")
        search.tap()
        search.typeText("Park\n")
        try requireVisible(app.buttons["picker.clear"])
        XCTAssertEqual(search.label, "Search stations or places")
        assertTarget(app.buttons["picker.clear"])
    }

    @MainActor
    func testCreateRetryEditAndReload() async throws {
        try await waitForServer()
        let seed = try await get("fixture/editor")
        let fixture = try XCTUnwrap(seed as? [String: String])
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        try requireVisible(app.buttons["schedule.ticket"])
        app.buttons["plans.create"].tap()
        let location = app.buttons["editor.location"], submit = app.buttons["editor.submit"]
        let title = app.textFields["editor.title"]
        try requireVisible(location)
        let date = app.buttons["editor.date"], time = app.buttons["editor.time"]
        XCTAssertLessThan(location.frame.maxY, date.frame.minY)
        XCTAssertLessThan(time.frame.maxY, title.frame.minY)
        XCTAssertFalse(date.frame.intersects(time.frame))
        capture(app, "editor-en")
        for control in [date, time] {
            control.tap()
            let done = app.buttons["editor.done"]
            try requireVisible(done)
            done.tap()
            try requireVisible(control)
        }
        try tapReachable(submit, in: app)
        try requireVisible(app.descendants(matching: .any)["editor.locationError"])
        try requireVisible(app.descendants(matching: .any)["editor.titleError"])
        location.tap()
        let use = app.buttons["picker.use"]
        try requireVisible(use)
        XCTAssertFalse(use.isEnabled)
        try requireVisible(app.staticTexts["history.empty"])
        capture(app, "picker-empty")
        try chooseMapPin(app)
        XCTAssertFalse(use.isEnabled)
        let name = app.textFields["picker.place"]
        try tapReachable(name, in: app)
        name.typeText("Wrong place\n")
        XCTAssertTrue(use.isEnabled)
        app.navigationBars.buttons.firstMatch.tap()
        try requireVisible(location)
        location.tap()
        try requireVisible(use)
        XCTAssertFalse(use.isEnabled)
        XCTAssertFalse(name.value as? String == "Wrong place")
        try chooseMapPin(app)
        try tapReachable(name, in: app)
        name.typeText("West gate\n")
        XCTAssertTrue(use.isEnabled)
        use.tap()
        try requireVisible(location)
        XCTAssertTrue(location.label.contains("West gate"))
        XCTAssertFalse(name.exists)
        try tapReachable(title, in: app)
        title.typeText("Club walk\n")
        try tapReachable(app.buttons["editor.addPenalty"], in: app)
        let penalty = app.textFields["editor.penalty"]
        try tapReachable(penalty, in: app)
        penalty.typeText("Coffee\n")
        try tapReachable(submit, in: app)
        try requireVisible(app.descendants(matching: .any)["editor.saveError"])
        let actor = try XCTUnwrap(fixture["guest"])
        let first = try await get("api/plans/arrival-reminders", as: actor) as? [[String: Any]]
        let id = try XCTUnwrap(first?.first { $0["title"] as? String == "Club walk" }?["plan_id"] as? Int)
        XCTAssertEqual(first?.first?["plan_id"] as? Int, Int(try XCTUnwrap(fixture["day1"])))
        try tapReachable(submit, in: app)
        let created = app.staticTexts["created.title"]
        try requireVisible(created)
        XCTAssertEqual(created.label, "Club walk")
        capture(app, "created-en")
        let reminders = try await get("api/plans/arrival-reminders", as: actor) as? [[String: Any]]
        XCTAssertEqual(reminders?.count, 5)
        XCTAssertEqual(reminders?.filter { $0["title"] as? String == "Club walk" }.count, 1)
        let path = "api/plans/\(id)"
        let original = try await get(path, as: actor) as? [String: Any]
        XCTAssertEqual((original?["penalties"] as? [[String: Any]])?.first?["content"] as? String, "Coffee")
        let originalPlace = try XCTUnwrap((original?["locations"] as? [[String: Any]])?.first)
        XCTAssertEqual(originalPlace["name"] as? String, "West gate")
        let access = try await get(path + "/share", as: actor) as? [String: Any]
        let code = try XCTUnwrap(access?["code"] as? String)
        try tapReachable(app.buttons["created.share"], in: app)
        let shared = app.staticTexts["share.code"]
        try requireVisible(shared)
        XCTAssertTrue(shared.label == code)
        app.buttons["share.done"].tap()
        let edit = app.buttons["plan.edit"]
        try requireVisible(edit)
        edit.tap()
        try requireVisible(title)
        try tapReachable(title, in: app)
        title.typeText(" updated\n")
        XCTAssertEqual(title.value as? String, "Club walk updated")
        try tapReachable(app.buttons["editor.removePenalty"], in: app)
        XCTAssertFalse(penalty.exists)
        try tapReachable(submit, in: app)
        try requireVisible(edit)
        let revision = try await get(path, as: actor) as? [String: Any]
        XCTAssertEqual(revision?["title"] as? String, "Club walk updated")
        capture(app, "details-edited-en")
        try requireVisible(app.staticTexts["Club walk updated"])
        XCTAssertFalse(created.exists)
        app.terminate()
        app.launchJourney(fresh: false, language: "ja", contentSize: .extraExtraLarge)
        let row = app.buttons["schedule.row.\(id)"]
        try requireVisible(row)
        XCTAssertTrue(row.label.contains("Club walk updated") && row.label.contains("West gate"))
        try tapReachable(row, in: app)
        try requireVisible(edit)
        edit.tap()
        try requireVisible(location)
        capture(app, "editor-ja")
        XCTAssertFalse(penalty.exists)
        let saved = try await get(path, as: actor) as? [String: Any]
        XCTAssertEqual((saved?["penalties"] as? [[String: Any]])?.count, 0)
        let persisted = try XCTUnwrap((saved?["locations"] as? [[String: Any]])?.first)
        for key in ["latitude", "longitude"] {
            let expected = try XCTUnwrap(originalPlace[key] as? Double)
            XCTAssertTrue(persisted[key] as? Double == expected)
        }
        app.buttons["editor.cancel"].tap()
        try requireVisible(edit)
        XCTAssertFalse(created.exists)
    }

    @MainActor
    private func revealVisit(_ row: XCUIElement, in app: XCUIApplication,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        try requireVisible(app.staticTexts["history.heading"], file: file, line: line)
        // A partially visible row can be reported as hittable even when its
        // midpoint is behind the fixed footer. Scroll along the map's margin.
        let use = app.buttons["picker.use"]
        let bottom = use.frame.minY - 10
        for _ in 0..<5 where !row.exists || !row.isHittable || row.frame.maxY > bottom {
            let point = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.62))
            point.press(forDuration: 0.05, thenDragTo: point.withOffset(CGVector(dx: 0, dy: -135)),
                        withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        try requireVisible(row, file: file, line: line)
        XCTAssertTrue(row.isHittable, file: file, line: line)
        XCTAssertLessThanOrEqual(row.frame.maxY, bottom, file: file, line: line)
    }

    @MainActor
    func testHistorySelectionAndCancellation() async throws {
        try await waitForServer()
        let seed = try await get("fixture/history")
        let fixture = try XCTUnwrap(seed as? [String: String])
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        app.buttons["plans.create"].tap()
        let location = app.buttons["editor.location"]
        try requireVisible(location)
        location.tap()
        let recent = app.buttons["history." + (try XCTUnwrap(fixture["newer"]))]
        let older = app.buttons["history." + (try XCTUnwrap(fixture["older"]))]
        let park = app.buttons["history." + (try XCTUnwrap(fixture["park"]))]
        try revealVisit(park, in: app)
        try requireVisible(recent)
        capture(app, "picker-history")
        XCTAssertFalse(older.exists)
        XCTAssertTrue(recent.label.contains("下北沢駅") && recent.label.contains("Sunday lunch"))
        XCTAssertTrue(park.label.contains("上野公園") && park.label.contains("Art club"))
        XCTAssertLessThan(recent.frame.minY, park.frame.minY)
        try tapReachable(recent, in: app)
        XCTAssertTrue(recent.isSelected)
        app.navigationBars.buttons.firstMatch.tap()
        try requireVisible(location)
        XCTAssertFalse(location.label.contains("下北沢駅"))
        let use = app.buttons["picker.use"]
        location.tap()
        try requireVisible(use)
        try revealVisit(recent, in: app)
        XCTAssertFalse(use.isEnabled || recent.isSelected)
        recent.tap()
        XCTAssertTrue(use.isEnabled)
        use.tap()
        try requireVisible(location)
        XCTAssertTrue(location.label.contains("下北沢駅"))
        let title = app.textFields["editor.title"]
        try tapReachable(title, in: app)
        title.typeText("Another walk\n")
        let submit = app.buttons["editor.submit"]
        try tapReachable(submit, in: app)
        try tapReachable(app.buttons["created.close"], in: app)
        let edit = app.buttons["plan.edit"]
        try requireVisible(edit)

        let account = try XCTUnwrap(fixture["guest"])
        let reminders = try await get("api/plans/arrival-reminders", as: account) as? [[String: Any]]
        let id = try XCTUnwrap(reminders?.first { $0["title"] as? String == "Another walk" }?["plan_id"] as? Int)
        try await assertSavedPlace(id, matches: XCTUnwrap(fixture["newer"]), name: "下北沢駅", account: account)
        edit.tap()
        try requireVisible(location)
        location.tap()
        try revealVisit(recent, in: app)
        XCTAssertTrue(recent.isSelected)
        try revealVisit(park, in: app)
        park.tap()
        XCTAssertTrue(park.isSelected && !recent.isSelected)
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.004, dy: 0.43))
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.43)))
        try requireVisible(location)
        XCTAssertTrue(location.label.contains("下北沢駅"))
        location.tap()
        try revealVisit(recent, in: app)
        XCTAssertTrue(recent.isSelected)
        try revealVisit(park, in: app)
        park.tap()
        let name = app.textFields["picker.place"]
        try tapReachable(name, in: app)
        name.typeText(" gate\n")
        try revealVisit(park, in: app)
        XCTAssertFalse(park.isSelected)
        use.tap()
        try requireVisible(location)
        XCTAssertTrue(location.label.contains("上野公園 gate"))
        try tapReachable(submit, in: app)
        try requireVisible(app.staticTexts["上野公園 gate"])
        try await assertSavedPlace(id, matches: XCTUnwrap(fixture["park"]), name: "上野公園 gate", account: account)
        XCTAssertTrue(app.buttons["plan.route"].exists)
        app.terminate()
        app.launchJourney(fresh: false, language: "ja", contentSize: .extraExtraLarge)
        try requireVisible(app.buttons["schedule.ticket"])
        app.buttons["plans.create"].tap()
        try requireVisible(location)
        location.tap()
        let heading = app.staticTexts["history.heading"]
        try requireVisible(heading)
        XCTAssertEqual(heading.label, "過去の集合場所")
        XCTAssertFalse(use.isEnabled)
        try revealVisit(park, in: app)
        capture(app, "picker-history-ja")
        park.tap()
        XCTAssertTrue(park.isSelected && !recent.isSelected)
    }

    private func assertSavedPlace(_ id: Int, matches visit: String, name: String, account: String,
                                  file: StaticString = #filePath, line: UInt = #line) async throws {
        let source = try await get("api/plans/" + visit, as: account) as? [String: Any]
        let saved = try await get("api/plans/\(id)", as: account) as? [String: Any]
        let place = try XCTUnwrap((saved?["locations"] as? [[String: Any]])?.first)
        let original = try XCTUnwrap((source?["locations"] as? [[String: Any]])?.first)
        XCTAssertEqual(place["name"] as? String, name, file: file, line: line)
        for key in ["latitude", "longitude"] {
            let expected = try XCTUnwrap(original[key] as? Double)
            XCTAssertTrue(place[key] as? Double == expected, file: file, line: line)
        }
    }

    @MainActor
    func testPickerSearchAndCustomPin() async throws {
        try await waitForServer()
        let seed = try await get("fixture/history")
        let fixture = try XCTUnwrap(seed as? [String: String])
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        app.buttons["plans.create"].tap()
        let location = app.buttons["editor.location"]
        try requireVisible(location)
        location.tap()
        let search = app.textFields["picker.search"]
        try requireVisible(search)
        search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).tap()
        search.typeText("Ueno\n")
        let custom = app.buttons["picker.custom"]
        try requireVisible(custom)
        try requireVisible(app.staticTexts["picker.offline"])
        let retry = app.buttons["picker.retry"]
        try requireVisible(retry)
        XCTAssertGreaterThanOrEqual(search.frame.height, 44)
        XCTAssertTrue(retry.isHittable)
        capture(app, "search-failure")
        retry.tap()
        try requireVisible(app.staticTexts["picker.offline"])
        app.buttons["picker.back"].tap()
        try requireVisible(app.staticTexts["history.heading"])
        search.tap()
        search.typeText("Not saved")
        app.buttons["picker.clear"].tap()
        try requireVisible(app.staticTexts["history.heading"])
        let use = app.buttons["picker.use"]
        XCTAssertFalse(use.isEnabled)
        search.tap()
        search.typeText("上野\n")
        let result = app.buttons["picker.saved"]
        try requireVisible(result)
        XCTAssertTrue(result.label.contains("上野公園"))
        XCTAssertEqual(app.buttons.matching(identifier: "picker.saved").count, 1)
        result.tap()
        try requireVisible(use)
        XCTAssertTrue(use.isEnabled)
        XCTAssertFalse(custom.exists)
        let name = app.textFields["picker.place"]
        XCTAssertEqual(name.value as? String, "上野公園")
        search.tap()
        search.typeText("Beside the cafe\n")
        try tapReachable(custom, in: app)
        try requireVisible(use)
        XCTAssertEqual(name.value as? String, "Beside the cafe")
        let park = app.buttons["history." + (try XCTUnwrap(fixture["park"]))]
        try revealVisit(park, in: app)
        XCTAssertFalse(park.isSelected)
        use.tap()
        try requireVisible(location)
        XCTAssertTrue(location.label.contains("Beside the cafe"))
        let title = app.textFields["editor.title"]
        try tapReachable(title, in: app)
        title.typeText("Library trip\n")
        try tapReachable(app.buttons["editor.submit"], in: app)
        try requireVisible(app.staticTexts["created.title"])
        let actor = try XCTUnwrap(fixture["guest"])
        let reminders = try await get("api/plans/arrival-reminders", as: actor) as? [[String: Any]]
        XCTAssertEqual(reminders?.count, 1)
        let id = try XCTUnwrap(reminders?.first?["plan_id"] as? Int)
        try await assertSavedPlace(id, matches: XCTUnwrap(fixture["park"]), name: "Beside the cafe", account: actor)
        app.terminate()
        app.launchJourney(fresh: false, language: "ja", contentSize: .extraExtraLarge)
        try requireVisible(app.buttons["plans.create"])
        app.buttons["plans.create"].tap()
        try requireVisible(location)
        location.tap()
        try requireVisible(search)
        search.tap()
        search.typeText("West doors\n")
        try tapReachable(custom, in: app)
        try requireVisible(use)
        XCTAssertFalse(use.isEnabled)
        let center = app.buttons["picker.center"]
        try requireVisible(center)
        XCTAssertGreaterThanOrEqual(center.frame.height, 44)
        center.tap()
        XCTAssertTrue(use.isEnabled)
        use.tap()
        try requireVisible(location)
        XCTAssertTrue(location.label.contains("West doors"))
    }

    @MainActor
    private func assertInvitationPreview(_ app: XCUIApplication, fixture: [String: String]) throws {
        let all = app.descendants(matching: .any)
        try requireVisible(all["preview.title"])
        XCTAssertEqual(all["preview.title"].label, fixture["title"])
        XCTAssertTrue(all["preview.host"].label.contains(fixture["hostName"] ?? "alex"))
        XCTAssertTrue(all["preview.place"].label.contains("Park"))
        XCTAssertTrue(all["preview.penalty"].label.contains("Coffee"))
        XCTAssertFalse(all["preview.start"].label.isEmpty)
        XCTAssertFalse(app.maps.firstMatch.exists)
        for id in ["plan.route", "plan.map", "plan.participants", "arrival.confirm"] {
            XCTAssertFalse(all[id].exists)
        }
    }

    @MainActor
    private func enterInvitation(_ app: XCUIApplication, fixture: [String: String]) throws {
        let field = app.textFields["plan.code"]
        try requireVisible(field)
        let preview = app.buttons["plan.preview"]
        XCTAssertFalse(preview.isEnabled)
        field.tap()
        let key = try XCTUnwrap(fixture["code"])
        field.typeText(String(key.prefix(12)))
        XCTAssertFalse(preview.isEnabled)
        field.typeText(String(key.suffix(4)))
        XCTAssertTrue(preview.isEnabled)
        field.typeText("\n")
    }

    @MainActor
    func testWelcomeInvitationFits() throws {
        for language in ["en", "ja"] {
            let app = XCUIApplication()
            app.launchJourney(fresh: true, language: language)
            defer { app.terminate() }
            let enter = app.buttons["auth.enterCode"]
            XCTAssertTrue(enter.waitForExistence(timeout: 10))
            capture(app, "welcome-" + language)
            XCTAssertTrue(enter.isHittable)
            XCTAssertGreaterThanOrEqual(enter.frame.height, 44)
            let bottomInset: CGFloat = app.frame.height > 750 ? 34 : 0
            XCTAssertLessThanOrEqual(enter.frame.maxY, app.frame.maxY - bottomInset)
            enter.tap()
            XCTAssertTrue(app.textFields["plan.code"].waitForExistence(timeout: 5))
        }
    }

    @MainActor
    func testSignedOutCodeWaitsForExplicitJoin() async throws {
        try await waitForServer()
        let response = try await get("fixture")
        let fixture = try XCTUnwrap(response as? [String: String])
        let share = "api/plans/" + fixture["id"]! + "/share"
        try await mutate(share, as: fixture["host"], method: "PUT", body: ["friends_only": false])
        let app = XCUIApplication()
        defer { app.terminate() }
        app.launchJourney(fresh: true)
        let enter = app.buttons["auth.enterCode"]
        try requireVisible(enter)
        XCTAssertGreaterThanOrEqual(enter.frame.height, 44)
        try tapReachable(enter, in: app)
        try enterInvitation(app, fixture: fixture)
        XCTAssertTrue(app.textFields["plan.code"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["auth.enterCode"].exists)
        try requireVisible(app.staticTexts["auth.invitation"])
        XCTAssertFalse(app.staticTexts["preview.title"].exists)
        XCTAssertFalse(app.staticTexts[fixture["title"]!].exists)
        XCTAssertFalse(app.buttons["plan.join"].exists)
        capture(app, "invitation-signed-out")
        try submitCredentials(app, fixture: fixture)
        let join = app.buttons["plan.join"]
        try requireVisible(join, timeout: 45)
        try assertInvitationPreview(app, fixture: fixture)
        try await mutate(share, as: fixture["host"], method: "PUT", body: ["friends_only": true])
        try tapReachable(join, in: app)
        try requireVisible(app.buttons["plan.newCode"])
        XCTAssertFalse(app.staticTexts["preview.title"].exists || join.exists || app.buttons["plan.route"].exists)
        capture(app, "invitation-refused")
        app.buttons["plan.cancel"].tap()
        let pending = try await get("api/plans/arrival-reminders", as: fixture["guest"])
        XCTAssertEqual((pending as? [Any])?.count, 0)
        app.terminate()
        try await mutate(share, as: fixture["host"], method: "PUT", body: ["friends_only": false])
        app.launchJourney(fresh: false, language: "ja", contentSize: .extraExtraLarge)
        try tapReachable(app.buttons["plans.enterCode"], in: app)
        try enterInvitation(app, fixture: fixture)
        try requireVisible(join)
        try assertInvitationPreview(app, fixture: fixture)
        capture(app, "invitation-preview-ja")
        try tapReachable(app.buttons["plan.dismiss"], in: app)
        XCTAssertTrue(join.waitForNonExistence(timeout: 5))
        try requireVisible(app.buttons["plans.enterCode"])
        XCTAssertFalse(app.buttons["schedule.ticket"].exists)
    }

    @MainActor
    func testHostInvitationControls() async throws {
        try await waitForServer()
        let response = try await get("fixture/schedule")
        let fixture = try XCTUnwrap(response as? [String: String])
        let id = try XCTUnwrap(fixture["day2"])
        let path = "api/plans/" + id
        let owner = fixture["guest"], visitor = fixture["host"]
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        try tapReachable(app.buttons["schedule.row." + id], in: app)
        let share = app.buttons["plan.share"]
        try requireVisible(share)
        try await mutate("fixture/\(id)/fail/read")
        share.tap()
        try tapReachable(app.buttons["share.retry"], in: app)
        let code = app.staticTexts["share.code"]
        try requireVisible(code)
        let first = code.label
        XCTAssertEqual(first.count, 16)
        XCTAssertTrue(app.buttons["share.friends"].isSelected)
        XCTAssertTrue(app.buttons["share.link"].exists && app.buttons["share.sendCode"].exists)
        let anyone = app.buttons["share.anyone"]
        anyone.tap()
        XCTAssertTrue(anyone.wait(for: \.isSelected, toEqual: true, timeout: 8))
        let opened = try await get(path + "/share", as: owner) as? [String: Any]
        XCTAssertEqual(opened?["friends_only"] as? Bool, false)
        // Exercise each native share sheet. Do not copy or send the credential.
        for id in ["share.link", "share.sendCode"] {
            try tapReachable(app.buttons[id], in: app)
            let close = app.buttons["Close"].firstMatch
            try requireVisible(close)
            XCTAssertTrue(close.isHittable)
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 8))
            try requireVisible(code)
            XCTAssertTrue(code.label == first && anyone.isSelected)
        }
        let revoke = app.buttons["share.revoke"]
        try tapReachable(revoke, in: app)
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(code.label == first)
        try tapReachable(revoke, in: app)
        app.alerts.buttons["Revoke invitation"].tap()
        try requireVisible(app.descendants(matching: .any)["share.revoked"])
        XCTAssertFalse(code.exists || app.buttons["share.link"].exists || app.buttons["share.sendCode"].exists)
        let revoked = try await get(path + "/share", as: owner) as? [String: Any]
        XCTAssertTrue(revoked?["token"] is NSNull && revoked?["code"] is NSNull)
        capture(app, "invitation-revoked")
        try tapReachable(app.buttons["share.generate"], in: app)
        app.alerts.buttons["Generate"].tap()
        try requireVisible(code)
        let new = code.label
        XCTAssertTrue(new != first && new.count == 16)
        try await mutate(path + "/join", as: visitor, expected: 404, body: ["code": first])
        try await mutate(path + "/join", as: visitor, body: ["code": new])
        let visitorAccount = try await get("api/users/me", as: visitor) as? [String: Any]
        let visitorId = try XCTUnwrap(visitorAccount?["id"] as? Int)
        app.buttons["share.done"].tap()
        try tapReachable(share, in: app)
        let remove = app.buttons["share.remove.\(visitorId)"]
        try tapReachable(remove, in: app)
        app.alerts.buttons["Remove"].tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 10))
        try await mutate(path + "/join", as: visitor, expected: 403, body: ["code": new])
        let detail = try await get(path, as: owner) as? [String: Any]
        XCTAssertEqual((detail?["participants"] as? [Any])?.count, 1)
    }

    @MainActor
    func testLiveMapStartsPrivateAndClosesAfterReschedule() async throws {
        try await waitForServer()
        let response = try await get("fixture/member")
        let fixture = try XCTUnwrap(response as? [String: String])
        let path = "api/plans/" + fixture["id"]!
        func edit(after seconds: TimeInterval) -> [String: Any] {
            ["title": fixture["title"]!, "start_time": ISO8601DateFormatter().string(from: Date() + seconds),
             "location": ["name": "Park", "latitude": 0, "longitude": 0], "penalty": ["content": "Coffee"]]
        }
        try await mutate(path, as: fixture["host"], method: "PUT", body: edit(after: 600))
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        let all = app.descendants(matching: .any)
        for language in ["en", "ja"] {
            if language == "ja" {
                app.terminate()
                app.launchJourney(fresh: false, language: language, contentSize: .extraExtraLarge)
            }
            try tapReachable(app.buttons["schedule.ticket"], in: app)
            try tapReachable(app.buttons["plan.map"], in: app)
            let retry = app.buttons["live.retry"]
            try requireVisible(retry)
            let share = app.switches["live.share"].firstMatch
            try requireVisible(share)
            XCTAssertEqual(share.value as? String, "0")
            XCTAssertFalse(share.isEnabled)
            XCTAssertFalse(app.alerts.firstMatch.exists || app.buttons["arrival.confirm"].exists)
            XCTAssertEqual(app.staticTexts["live.name"].label, "Park")
            let pin = all["live.pin"]
            try requireVisible(pin, timeout: 5)
            XCTAssertTrue(pin.label.contains("Park"))
            XCTAssertTrue(app.maps.firstMatch.frame.contains(CGPoint(x: pin.frame.midX, y: pin.frame.midY)))
            XCTAssertFalse(app.buttons["plan.route"].exists)
            capture(app, "live-expanded-" + language)
            let disclosure = app.buttons["live.disclosure"]
            XCTAssertGreaterThanOrEqual(disclosure.frame.height, 44)
            disclosure.tap()
            XCTAssertTrue(share.waitForNonExistence(timeout: 5))
            try requireVisible(app.buttons["live.destination"])
            let map = app.maps.firstMatch
            XCTAssertLessThan(abs(pin.frame.midY - map.frame.midY), 60)
            capture(app, "live-compact-" + language)
            let center = map.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5))
            center.press(forDuration: 0.05, thenDragTo: center.withOffset(CGVector(dx: 80, dy: 0)),
                         withVelocity: .slow, thenHoldForDuration: 0.3)
            XCTAssertGreaterThan(abs(pin.frame.midX - map.frame.midX), 30)
            app.buttons["live.destination"].tap()
            try requireVisible(pin)
            XCTAssertLessThan(abs(pin.frame.midX - map.frame.midX), 15)
            XCTAssertLessThan(abs(pin.frame.midY - map.frame.midY), 60)
            disclosure.tap()
            try tapReachable(retry, in: app)
            try requireVisible(share)
            XCTAssertEqual(share.value as? String, "0")
        }
        XCUIDevice.shared.press(.home)
        try await mutate(path, as: fixture["host"], method: "PUT", body: edit(after: 2000))
        app.activate()
        XCTAssertTrue(app.switches["live.share"].firstMatch.waitForNonExistence(timeout: 15))
        XCTAssertFalse(app.buttons["live.destination"].exists || app.buttons["plan.map"].exists)
        XCTAssertTrue(all["live.unavailable"].exists || all["plan.mapInfo"].exists)
        let counts = try await get("fixture/" + fixture["id"]! + "/submissions") as? [String: Int]
        XCTAssertEqual(counts?["count"], 0)
    }

    #if targetEnvironment(simulator)
    @MainActor
    func testCheckInRequestsLocationAfterConsentAndHandlesDenial() async throws {
        try await waitForServer()
        let seed = try await get("fixture/member")
        let fixture = try XCTUnwrap(seed as? [String: String])
        let clock = "fixture/" + (try XCTUnwrap(fixture["id"]))
        let app = XCUIApplication()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.resetAuthorizationStatus(for: .location)
        defer {
            app.terminate()
            app.resetAuthorizationStatus(for: .location)
        }
        try signIn(app, fixture: fixture)
        XCUIDevice.shared.press(.home)
        try await mutate(clock + "/schedule")
        app.activate()
        let confirm = app.buttons["arrival.confirm"]
        try requireVisible(confirm, timeout: 25)
        let permission = system.alerts.firstMatch
        XCTAssertFalse(permission.exists)
        try tapReachable(confirm, in: app)
        try requireVisible(permission, timeout: 20)
        let explanation = permission.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@",
                        "check you in when you confirm", "チェックインを確定するとき")
        ).firstMatch
        XCTAssertTrue(explanation.exists)
        let deny = permission.buttons.matching(
            NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow", "許可しない"])
        ).firstMatch
        try requireVisible(deny, timeout: 4)
        deny.tap()
        let settings = app.buttons["Open Settings"]
        try requireVisible(settings)
        XCTAssertTrue(settings.isHittable)
        XCTAssertFalse(confirm.exists)
        capture(app, "arrival-denied")
        try tapReachable(app.buttons["Close"], in: app)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
        XCTAssertFalse(permission.exists || confirm.exists)

        // Denial must still allow an explicit retry from the inbox.
        try tapReachable(app.buttons["home.requests"], in: app)
        let row = app.buttons["inbox.arrival." + (try XCTUnwrap(fixture["id"]))]
        try tapReachable(row, in: app)
        try tapReachable(confirm, in: app)
        try requireVisible(settings)
        try tapReachable(app.buttons["Close"], in: app)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 5))

        // Give the native Settings round trip its own one-minute window.
        // Preserve the denied permission and keep this start time unchanged
        // across the handoff so only the explicit Settings retry can reopen it.
        XCUIDevice.shared.press(.home)
        try await mutate(clock + "/schedule")
        app.activate()
        try requireVisible(confirm, timeout: 25)
        try tapReachable(confirm, in: app)
        try tapReachable(settings, in: app)
        let preferences = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        XCTAssertTrue(preferences.wait(for: .runningForeground, timeout: 8))
        app.activate()
        try requireVisible(confirm)
        XCTAssertFalse(permission.exists || settings.exists)
        try tapReachable(app.buttons["arrival.decline"], in: app)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        let counts = try await get(clock + "/submissions") as? [String: Int]
        XCTAssertEqual(counts?["count"], 0)
        XCTAssertEqual(counts?["reads"], 0)
    }
    #endif

    @MainActor
    func testArrivalOverEditorAndInvitationRetainsDraft() async throws {
        try await waitForServer()
        for editor in [true, false] {
            let response = try await get("fixture/member")
            let fixture = try XCTUnwrap(response as? [String: String])
            let clock = "fixture/" + fixture["id"]!
            let app = XCUIApplication()
            defer { app.terminate() }
            try signIn(app, fixture: fixture)
            try tapReachable(app.buttons[editor ? "plans.create" : "plans.enterCode"], in: app)
            let field = app.textFields[editor ? "editor.title" : "plan.code"]
            try tapReachable(field, in: app)
            let draft = editor ? "Dinner" : "DRAFT"
            field.typeText(draft)
            XCUIDevice.shared.press(.home)
            try await mutate(clock + "/schedule")
            app.activate()
            let confirm = app.buttons["arrival.confirm"]
            try requireVisible(confirm, timeout: 25)
            XCTAssertTrue(confirm.isHittable)
            XCTAssertTrue(app.buttons["arrival.decline"].isHittable)
            XCTAssertFalse(app.buttons[editor ? "editor.submit" : "plan.preview"].isHittable)
            try requireVisible(app.descendants(matching: .any)["arrival.remaining"])
            XCTAssertGreaterThanOrEqual(confirm.frame.height, 44)
            capture(app, editor ? "prompt-editor" : "prompt-invitation")
            app.buttons["arrival.decline"].tap()
            XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
            try requireVisible(field)
            XCTAssertEqual(field.value as? String, draft)
            XCTAssertTrue(field.isHittable)
            let counts = try await get(clock + "/submissions") as? [String: Int]
            XCTAssertEqual(counts?["count"], 0)
            XCTAssertEqual(counts?["reads"], 0)
        }
    }

    @MainActor
    func testMissedResultBeforeAndAfterSettlementAndRelaunch() async throws {
        try await waitForServer()
        let response = try await get("fixture/arrival")
        let fixture = try XCTUnwrap(response as? [String: String])
        let clock = "fixture/" + fixture["id"]!
        let path = "api/plans/" + fixture["id"]!
        let guest = fixture["guest"]
        let app = XCUIApplication()
        defer { app.terminate() }
        try await mutate(clock + "/pending")
        try signIn(app, fixture: fixture)
        let row = app.buttons["schedule.row." + fixture["id"]!]
        try tapReachable(row, in: app)
        let open = app.buttons["plan.arrivalResult"]
        try tapReachable(open, in: app)
        let all = app.descendants(matching: .any)
        try requireVisible(all["arrival.pending"])
        capture(app, "arrival-pending")
        XCTAssertFalse(app.buttons["arrival.confirm"].exists)
        var counts = try await get(clock + "/submissions") as? [String: Int]
        XCTAssertEqual(counts?["count"], 0)
        XCTAssertEqual(counts?["reads"], 1)
        let retry = app.buttons["arrival.retryResult"]
        try await mutate(clock + "/fail/result")
        retry.tap()
        try requireVisible(all["arrival.readFailed"])
        try await mutate(clock + "/expire")
        try await mutate("fixture/fail-trust", as: guest)
        retry.tap()
        let next = app.buttons["arrival.next"]
        try requireVisible(next)
        XCTAssertTrue(all["arrival.missed"].exists)
        XCTAssertFalse(all["arrival.distance"].exists)
        try requireVisible(all["arrival.penalty"])
        XCTAssertTrue(all["arrival.penalty"].label.contains("Coffee"))
        try requireVisible(all["arrival.place"])
        XCTAssertTrue(all["arrival.place"].label.contains("Park"))
        capture(app, "arrival-missed")
        next.tap()
        try requireVisible(all["arrival.trust"])
        let trust = app.buttons["trust.retry"]
        try tapReachable(trust, in: app)
        XCTAssertTrue(trust.waitForNonExistence(timeout: 8))
        let displayed = all["arrival.trust"].label
        XCTAssertTrue(all["arrival.previous"].label.contains("60%"))
        capture(app, "arrival-trust")
        app.buttons["arrival.back"].tap()
        try requireVisible(next)
        next.tap()
        let done = app.buttons["arrival.done"]
        try tapReachable(done, in: app)
        try requireVisible(app.buttons["penalty.proof"])
        app.navigationBars.buttons.firstMatch.tap()
        let summary = app.buttons["home.summary"]
        try requireVisible(summary)
        // The API verification below also increments this account’s read count.
        let reads = try await get("fixture/profile/reads", as: guest) as? [String: Int]
        XCTAssertEqual(reads?["/api/users/me/trust-stats"], 3)
        let after = try await get("api/users/me/trust-stats", as: guest) as? [String: Any]
        let newTrust = try XCTUnwrap(after?["trust_level"] as? Double)
        XCTAssertEqual(after?["total_plans"] as? Int, 1)
        XCTAssertEqual(after?["late_plans"] as? Int, 1)
        XCTAssertTrue(displayed.contains("\(Int(newTrust.rounded()))%"))
        XCTAssertTrue(summary.label.contains("\(Int(newTrust.rounded()))%"))
        app.terminate()
        app.launchJourney(fresh: false, language: "ja", contentSize: .extraExtraLarge)
        try tapReachable(app.buttons["schedule.past"], in: app)
        try tapReachable(row, in: app)
        try tapReachable(open, in: app)
        try requireVisible(next)
        XCTAssertTrue(all["arrival.missed"].exists)
        XCTAssertFalse(all["arrival.distance"].exists || app.buttons["arrival.confirm"].exists)
        capture(app, "arrival-missed-ja")
        try tapReachable(next, in: app)
        try requireVisible(done)
        XCTAssertTrue(all["arrival.trust"].label.contains("\(Int(newTrust.rounded()))%"))
        capture(app, "arrival-trust-ja")
        try tapReachable(done, in: app)
        counts = try await get(clock + "/submissions") as? [String: Int]
        XCTAssertEqual(counts?["count"], 0)
        XCTAssertEqual(counts?["reads"], 3)
        let status = try await get(path + "/me/penalty-status", as: guest)
        XCTAssertEqual((status as? [String: Any])?["penalty_status"] as? String, "required")
        let current = try await get("api/users/me/trust-stats", as: guest) as? [String: Any]
        XCTAssertEqual(current?["total_plans"] as? Int, 1)
        XCTAssertEqual(current?["trust_level"] as? Double, newTrust)
    }

    @MainActor
    private func openPast(_ app: XCUIApplication, fixture: [String: String]) throws {
        try tapReachable(app.buttons["schedule.past"], in: app)
        try tapReachable(app.buttons["schedule.row." + fixture["id"]!], in: app)
    }

    @MainActor
    private func cancelPhotoPicker(_ app: XCUIApplication) throws {
        let cancel = app.navigationBars["Photos"].buttons["Cancel"]
        try tapReachable(cancel, in: app)
        // XCTest can see the underlying form while the system sheet is still on screen.
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
    }

    @MainActor
    func testProofRetryAndAutomaticCompletionAfterLastBlock() async throws {
        try await waitForServer()
        let seed = try await get("fixture/member")
        let fixture = try XCTUnwrap(seed as? [String: String])
        let host = try await get("api/users/me", as: fixture["host"]) as? [String: Any]
        let hostID = try XCTUnwrap(host?["id"] as? Int)
        let guest = fixture["guest"]
        let clock = "fixture/" + fixture["id"]!
        let path = "api/plans/" + fixture["id"]!
        let requests = path + "/penalty-approval-requests"
        try await mutate(clock + "/expire")
        try await mutate("api/moderation/block", as: guest, expected: 201, body: ["blocked_user_id": hostID])
        try await mutate(clock + "/fail/status")
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        try openPast(app, fixture: fixture)
        let all = app.descendants(matching: .any)
        let retry = app.buttons["penalty.retry"]
        try requireVisible(retry)
        XCTAssertFalse(app.buttons["penalty.proof"].exists)
        try tapReachable(retry, in: app)
        let start = app.buttons["penalty.proof"]
        try tapReachable(start, in: app)
        let comment = all["penalty.comment"]
        try requireVisible(comment)
        let photo = app.buttons["penalty.photo"]
        XCTAssertTrue(photo.exists)
        XCTAssertGreaterThanOrEqual(photo.frame.height, 44)
        let close = app.buttons["penalty.close"]
        let headerY = close.frame.minY
        XCTAssertGreaterThanOrEqual(close.frame.height, 44)
        capture(app, "proof-form")
        try tapReachable(comment, in: app)
        let draft = "Coffee delivered"
        comment.typeText(draft)
        let finish = app.buttons["penalty.keyboardDone"]
        try requireVisible(finish)
        XCTAssertGreaterThanOrEqual(finish.frame.height, 44)
        // Keep the whole three-line field, including its 14 pt inset,
        // visible above the Done action when the keyboard appears.
        XCTAssertLessThanOrEqual(comment.frame.maxY + 14, finish.frame.minY)
        capture(app, "proof-keyboard")
        try tapReachable(finish, in: app)
        XCTAssertTrue(finish.waitForNonExistence(timeout: 5))
        try tapReachable(photo, in: app)
        try cancelPhotoPicker(app)
        try requireVisible(comment)
        XCTAssertEqual(comment.value as? String, draft)
        let submit = app.buttons["penalty.submit"]
        try await mutate(clock + "/fail/proof")
        try tapReachable(submit, in: app)
        try requireVisible(all["penalty.error"])
        XCTAssertEqual(comment.value as? String, draft)
        let before = try await get(requests, as: guest)
        XCTAssertEqual((before as? [Any])?.count, 0)
        XCTAssertTrue(close.isHittable)
        XCTAssertGreaterThanOrEqual(close.frame.minY, headerY - 1)
        XCTAssertLessThan(comment.frame.maxY, all["penalty.error"].frame.minY)
        capture(app, "proof-retry")
        try tapReachable(submit, in: app)
        let success = app.alerts["Penalty completed"]
        try requireVisible(success)
        success.buttons["OK"].tap()
        let resolved = all["penalty.completed"]
        try requireVisible(resolved)
        XCTAssertFalse(start.exists)
        let result = try await get(requests, as: guest) as? [[String: Any]]
        XCTAssertEqual(result?.count, 1)
        XCTAssertEqual(result?.first?["comment"] as? String, draft)
        XCTAssertEqual(result?.first?["status"] as? String, "approved")
        let id = try XCTUnwrap(result?.first?["id"] as? Int)
        try tapReachable(app.buttons["penalty.request.\(id)"], in: app)
        try requireVisible(all["review.approved"])
        XCTAssertFalse(app.buttons["review.approve"].exists || app.buttons["review.decline"].exists)
        XCTAssertFalse(app.buttons["review.report"].exists)
        capture(app, "proof-automatic")
        try tapReachable(app.buttons["review.close"], in: app)
        try requireVisible(resolved)
        let blocked = try await get(requests, as: fixture["host"]) as? [Any]
        XCTAssertEqual(blocked?.count, 0)
        let stats = try await get("api/users/me/trust-stats", as: guest) as? [String: Any]
        XCTAssertEqual(stats?["late_plans"] as? Int, 1)
        XCTAssertEqual(stats?["total_plans"] as? Int, 1)
    }

    @MainActor
    private func submitProof(_ fixture: [String: String], image: Bool) async throws -> Int {
        let path = "api/plans/" + fixture["id"]! + "/penalty-approval-request"
        var proof: [String: Any] = ["comment": image ? "Paid at the cafe" : "Receipt confirmed"]
        if image {
            // Draw synthetic proof in the test process. No camera roll data.
            let receipt = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 170)).image { context in
                UIColor(red: 0.72, green: 0.53, blue: 0.38, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: 0, width: 300, height: 170))
                UIColor.white.setFill()
                context.fill(CGRect(x: 55, y: 10, width: 190, height: 150))
                let label = "COFFEE STAND\n\nCoffee    × 2\n\nPaid"
                (label as NSString).draw(at: CGPoint(x: 72, y: 29), withAttributes: [
                    .font: UIFont.monospacedSystemFont(ofSize: 16, weight: .medium), .foregroundColor: UIColor.black
                ])
            }
            proof["proof_image_data"] = try XCTUnwrap(receipt.pngData()).base64EncodedString()
        }
        try await mutate(path, as: fixture["host"], body: proof)
        let all = try await get(path + "s", as: fixture["host"]) as? [[String: Any]]
        let pending = all?.filter { $0["status"] as? String == "pending" }
        XCTAssertEqual(pending?.count, 1)
        return try XCTUnwrap(pending?.first?["id"] as? Int)
    }

    @MainActor
    func testApprovedPhotoExpiresButOutcomeRemains() async throws {
        try await waitForServer()
        let seed = try await get("fixture/member")
        let fixture = try XCTUnwrap(seed as? [String: String])
        try await mutate("fixture/" + fixture["id"]! + "/expire")
        let id = try await submitProof(fixture, image: true)
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        try openPast(app, fixture: fixture)
        let row = app.buttons["penalty.request.\(id)"]
        let all = app.descendants(matching: .any)
        try tapReachable(row, in: app)
        try requireVisible(all["review.image"])
        try tapReachable(app.buttons["review.approve"], in: app)
        try requireVisible(all["review.approved"])
        try requireVisible(all["review.image"])
        try requireVisible(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Photo expires")).firstMatch)
        capture(app, "approved-private-photo")
        try tapReachable(app.buttons["review.close"], in: app)
        try await mutate("fixture/request/\(id)/expire-photo")
        try tapReachable(row, in: app)
        try requireVisible(all["review.approved"])
        try requireVisible(app.staticTexts["Proof photo expired"])
        XCTAssertFalse(all["review.image"].exists || app.buttons["review.approve"].exists)
        capture(app, "expired-private-photo")
    }

    @MainActor
    func testPeerReviewRevalidationAndDecisions() async throws {
        try await waitForServer()
        let seed = try await get("fixture/member")
        let fixture = try XCTUnwrap(seed as? [String: String])
        let clock = "fixture/" + fixture["id"]!
        try await mutate(clock + "/expire")
        let id = try await submitProof(fixture, image: true)
        let path = "api/plans/" + fixture["id"]!
        let requests = path + "/penalty-approval-requests"
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        try await mutate(clock + "/fail/requests")
        try openPast(app, fixture: fixture)
        try tapReachable(app.buttons["penalty.retry"], in: app)
        let row = app.buttons["penalty.request.\(id)"]
        try requireVisible(row)
        XCTAssertTrue(row.label.contains("alex") && row.label.contains("Paid at the cafe"))
        XCTAssertTrue(row.label.contains("View request"))
        let all = app.descendants(matching: .any)
        let close = app.buttons["review.close"]
        let approve = app.buttons["review.approve"]
        let decline = app.buttons["review.decline"]
        try await mutate("fixture/request/\(id)/fail/missing")
        try tapReachable(row, in: app)
        try requireVisible(all["review.unavailable"])
        XCTAssertFalse(approve.exists || decline.exists || all["review.comment"].exists)
        capture(app, "review-unavailable")
        try tapReachable(close, in: app)
        try await mutate("fixture/request/\(id)/fail/read")
        try tapReachable(row, in: app)
        try tapReachable(app.buttons["review.retry"], in: app)
        try requireVisible(all["review.image"])
        try requireVisible(approve)
        XCTAssertTrue(app.buttons["review.report"].exists)
        XCTAssertGreaterThanOrEqual(decline.frame.height, 44)
        XCTAssertTrue(all["review.comment"].label.contains("Paid at the cafe"))
        XCTAssertTrue(all["review.author"].label.contains("alex"))
        let receipt = all["review.image"]
        XCTAssertEqual(receipt.frame.width / receipt.frame.height, 300.0 / 170.0, accuracy: 0.05)
        XCTAssertLessThanOrEqual(all["review.comment"].frame.minY - receipt.frame.maxY, 34)
        capture(app, "review-photo")
        try tapReachable(decline, in: app)
        try requireVisible(all["review.declined"])
        XCTAssertFalse(approve.exists || decline.exists)
        try tapReachable(close, in: app)
        try requireVisible(row)
        XCTAssertTrue(row.label.contains("Declined"))
        let after = try await get(path + "/me/penalty-status", as: fixture["host"]) as? [String: Any]
        XCTAssertEqual(after?["penalty_status"] as? String, "required")
        let nextID = try await submitProof(fixture, image: false)
        XCTAssertNotEqual(id, nextID)
        app.terminate()
        app.launchJourney(fresh: false, language: "ja", contentSize: .extraExtraLarge)
        try openPast(app, fixture: fixture)
        let next = app.buttons["penalty.request.\(nextID)"]
        try requireVisible(next)
        try tapReachable(next, in: app)
        try requireVisible(approve)
        XCTAssertTrue(all["review.comment"].label.contains("Receipt confirmed"))
        XCTAssertFalse(all["review.image"].exists)
        XCTAssertEqual(decline.label, "却下する")
        capture(app, "review-ja")
        try tapReachable(approve, in: app)
        try requireVisible(all["review.approved"])
        XCTAssertFalse(approve.exists || decline.exists)
        capture(app, "review-approved-ja")
        try tapReachable(close, in: app)
        let records = try await get(requests, as: fixture["guest"]) as? [[String: Any]]
        XCTAssertEqual(records?.count, 2)
        XCTAssertEqual(records?.first { ($0["id"] as? Int) == nextID }?["status"] as? String, "approved")
        XCTAssertEqual(records?.first { ($0["id"] as? Int) == id }?["status"] as? String, "declined")
        let host = try await get(path + "/me/penalty-status", as: fixture["host"]) as? [String: Any]
        XCTAssertEqual(host?["penalty_status"] as? String, "completed")
        try tapReachable(next, in: app)
        try requireVisible(all["review.approved"])
        XCTAssertFalse(approve.exists || decline.exists)
    }

    @MainActor
    private func assertCount(_ app: XCUIApplication, _ pending: Int, unread: Int = 0,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let target = NSPredicate(format: "identifier == %@ AND value == %@", "home.requests",
                                 "\(pending) pending, \(unread) unread")
        try requireVisible(app.buttons.matching(target).firstMatch, timeout: 8, file: file, line: line)
    }

    @MainActor
    private func retainInvitation(_ app: XCUIApplication, _ fixture: [String: String]) throws {
        try tapReachable(app.buttons["plans.enterCode"], in: app)
        try enterInvitation(app, fixture: fixture)
        try assertInvitationPreview(app, fixture: fixture)
        try tapReachable(app.buttons["plan.cancel"], in: app)
        XCTAssertTrue(app.buttons["plan.join"].waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testInboxRetainsOnlyRevalidatedInvitations() async throws {
        try await waitForServer()
        let response = try await get("fixture")
        let data = try XCTUnwrap(response as? [String: String])
        let path = "api/plans/" + data["id"]!
        try await mutate(path + "/share", as: data["host"], method: "PUT", body: ["friends_only": false])
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: data)
        try retainInvitation(app, data)
        try assertCount(app, 1)
        try await mutate("fixture/fail-inbox/preview", as: data["guest"])
        let bell = app.buttons["home.requests"]
        try tapReachable(bell, in: app)
        let row = app.buttons["inbox.invitation." + data["id"]!]
        try requireVisible(row)
        XCTAssertTrue(row.label.contains(data["title"]!))
        XCTAssertFalse(app.maps.firstMatch.exists)
        capture(app, "inbox-preview")
        try tapReachable(row, in: app)
        try requireVisible(app.buttons["plan.retry"])
        XCTAssertFalse(app.buttons["plan.join"].exists || app.maps.firstMatch.exists)
        try tapReachable(app.buttons["plan.retry"], in: app)
        try assertInvitationPreview(app, fixture: data)
        let stillPending = try await get("api/plans/arrival-reminders", as: data["guest"])
        XCTAssertEqual((stillPending as? [Any])?.count, 0)
        try tapReachable(app.buttons["plan.dismiss"], in: app)
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        try requireVisible(app.staticTexts["inbox.empty"])
        app.navigationBars.buttons.firstMatch.tap()
        try assertCount(app, 0)
        try retainInvitation(app, data)
        try assertCount(app, 1)
        app.terminate()
        app.launchJourney(fresh: false)
        try requireVisible(bell)
        try assertCount(app, 0)
        try retainInvitation(app, data)
        try assertCount(app, 1)
        try await mutate(path + "/share", as: data["host"], method: "PUT", body: ["action": "revoke"])
        try tapReachable(bell, in: app)
        try tapReachable(row, in: app)
        try requireVisible(app.buttons["plan.newCode"])
        XCTAssertFalse(app.buttons["plan.join"].exists || app.buttons["plan.retry"].exists)
        app.buttons["plan.cancel"].tap()
        try requireVisible(app.staticTexts["inbox.empty"])
        XCTAssertFalse(row.exists)
        app.navigationBars.buttons.firstMatch.tap()
        try assertCount(app, 0)
    }

    @MainActor
    func testInboxSeparatesMessagesFriendsAndProof() async throws {
        try await waitForServer()
        let seed = try await get("fixture/member")
        let fixture = try XCTUnwrap(seed as? [String: String])
        let guest = fixture["guest"]
        let host = fixture["host"]
        let guestID = try XCTUnwrap(Int(fixture["guestId"]!))
        let requestPath = "api/friends/friend-invites"
        try await mutate(requestPath, as: host, body: ["receiver_id": guestID])
        let sent = try await get(requestPath + "/sent", as: host) as? [[String: Any]]
        let request = try XCTUnwrap(sent?.first?["id"] as? Int)
        let messages = "api/notifications/notifications"
        try await mutate(messages, as: guest, body: ["user_id": guestID, "title": "Account message", "content": "Welcome"])
        let records = try await get(messages, as: guest) as? [[String: Any]]
        let messageID = try XCTUnwrap(records?.first?["id"] as? Int)
        try await mutate("fixture/" + fixture["id"]! + "/expire")
        let id = try await submitProof(fixture, image: false)
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        let bell = app.buttons["home.requests"]
        try assertCount(app, 2, unread: 1)
        try await mutate("fixture/fail-inbox/messages", as: guest)
        try tapReachable(bell, in: app)
        let review = app.buttons["inbox.review.\(id)"]
        try requireVisible(review)
        XCTAssertTrue(review.label.contains(fixture["title"]!))
        XCTAssertTrue(app.buttons["friend.accept"].exists)
        try tapReachable(app.buttons["inbox.retryMessages"], in: app)
        let read = app.buttons["inbox.read.\(messageID)"]
        try requireVisible(read)
        XCTAssertEqual(app.staticTexts["Account message"].label, "Account message")
        capture(app, "inbox-en")
        try tapReachable(review, in: app)
        try requireVisible(app.buttons["review.approve"])
        XCTAssertEqual(app.staticTexts["review.comment"].label, "Receipt confirmed")
        capture(app, "inbox-review-en")
        try tapReachable(app.buttons["review.approve"], in: app)
        try requireVisible(app.staticTexts["review.approved"])
        try tapReachable(app.buttons["review.close"], in: app)
        XCTAssertTrue(review.waitForNonExistence(timeout: 8))
        app.navigationBars.buttons.firstMatch.tap()
        try assertCount(app, 1, unread: 1)
        try tapReachable(bell, in: app)
        try tapReachable(read, in: app)
        XCTAssertTrue(read.waitForNonExistence(timeout: 5))
        let peer = app.buttons["friend.profile." + fixture["hostId"]!]
        try tapReachable(peer, in: app)
        try requireVisible(app.buttons["friend.decline"])
        XCTAssertFalse(app.buttons["friend.send"].exists)
        assertNoPrivateProfileData(app)
        capture(app, "friend-incoming")
        try await mutate("fixture/fail-inbox/decline/\(request)", as: guest)
        try tapReachable(app.buttons["friend.decline"], in: app)
        try requireVisible(app.staticTexts["friend.error"])
        XCTAssertTrue(app.buttons["friend.accept"].isEnabled)
        try await mutate("fixture/fail-inbox/accept/\(request)", as: guest)
        try tapReachable(app.buttons["friend.accept"], in: app)
        try requireVisible(app.buttons["friend.remove"])
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["friend.decline"].waitForNonExistence(timeout: 5))
        try requireVisible(app.staticTexts["inbox.empty"])
        try tapReachable(app.buttons["inbox.delete.\(messageID)"], in: app)
        try tapReachable(app.buttons["inbox.confirmDelete"], in: app)
        XCTAssertTrue(app.staticTexts["Account message"].waitForNonExistence(timeout: 5))
        let remaining = try await get(messages, as: guest) as? [Any]
        XCTAssertEqual(remaining?.count, 0)
        app.navigationBars.buttons.firstMatch.tap()
        try assertCount(app, 0)
        let pending = try await get(requestPath + "/received", as: guest)
        XCTAssertEqual((pending as? [Any])?.count, 0)
        let status = try await get("api/plans/" + fixture["id"]! + "/me/penalty-status", as: host)
        XCTAssertEqual((status as? [String: Any])?["penalty_status"] as? String, "completed")
    }

    @MainActor
    func testFindPeopleAndRefreshFriendship() async throws {
        try await waitForServer()
        let seed = try await get("fixture/member")
        let fixture = try XCTUnwrap(seed as? [String: String])
        let owner = try await get("api/users/me", as: fixture["host"]) as? [String: Any]
        let username = try XCTUnwrap(owner?["username"] as? String)
        let id = fixture["hostId"]!
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        try tapReachable(app.buttons["home.summary"], in: app)
        try tapReachable(app.buttons["profile.friends"], in: app)
        try requireVisible(app.staticTexts["friends.empty"])
        XCTAssertLessThan(app.buttons["friends.search"].frame.maxY, app.staticTexts["friends.empty"].frame.minY)
        capture(app, "friends-empty")
        try tapReachable(app.buttons["friends.search"], in: app)
        let field = app.textFields["people.query"]
        try requireVisible(field)
        XCTAssertGreaterThanOrEqual(field.frame.height, 44)
        XCTAssertEqual(field.label, "Name or username")
        try requireVisible(app.staticTexts["people.start"])
        capture(app, "people-start")
        field.tap()
        field.typeText(username + "missing\n")
        try requireVisible(app.staticTexts["people.none"])
        capture(app, "people-none")
        let peer = app.buttons["friend.profile." + id]
        XCTAssertFalse(peer.exists)
        let clear = app.buttons["people.clear"]
        try tapReachable(clear, in: app)
        try await mutate("fixture/fail-inbox/search", as: fixture["guest"])
        field.tap()
        field.typeText(username + "\n")
        try tapReachable(app.buttons["people.retry"], in: app)
        try requireVisible(peer)
        XCTAssertTrue(peer.label.contains(username))
        assertNoPrivateProfileData(app)
        capture(app, "people-found")
        try tapReachable(peer, in: app)
        try tapReachable(app.buttons["friend.send"], in: app)
        try requireVisible(app.staticTexts["friend.requested"])
        XCTAssertFalse(app.buttons["friend.send"].exists || app.buttons["friend.remove"].exists)
        XCTAssertEqual(app.staticTexts["friend.requested"].frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertLessThan(app.staticTexts["profile.name"].frame.minX, 150)
        capture(app, "friend-requested")
        let path = "api/friends/friend-invites"
        let requests = try await get(path + "/received", as: fixture["host"]) as? [[String: Any]]
        XCTAssertEqual(requests?.count, 1)
        let request = try XCTUnwrap(requests?.first?["id"] as? Int)
        XCUIDevice.shared.press(.home)
        try await mutate(path + "/\(request)/accept", as: fixture["host"])
        app.activate()
        try requireVisible(app.buttons["friend.remove"])
        XCTAssertFalse(app.staticTexts["friend.requested"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        try tapReachable(clear, in: app)
        XCTAssertFalse(peer.exists)
        app.navigationBars.buttons.firstMatch.tap()
        try requireVisible(peer)
        capture(app, "friends-filled")
        try tapReachable(peer, in: app)
        try tapReachable(app.buttons["friend.remove"], in: app)
        try requireVisible(app.buttons["friend.send"])
        for actor in [fixture["guest"], fixture["host"]] {
            let records = try await get("api/friends/list", as: actor)
            XCTAssertEqual((records as? [Any])?.count, 0)
        }
    }

    @MainActor
    func testInboxCheckInReturnsToConsentAndExpires() async throws {
        try await waitForServer()
        let response = try await get("fixture/member")
        let fixture = try XCTUnwrap(response as? [String: String])
        let clock = "fixture/" + fixture["id"]!
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        XCUIDevice.shared.press(.home)
        try await mutate(clock + "/schedule")
        app.activate()
        let confirm = app.buttons["arrival.confirm"]
        try requireVisible(confirm, timeout: 25)
        app.buttons["arrival.decline"].tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        try assertCount(app, 1)
        try tapReachable(app.buttons["home.requests"], in: app)
        let row = app.buttons["inbox.arrival." + fixture["id"]!]
        try requireVisible(row)
        XCTAssertTrue(row.label.contains(fixture["title"]!))
        capture(app, "inbox-check-in")
        try tapReachable(row, in: app)
        try requireVisible(confirm)
        XCTAssertTrue(confirm.isHittable)
        app.buttons["arrival.decline"].tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        try await mutate(clock + "/expire")
        app.activate()
        try requireVisible(app.staticTexts["inbox.empty"])
        XCTAssertFalse(row.exists || confirm.exists)
        app.navigationBars.buttons.firstMatch.tap()
        try assertCount(app, 0)
        let counts = try await get(clock + "/submissions") as? [String: Int]
        XCTAssertEqual(counts?["count"], 0)
    }

    @MainActor
    func testRequestsRetryEmptyAndSearchInJapanese() async throws {
        try await waitForServer()
        let seed = try await get("fixture/member")
        let fixture = try XCTUnwrap(seed as? [String: String])
        let guest = fixture["guest"]
        let host = fixture["host"]
        let guestID = try XCTUnwrap(Int(fixture["guestId"]!))
        let id = fixture["hostId"]!
        let owner = try await get("api/users/me", as: host) as? [String: Any]
        let username = try XCTUnwrap(owner?["username"] as? String)
        let path = "api/friends/friend-invites"
        try await mutate(path, as: host, body: ["receiver_id": guestID])
        let messages = "api/notifications/notifications"
        for title in ["アカウントのお知らせ", "お知らせ"] {
            try await mutate(messages, as: guest, body: ["user_id": guestID, "title": title, "content": "こんにちは"])
        }
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        try assertCount(app, 1, unread: 2)
        app.terminate()
        app.launchJourney(fresh: false, language: "ja", contentSize: .extraExtraExtraLarge)
        let bell = app.buttons["home.requests"]
        try requireVisible(bell)
        let badge = NSPredicate(format: "identifier == %@ AND value == %@", "home.requests", "対応待ち1件、未読2件")
        try requireVisible(app.buttons.matching(badge).firstMatch)
        try await mutate("fixture/fail-inbox/requests", as: guest)
        try tapReachable(bell, in: app)
        let retry = app.buttons["inbox.retryFriends"]
        try requireVisible(retry)
        XCTAssertFalse(app.buttons["friend.accept"].isEnabled)
        capture(app, "inbox-retry-ja")
        try tapReachable(retry, in: app)
        XCTAssertTrue(retry.waitForNonExistence(timeout: 8))
        let accept = app.buttons["friend.accept"]
        try requireVisible(accept)
        XCTAssertTrue(accept.isEnabled)
        XCTAssertGreaterThanOrEqual(accept.frame.height, 44)
        XCTAssertFalse(accept.frame.intersects(app.buttons["friend.decline"].frame))
        capture(app, "inbox-ja")
        try tapReachable(app.buttons["inbox.readAll"], in: app)
        XCTAssertTrue(app.buttons["inbox.readAll"].waitForNonExistence(timeout: 5))
        let count = try await get(messages + "/unread-count", as: guest) as? [String: Int]
        XCTAssertEqual(count?["unread_count"], 0)
        try tapReachable(app.buttons["inbox.requests"], in: app)
        try requireVisible(accept)
        try tapReachable(app.buttons["friend.decline"], in: app)
        try requireVisible(app.staticTexts["requests.empty"])
        capture(app, "requests-empty-ja")
        app.navigationBars.buttons.firstMatch.tap()
        try requireVisible(app.staticTexts["inbox.empty"])
        app.navigationBars.buttons.firstMatch.tap()
        try tapReachable(app.buttons["home.summary"], in: app)
        try tapReachable(app.buttons["profile.search"], in: app)
        let field = app.textFields["people.query"]
        try requireVisible(field)
        capture(app, "search-ja")
        field.tap()
        field.typeText(username + "\n")
        let send = app.buttons["people.send." + id]
        try requireVisible(send)
        XCTAssertGreaterThanOrEqual(send.frame.width, 44)
        XCTAssertGreaterThanOrEqual(send.frame.height, 44)
        try tapReachable(send, in: app)
        XCTAssertTrue(send.waitForNonExistence(timeout: 5))
        try requireVisible(app.buttons["friend.profile." + id])
        capture(app, "search-requested-ja")
        let requests = try await get(path + "/received", as: host)
        XCTAssertEqual((requests as? [Any])?.count, 1)
    }

    @MainActor
    func testInboxExpiryAndJoinRemoveOnlyTheirOwnPreview() async throws {
        try await waitForServer()
        let first = try await get("fixture")
        let second = try await get("fixture")
        let expiring = try XCTUnwrap(first as? [String: String])
        let future = try XCTUnwrap(second as? [String: String])
        for data in [expiring, future] {
            try await mutate(data["path"]! + "/share", as: data["host"], method: "PUT",
                             body: ["friends_only": false])
        }
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: expiring)
        try retainInvitation(app, expiring)
        try retainInvitation(app, future)
        try assertCount(app, 2)
        let bell = app.buttons["home.requests"]
        try tapReachable(bell, in: app)
        let early = app.buttons["inbox.invitation." + expiring["id"]!]
        let later = app.buttons["inbox.invitation." + future["id"]!]
        try requireVisible(early)
        try requireVisible(later)
        try await mutate("fixture/" + expiring["id"]! + "/schedule")
        try tapReachable(early, in: app)
        try requireVisible(app.buttons["plan.join"])
        try tapReachable(app.buttons["plan.cancel"], in: app)
        XCTAssertTrue(early.waitForNonExistence(timeout: 18))
        try requireVisible(later)
        app.navigationBars.buttons.firstMatch.tap()
        try assertCount(app, 1)
        try tapReachable(bell, in: app)
        try tapReachable(later, in: app)
        try assertInvitationPreview(app, fixture: future)
        let guest = expiring["guest"]
        let before = try await get("api/plans/arrival-reminders", as: guest)
        XCTAssertEqual((before as? [Any])?.count, 0)
        try tapReachable(app.buttons["plan.join"], in: app)
        try requireVisible(app.buttons["plan.route"])
        let detail = try await get(future["path"]!, as: guest) as? [String: Any]
        let participants = try XCTUnwrap(detail?["participants"] as? [[String: Any]])
        XCTAssertEqual(participants.count, 2)
        XCTAssertEqual(participants.filter { $0["id"] as? Int == Int(expiring["guestId"]!) }.count, 1)
        app.navigationBars.buttons.firstMatch.tap()
        if app.buttons["inbox.requests"].waitForExistence(timeout: 2) {
            try requireVisible(app.staticTexts["inbox.empty"])
            app.navigationBars.buttons.firstMatch.tap()
        }
        try assertCount(app, 0)
        try tapReachable(bell, in: app)
        try requireVisible(app.staticTexts["inbox.empty"])
        XCTAssertFalse(later.exists || early.exists)
    }

    @MainActor
    private func accountMenu(_ app: XCUIApplication) throws {
        try tapReachable(app.buttons["home.account"], in: app)
        try requireVisible(app.buttons["account.close"])
        for name in ["close", "photo", "profile", "search", "settings"] {
            let control = app.buttons["account." + name]
            XCTAssertGreaterThanOrEqual(control.frame.height, 44)
            XCTAssertGreaterThanOrEqual(control.frame.width, 44)
        }
        XCTAssertFalse(app.buttons["plans.create"].exists)
    }

    @MainActor
    func testAccountPhotoCancelAndDeleteRecovery() async throws {
        try await waitForServer()
        let seed = try await get("fixture/profile")
        let fixture = try XCTUnwrap(seed as? [String: String])
        let guest = fixture["guest"]
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        try accountMenu(app)
        capture(app, "drawer")
        try tapReachable(app.buttons["account.photo"], in: app)
        let save = app.buttons["photo.save"]
        try requireVisible(save)
        XCTAssertFalse(save.isEnabled)
        capture(app, "drawer-photo")
        try tapReachable(app.buttons["photo.choose"], in: app)
        try cancelPhotoPicker(app)
        try requireVisible(save)
        XCTAssertFalse(save.isEnabled)
        try tapReachable(app.buttons["photo.close"], in: app)
        try tapReachable(app.buttons["account.close"], in: app)
        try tapReachable(app.buttons["home.summary"], in: app)
        try requireVisible(app.buttons["profile.photo"])
        XCTAssertFalse(app.buttons["user.menu"].exists)
        try tapReachable(app.buttons["profile.photo"], in: app)
        try tapReachable(app.buttons["photo.close"], in: app)
        try tapReachable(app.buttons["profile.settings"], in: app)
        let remove = app.buttons["settings.delete"]
        try requireVisible(remove)
        try requireVisible(app.descendants(matching: .any)["settings.version"])
        capture(app, "settings")
        try tapReachable(remove, in: app)
        try tapReachable(app.sheets.buttons["Cancel"], in: app)
        let before = try await get("api/users/me", as: guest) as? [String: Any]
        XCTAssertEqual(before?["display_name"] as? String, "blair")
        XCTAssertNil(before?["profile_image_url"] as? String)
        try await mutate("fixture/fail-account/delete", as: guest)
        try tapReachable(remove, in: app)
        try tapReachable(app.sheets.buttons["Delete"], in: app)
        try requireVisible(app.alerts["Deletion error"])
        capture(app, "delete-error")
        app.alerts.buttons["OK"].tap()
        try tapReachable(remove, in: app)
        try tapReachable(app.sheets.buttons["Delete"], in: app)
        let welcome = app.buttons["auth.login"]
        try requireVisible(welcome)
        let friends = try await get("api/friends/list", as: fixture["host"]) as? [Any]
        XCTAssertEqual(friends?.count, 0)
        app.terminate()
        app.launchJourney(fresh: false)
        try requireVisible(welcome)
        XCTAssertFalse(remove.exists || app.buttons["profile.photo"].exists)
    }

    @MainActor
    private func sendReport(_ app: XCUIApplication, reason: String, repeatReport: Bool = false) throws {
        let row = app.buttons["report.reason." + reason]
        try tapReachable(row, in: app)
        XCTAssertTrue(row.isSelected)
        try tapReachable(app.buttons["report.submit"], in: app)
        let alert = app.alerts[repeatReport ? "Already reported" : "Report submitted"]
        try requireVisible(alert)
        try tapReachable(alert.buttons["OK"], in: app)
        XCTAssertTrue(row.waitForNonExistence(timeout: 6))
    }

    @MainActor
    func testReportPlanAndProof() async throws {
        try await waitForServer()
        let seed = try await get("fixture/member")
        let fixture = try XCTUnwrap(seed as? [String: String])
        let guest = fixture["guest"]
        try await mutate("fixture/" + fixture["id"]! + "/expire")
        let id = try await submitProof(fixture, image: false)
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        try openPast(app, fixture: fixture)
        try tapReachable(app.buttons["plan.options"], in: app)
        try tapReachable(app.buttons["plan.report"], in: app)
        try requireVisible(app.buttons["report.close"])
        XCTAssertTrue(app.buttons["report.reason.inappropriate"].isSelected)
        capture(app, "report-plan")
        try tapReachable(app.buttons["report.close"], in: app)
        let history = "api/moderation/reports/my-reports"
        let before = try await get(history, as: guest) as? [Any]
        XCTAssertEqual(before?.count, 0)
        try tapReachable(app.buttons["plan.options"], in: app)
        try tapReachable(app.buttons["plan.report"], in: app)
        let details = app.descendants(matching: .any)["report.details"]
        try tapReachable(details, in: app)
        details.typeText("Incorrect details")
        try tapReachable(app.buttons["report.keyboardDone"], in: app)
        try await mutate("fixture/fail-account/report", as: guest)
        try tapReachable(app.buttons["report.submit"], in: app)
        try requireVisible(app.alerts["Report not sent"])
        app.alerts.buttons["OK"].tap()
        XCTAssertEqual(details.value as? String, "Incorrect details")
        try sendReport(app, reason: "other")
        try tapReachable(app.buttons["plan.options"], in: app)
        try tapReachable(app.buttons["plan.report"], in: app)
        try sendReport(app, reason: "spam", repeatReport: true)
        try tapReachable(app.buttons["penalty.request.\(id)"], in: app)
        try tapReachable(app.buttons["review.report"], in: app)
        try requireVisible(app.buttons["report.submit"])
        capture(app, "report-proof")
        try sendReport(app, reason: "harassment")
        try requireVisible(app.buttons["review.approve"])
        let reports = try await get(history, as: guest) as? [[String: Any]]
        XCTAssertEqual(reports?.count, 2)
        let plan = reports?.first { $0["content_type"] as? String == "plan" }
        XCTAssertEqual(plan?["reason"] as? String, "other")
        XCTAssertEqual(plan?["description"] as? String, "Incorrect details")
        XCTAssertEqual(plan?["reported_user_id"] as? Int, Int(fixture["hostId"]!))
        let proof = reports?.first { $0["content_type"] as? String == "penalty_request" }
        XCTAssertEqual(proof?["reason"] as? String, "harassment")
        XCTAssertEqual(proof?["content_id"] as? Int, id)
        let other = try await get(history, as: fixture["host"]) as? [Any]
        XCTAssertEqual(other?.count, 0)
    }

    @MainActor
    func testReportBlockAndUnblock() async throws {
        try await waitForServer()
        let seed = try await get("fixture/member")
        let fixture = try XCTUnwrap(seed as? [String: String])
        let guest = fixture["guest"]
        try await mutate("api/friends/friend-invites", as: fixture["host"],
                         body: ["receiver_id": try XCTUnwrap(Int(fixture["guestId"]!))])
        try await mutate("fixture/" + fixture["id"]! + "/expire")
        let id = try await submitProof(fixture, image: false)
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        try assertCount(app, 2)
        try tapReachable(app.buttons["home.requests"], in: app)
        let review = app.buttons["inbox.review.\(id)"]
        try requireVisible(review)
        let hostID = fixture["hostId"]!
        try tapReachable(app.buttons["friend.profile." + hostID], in: app)
        try requireVisible(app.buttons["friend.accept"])
        assertNoPrivateProfileData(app)
        XCTAssertFalse(app.buttons["profile.photo"].exists || app.buttons["profile.settings"].exists)
        let options = app.buttons["user.menu"]
        try tapReachable(options, in: app)
        try requireVisible(app.buttons["user.report"])
        capture(app, "profile-options")
        try tapReachable(app.buttons["user.report"], in: app)
        try sendReport(app, reason: "hate_speech")
        let results = try await get("api/moderation/reports/my-reports", as: guest) as? [[String: Any]]
        XCTAssertEqual(results?.first?["content_type"] as? String, "user_profile")
        XCTAssertEqual(results?.first?["reported_user_id"] as? Int, Int(hostID))
        func block(_ confirm: Bool) throws {
            try tapReachable(options, in: app)
            try tapReachable(app.buttons["user.block"], in: app)
            try tapReachable(app.sheets.buttons[confirm ? "Block" : "Cancel"], in: app)
        }
        try block(false)
        try requireVisible(app.buttons["friend.accept"])
        try await mutate("fixture/fail-account/block", as: guest)
        try block(true)
        try requireVisible(app.alerts["Couldn’t block this person"])
        app.alerts.buttons["OK"].tap()
        try block(true)
        try requireVisible(app.buttons["profile.unblock"])
        XCTAssertFalse(app.buttons["friend.send"].exists || app.buttons["friend.accept"].exists)
        assertNoPrivateProfileData(app)
        capture(app, "profile-blocked")
        app.navigationBars.buttons.firstMatch.tap()
        try requireVisible(app.staticTexts["inbox.empty"])
        XCTAssertFalse(review.exists || app.buttons["friend.accept"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        try assertCount(app, 0)
        let status = try await get("api/plans/" + fixture["id"]! + "/me/penalty-status", as: fixture["host"])
        XCTAssertEqual((status as? [String: Any])?["penalty_status"] as? String, "completed")
        app.terminate()
        app.launchJourney(fresh: false)
        try accountMenu(app)
        try tapReachable(app.buttons["account.settings"], in: app)
        try tapReachable(app.buttons["settings.blocked"], in: app)
        let unblock = app.buttons["blocked.unblock." + hostID]
        try requireVisible(unblock)
        assertNoPrivateProfileData(app)
        capture(app, "blocked-people")
        try await mutate("fixture/fail-account/unblock/" + hostID, as: guest)
        try tapReachable(unblock, in: app)
        try requireVisible(app.alerts["Couldn’t unblock this person"])
        app.alerts.buttons["OK"].tap()
        try tapReachable(unblock, in: app)
        try requireVisible(app.staticTexts["blocked.empty"])
        let rows = try await get("api/moderation/blocked-users", as: guest) as? [Any]
        XCTAssertEqual(rows?.count, 0)
        app.navigationBars.buttons.firstMatch.tap()
        try tapReachable(app.buttons["settings.reports"], in: app)
        try requireVisible(app.staticTexts["Hate speech"])
        capture(app, "report-history")
    }

    @MainActor
    private func addPortrait(as actor: String?) async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 70, height: 70)).image { canvas in
            UIColor.systemTeal.setFill()
            canvas.fill(CGRect(x: 0, y: 0, width: 70, height: 70))
            UIColor.white.setFill()
            canvas.cgContext.fillEllipse(in: CGRect(x: 20, y: 20, width: 30, height: 30))
        }
        let boundary = UUID().uuidString
        var request = URLRequest(url: base.appendingPathComponent("api/users/profile-image"))
        request.httpMethod = "POST"
        request.setValue(actor, forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var form = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"avatar.png\"\r\nContent-Type: image/png\r\n\r\n".utf8)
        form.append(try XCTUnwrap(image.pngData()))
        form.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let (_, response) = try await URLSession.shared.upload(for: request, from: form)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    @MainActor
    func testLogoutFailureAndSessionSwitch() async throws {
        try await waitForServer()
        let member = try await get("fixture/member"), second = try await get("fixture")
        let b = try XCTUnwrap(member as? [String: String])
        let c = try XCTUnwrap(second as? [String: String])
        let guest = b["guest"]
        try await addPortrait(as: guest)
        try await mutate("fixture/" + b["id"]! + "/expire")
        let request = try await submitProof(b, image: true)
        try await mutate("api/notifications/notifications", as: guest,
                         body: ["user_id": try XCTUnwrap(Int(b["guestId"]!)), "title": "First session", "content": "Example"])
        try await mutate("api/plans/" + c["id"]! + "/share", as: c["host"],
                         method: "PUT", body: ["friends_only": false])
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: b)
        try retainInvitation(app, c)
        try assertCount(app, 2, unread: 1)
        try tapReachable(app.buttons["home.requests"], in: app)
        let review = app.buttons["inbox.review.\(request)"]
        try tapReachable(review, in: app)
        try requireVisible(app.buttons["review.approve"])
        try tapReachable(app.buttons["review.close"], in: app)
        try requireVisible(review)
        app.navigationBars.buttons.firstMatch.tap()
        try accountMenu(app)
        let photo = app.buttons["account.photo"]
        XCTAssertEqual(photo.value as? String, "Profile photo")
        capture(app, "drawer-with-photo")
        try tapReachable(app.buttons["account.settings"], in: app)
        let logout = app.buttons["settings.logout"]
        try await mutate("fixture/fail-account/logout", as: guest)
        try tapReachable(logout, in: app)
        try tapReachable(app.sheets.buttons["Log Out"], in: app)
        try requireVisible(app.alerts["Couldn’t log out"])
        app.alerts.buttons["OK"].tap()
        try tapReachable(logout, in: app)
        try tapReachable(app.sheets.buttons["Log Out"], in: app)
        try requireVisible(app.buttons["auth.login"])
        XCTAssertFalse(app.buttons["plan.join"].exists || logout.exists)
        try submitCredentials(app, fixture: c)
        try requireVisible(app.staticTexts["schedule.empty"])
        try assertCount(app, 0)
        XCTAssertFalse(app.maps.firstMatch.exists || app.buttons["arrival.confirm"].exists)
        XCTAssertFalse(app.buttons["review.approve"].exists || app.buttons["plan.join"].exists)
        try tapReachable(app.buttons["home.requests"], in: app)
        try requireVisible(app.staticTexts["inbox.empty"])
        XCTAssertFalse(review.exists || app.staticTexts["First session"].exists)
        XCTAssertFalse(app.buttons["inbox.invitation." + c["id"]!].exists)
        app.navigationBars.buttons.firstMatch.tap()
        try accountMenu(app)
        XCTAssertEqual(photo.value as? String, "Initials")
        XCTAssertFalse(app.staticTexts["@" + b["email"]!.components(separatedBy: "@")[0]].exists)
        capture(app, "switched-account")
        try tapReachable(app.buttons["account.close"], in: app)
        try tapReachable(app.buttons["schedule.past"], in: app)
        XCTAssertFalse(app.buttons["schedule.row." + b["id"]!].exists)
        try tapReachable(app.buttons["plans.create"], in: app)
        try tapReachable(app.buttons["editor.location"], in: app)
        try requireVisible(app.staticTexts["history.empty"])
        XCTAssertFalse(app.buttons["history." + b["id"]!].exists)
        app.terminate()
        app.launchJourney(fresh: false, language: "ja", contentSize: .extraExtraExtraLarge)
        try requireVisible(app.staticTexts["schedule.empty"])
        try accountMenu(app)
        capture(app, "drawer-ja")
        try tapReachable(photo, in: app)
        try requireVisible(app.buttons["photo.choose"])
        XCTAssertEqual(app.buttons["photo.save"].label, "保存")
        capture(app, "drawer-photo-ja")
        try tapReachable(app.buttons["photo.close"], in: app)
        try tapReachable(app.buttons["account.settings"], in: app)
        try requireVisible(logout)
        XCTAssertTrue(logout.label.contains("ログアウト"))
        XCTAssertTrue(app.buttons["settings.blocked"].label.contains("ブロック"))
        capture(app, "settings-ja")
    }

    @MainActor
    func testFilteredPlanDraftCanBeCorrected() async throws {
        try await waitForServer()
        let seed = try await get("fixture/schedule")
        let data = try XCTUnwrap(seed as? [String: String])
        let path = "api/plans/" + data["day2"]!
        let record = try await get(path, as: data["guest"]) as? [String: Any]
        let original = try XCTUnwrap(record?["title"] as? String)
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: data)
        try tapReachable(app.buttons["schedule.row." + data["day2"]!], in: app)
        try tapReachable(app.buttons["plan.edit"], in: app)
        let title = app.textFields["editor.title"]
        let submit = app.buttons["editor.submit"]
        try tapReachable(title, in: app)
        let suffix = " shit"
        title.typeText(suffix + "\n")
        try tapReachable(submit, in: app)
        let error = app.descendants(matching: .any)["editor.saveError"]
        try requireVisible(error)
        XCTAssertTrue(error.label.contains("plan name"))
        XCTAssertEqual(title.value as? String, original + suffix)
        XCTAssertTrue(submit.isEnabled)
        let unchanged = try await get(path, as: data["guest"]) as? [String: Any]
        XCTAssertEqual(unchanged?["title"] as? String, original)
        // Correct the rejected suffix with the keyboard. A long press can
        // move the insertion point without showing the system edit menu.
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: suffix.count))
        XCTAssertEqual(title.value as? String, original)
        title.typeText(" today\n")
        XCTAssertEqual(title.value as? String, original + " today")
        try tapReachable(submit, in: app)
        try requireVisible(app.buttons["plan.edit"])
        let updated = try await get(path, as: data["guest"]) as? [String: Any]
        XCTAssertEqual(updated?["title"] as? String, original + " today")
    }

    @MainActor
    func testUnavailableProfileDoesNotOfferContact() async throws {
        try await waitForServer()
        let seed = try await get("fixture/profile")
        let data = try XCTUnwrap(seed as? [String: String])
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: data)
        try tapReachable(app.buttons["home.summary"], in: app)
        try tapReachable(app.buttons["profile.friends"], in: app)
        let peer = app.buttons["friend.profile." + data["hostId"]!]
        try requireVisible(peer)
        try await mutate("api/users/me", as: data["host"], method: "DELETE")
        try tapReachable(peer, in: app)
        try requireVisible(app.staticTexts["profile.unavailable"])
        XCTAssertFalse(app.staticTexts["profile.name"].exists)
        XCTAssertFalse(app.buttons["user.menu"].exists || app.buttons["friend.remove"].exists)
        XCTAssertFalse(app.buttons["friend.send"].exists || app.buttons["profile.unblock"].exists)
        assertNoPrivateProfileData(app)
        capture(app, "profile-unavailable")
    }

    @MainActor
    func testBlockFromSearchRemovesOnlyIneligibleInvitations() async throws {
        try await waitForServer()
        let first = try await get("fixture"), second = try await get("fixture")
        let data = try XCTUnwrap(first as? [String: String])
        let other = try XCTUnwrap(second as? [String: String])
        let host = try await get("api/users/me", as: data["host"]) as? [String: Any]
        let peer = try XCTUnwrap(host?["id"] as? Int)
        let username = try XCTUnwrap(host?["username"] as? String)
        for invite in [data, other] {
            try await mutate("api/plans/" + invite["id"]! + "/share", as: invite["host"],
                             method: "PUT", body: ["friends_only": false])
        }
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: data)
        try retainInvitation(app, data)
        try retainInvitation(app, other)
        try assertCount(app, 2)
        try accountMenu(app)
        try tapReachable(app.buttons["account.search"], in: app)
        let field = app.textFields["people.query"]
        try tapReachable(field, in: app)
        field.typeText(username + "\n")
        let match = app.buttons["friend.profile.\(peer)"]
        try tapReachable(match, in: app)
        try requireVisible(app.buttons["friend.send"])
        try tapReachable(app.buttons["user.menu"], in: app)
        try tapReachable(app.buttons["user.block"], in: app)
        try tapReachable(app.sheets.buttons["Block"], in: app)
        try requireVisible(app.buttons["profile.unblock"])
        app.navigationBars.buttons.firstMatch.tap()
        try requireVisible(app.staticTexts["people.none"])
        XCTAssertFalse(match.exists || app.buttons["people.send.\(peer)"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        try assertCount(app, 1)
        try tapReachable(app.buttons["home.requests"], in: app)
        try requireVisible(app.buttons["inbox.invitation." + other["id"]!])
        XCTAssertFalse(app.buttons["inbox.invitation." + data["id"]!].exists)
    }

    @MainActor
    private func switchAccount(_ app: XCUIApplication, to credentials: [String: String]) throws {
        try accountMenu(app)
        try tapReachable(app.buttons["account.settings"], in: app)
        try tapReachable(app.buttons["settings.logout"], in: app)
        try tapReachable(app.sheets.buttons["Log Out"], in: app)
        try requireVisible(app.buttons["auth.login"])
        XCTAssertFalse(app.buttons["home.summary"].exists || app.buttons["review.approve"].exists)
        try submitCredentials(app, fixture: credentials)
        try requireVisible(app.buttons["plans.enterCode"], timeout: 30)
    }

    /// Create from a real completed visit. Keep the share code in memory
    /// and compare rather than printing either pin in assertion failures.
    @MainActor
    private func repeatMeetup(_ app: XCUIApplication, visit: String, owner: String) async throws -> [String: String] {
        try tapReachable(app.buttons["plans.create"], in: app)
        let location = app.buttons["editor.location"]
        try tapReachable(location, in: app)
        let saved = app.buttons["history." + visit]
        try revealVisit(saved, in: app)
        try tapReachable(saved, in: app)
        XCTAssertTrue(saved.isSelected)
        try tapReachable(app.buttons["picker.use"], in: app)
        try requireVisible(location)
        XCTAssertTrue(location.label.contains("Park"))
        let title = app.textFields["editor.title"]
        try tapReachable(title, in: app)
        title.typeText("Return walk\n")
        try tapReachable(app.buttons["editor.addPenalty"], in: app)
        let penalty = app.textFields["editor.penalty"]
        try tapReachable(penalty, in: app)
        penalty.typeText("Coffee\n")
        let save = app.buttons["editor.submit"]
        try tapReachable(save, in: app)
        try tapReachable(app.buttons["created.close"], in: app)
        let edit = app.buttons["plan.edit"]
        try requireVisible(edit)
        let reminders = try await get("api/plans/arrival-reminders", as: owner) as? [[String: Any]]
        XCTAssertEqual(reminders?.count, 1)
        let id = try XCTUnwrap(reminders?.first?["plan_id"] as? Int)
        XCTAssertNotEqual(String(id), visit)
        try await assertSavedPlace(id, matches: visit, name: "Park", account: owner)
        edit.tap()
        try requireVisible(location)
        XCTAssertTrue(location.label.contains("Park"))
        try tapReachable(title, in: app)
        title.typeText(" together\n")
        try tapReachable(save, in: app)
        let revised = "Return walk together"
        try requireVisible(app.staticTexts[revised])
        let path = "api/plans/\(id)"
        let plan = try await get(path, as: owner) as? [String: Any]
        XCTAssertEqual(plan?["title"] as? String, revised)
        XCTAssertEqual((plan?["participants"] as? [Any])?.count, 1)
        XCTAssertEqual((plan?["penalties"] as? [[String: Any]])?.first?["content"] as? String, "Coffee")
        try await assertSavedPlace(id, matches: visit, name: "Park", account: owner)
        try tapReachable(app.buttons["plan.share"], in: app)
        try tapReachable(app.buttons["share.anyone"], in: app)
        XCTAssertTrue(app.buttons["share.anyone"].wait(for: \.isSelected, toEqual: true, timeout: 8))
        let access = try await get(path + "/share", as: owner) as? [String: Any]
        let code = try XCTUnwrap(access?["code"] as? String)
        XCTAssertTrue(code.count == 16 && app.staticTexts["share.code"].label == code)
        try tapReachable(app.buttons["share.done"], in: app)
        try requireVisible(edit)
        app.navigationBars.buttons.firstMatch.tap()
        let ticket = app.buttons["schedule.ticket"]
        try requireVisible(ticket)
        XCTAssertTrue(ticket.label.contains(revised))
        return ["id": String(id), "title": revised, "code": code, "hostName": "blair"]
    }

    @MainActor
    private func joinFromInboxAndRoute(_ app: XCUIApplication, invitation: [String: String], visitor: String) async throws {
        let id = try XCTUnwrap(invitation["id"])
        try retainInvitation(app, invitation)
        try assertCount(app, 1)
        try tapReachable(app.buttons["home.requests"], in: app)
        try tapReachable(app.buttons["inbox.invitation." + id], in: app)
        try assertInvitationPreview(app, fixture: invitation)
        let before = try await get("api/plans/arrival-reminders", as: visitor)
        XCTAssertEqual((before as? [Any])?.count, 0)
        try tapReachable(app.buttons["plan.join"], in: app)
        let route = app.buttons["plan.route"]
        try requireVisible(route)
        try requireVisible(app.buttons["plan.participants"])
        XCTAssertFalse(app.buttons["plan.edit"].exists || app.buttons["plan.share"].exists)
        XCTAssertTrue(app.buttons["plan.participants"].label.contains("blair"))
        let after = try await get("api/plans/arrival-reminders", as: visitor) as? [[String: Any]]
        XCTAssertEqual(after?.count, 1)
        XCTAssertEqual(after?.first?["plan_id"] as? Int, Int(id))
        try tapReachable(route, in: app)
        XCTAssertTrue(XCUIApplication(bundleIdentifier: "com.apple.Maps").wait(for: .runningForeground, timeout: 12))
        app.activate()
        try requireVisible(route)
        app.navigationBars.buttons.firstMatch.tap()
        if app.buttons["inbox.requests"].waitForExistence(timeout: 2) {
            try requireVisible(app.staticTexts["inbox.empty"])
            app.navigationBars.buttons.firstMatch.tap()
        }
        try assertCount(app, 0)
        try requireVisible(app.buttons["schedule.ticket"])
    }

    /// Exercise both identities in one simulator without requiring wall-clock
    /// timing or a GPS fix. The foreground consent and expiry transition have
    /// their own scheduled case.
    @MainActor
    func testCompleteMeetupFromSavedPinToPeerReview() async throws {
        try await waitForServer()
        let seed = try await get("fixture/member")
        let original = try XCTUnwrap(seed as? [String: String])
        let visit = try XCTUnwrap(original["id"])
        // The original guest hosts the return visit. The prior host joins it.
        let owner = try XCTUnwrap(original["guest"]), visitor = try XCTUnwrap(original["host"])
        let alex = try await get("api/users/me", as: visitor) as? [String: Any]
        let credentials = ["email": try XCTUnwrap(alex?["email"] as? String),
                           "password": try XCTUnwrap(original["password"])]
        let members = try ["guestId", "hostId"].map { try XCTUnwrap(Int(original[$0] ?? "")) }.sorted()
        // A synthetic pin with sub-six-decimal detail catches rounding and
        // fallback to the default coordinate.
        let pin: [String: Any] = ["name": "Park", "latitude": 1.12345643, "longitude": -1.23456782]
        try await mutate("api/plans/" + visit, as: visitor, method: "PUT", body: [
            "title": "First walk", "start_time": ISO8601DateFormatter().string(from: Date() + 3600),
            "penalty": NSNull(), "location": pin
        ])
        try await mutate("fixture/" + visit + "/expire")
        let first = try await get("api/plans/" + visit, as: owner) as? [String: Any]
        XCTAssertEqual(first?["status"] as? String, "completed")
        let place = try XCTUnwrap((first?["locations"] as? [[String: Any]])?.first)
        for key in ["latitude", "longitude"] {
            XCTAssertTrue(place[key] as? Double == pin[key] as? Double)
        }
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: original)
        try requireVisible(app.staticTexts["schedule.empty"])
        let repeatVisit = try await repeatMeetup(app, visit: visit, owner: owner)
        let id = try XCTUnwrap(repeatVisit["id"])
        let path = "api/plans/" + id
        let clock = "fixture/" + id
        try switchAccount(app, to: credentials)
        try requireVisible(app.staticTexts["schedule.empty"])
        try assertCount(app, 0)
        try await joinFromInboxAndRoute(app, invitation: repeatVisit, visitor: visitor)
        for account in [owner, visitor] {
            let saved = try await get(path, as: account) as? [String: Any]
            let participants = try XCTUnwrap(saved?["participants"] as? [[String: Any]])
            XCTAssertEqual(participants.compactMap { $0["id"] as? Int }.sorted(), members)
            XCTAssertTrue(participants.allSatisfy { $0["email"] as? String == "" })
            try await assertSavedPlace(XCTUnwrap(Int(id)), matches: visit, name: "Park", account: account)
        }

        app.terminate()
        try await mutate(clock + "/expire")
        app.launchJourney(fresh: false)
        try openPast(app, fixture: repeatVisit)
        try tapReachable(app.buttons["plan.arrivalResult"], in: app)
        try requireVisible(app.descendants(matching: .any)["arrival.missed"])
        XCTAssertFalse(app.buttons["arrival.confirm"].exists)
        try tapReachable(app.buttons["arrival.next"], in: app)
        try tapReachable(app.buttons["arrival.done"], in: app)
        let counts = try await get(clock + "/submissions") as? [String: Int]
        XCTAssertEqual(counts?["reads"], 1)
        XCTAssertEqual(counts?["count"], 0)
        try tapReachable(app.buttons["penalty.proof"], in: app)
        let comment = app.descendants(matching: .any)["penalty.comment"]
        try tapReachable(comment, in: app)
        comment.typeText("Paid for coffee")
        try tapReachable(app.buttons["penalty.keyboardDone"], in: app)
        try tapReachable(app.buttons["penalty.submit"], in: app)
        try tapReachable(app.alerts.buttons["OK"], in: app)
        try requireVisible(app.staticTexts["penalty.waiting"])
        let requests = path + "/penalty-approval-requests"
        let pending = try await get(requests, as: owner) as? [[String: Any]]
        XCTAssertEqual(pending?.count, 1)
        XCTAssertEqual(pending?.first?["status"] as? String, "pending")
        let request = try XCTUnwrap(pending?.first?["id"] as? Int)
        app.navigationBars.buttons.firstMatch.tap()
        try assertCount(app, 0)
        try switchAccount(app, to: original)
        try assertCount(app, 1)
        try tapReachable(app.buttons["home.requests"], in: app)
        let review = app.buttons["inbox.review.\(request)"]
        try tapReachable(review, in: app)
        try requireVisible(app.buttons["review.approve"])
        XCTAssertTrue(app.staticTexts["review.comment"].label.contains("Paid for coffee"))
        try tapReachable(app.buttons["review.approve"], in: app)
        try requireVisible(app.staticTexts["review.approved"])
        try tapReachable(app.buttons["review.close"], in: app)
        XCTAssertTrue(review.waitForNonExistence(timeout: 8))
        try requireVisible(app.staticTexts["inbox.empty"])
        app.navigationBars.buttons.firstMatch.tap()
        try assertCount(app, 0)
        try tapReachable(app.buttons["home.summary"], in: app)
        try requireVisible(app.descendants(matching: .any)["profile.metrics"])
        XCTAssertEqual(app.staticTexts["profile.name"].label, "blair")
        XCTAssertTrue(app.staticTexts["Late arrivals · 2 of 2 plans"].exists)
        capture(app, "journey-profile")
        for account in [owner, visitor] {
            let history = try await get(requests, as: account) as? [[String: Any]]
            XCTAssertEqual(history?.count, 1)
            XCTAssertEqual(history?.first?["status"] as? String, "approved")
            let stats = try await get("api/users/me/trust-stats", as: account) as? [String: Any]
            XCTAssertEqual(stats?["total_plans"] as? Int, 2)
            XCTAssertEqual(stats?["late_plans"] as? Int, 2)
        }
        let completed = try await get(path + "/me/penalty-status", as: visitor) as? [String: Any]
        XCTAssertEqual(completed?["penalty_status"] as? String, "completed")
        let stillRequired = try await get(path + "/me/penalty-status", as: owner) as? [String: Any]
        XCTAssertEqual(stillRequired?["penalty_status"] as? String, "required")
    }

    @MainActor
    func testMeetupSettlementRefreshesOwnerBeforeOpeningResult() async throws {
        try await waitForServer()
        let seed = try await get("fixture/arrival")
        let data = try XCTUnwrap(seed as? [String: String])
        let id = try XCTUnwrap(data["id"])
        let clock = "fixture/" + id
        let guest = try XCTUnwrap(data["guest"])
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: data)
        let ticket = app.buttons["schedule.ticket"]
        let summary = app.buttons["home.summary"]
        try requireVisible(ticket)
        try requireVisible(summary)
        XCTAssertTrue(summary.label.contains("60%"))
        XCUIDevice.shared.press(.home)
        try await mutate(clock + "/schedule")
        app.activate()
        let prompt = app.buttons["arrival.confirm"]
        try requireVisible(prompt, timeout: 25)
        try tapReachable(app.buttons["arrival.decline"], in: app)
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 5))
        let row = app.buttons["schedule.row." + id]
        try requireVisible(row)
        XCTAssertTrue(app.staticTexts["In progress"].exists)
        XCTAssertFalse(ticket.exists)
        try assertCount(app, 1)
        capture(app, "journey-in-progress")
        XCUIDevice.shared.press(.home)
        try await mutate(clock + "/expire")
        app.activate()
        try requireVisible(app.staticTexts["schedule.empty"])
        XCTAssertFalse(row.exists || prompt.exists)
        try assertCount(app, 0)
        try tapReachable(app.buttons["schedule.past"], in: app)
        try requireVisible(row)
        XCTAssertTrue(app.staticTexts["Pending penalties"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "schedule.row." + id).count, 1)
        let calls = try await get(clock + "/submissions") as? [String: Int]
        XCTAssertEqual(calls?["count"], 0)
        XCTAssertEqual(calls?["reads"], 0)
        let reads = try await get("fixture/profile/reads", as: guest) as? [String: Int]
        let stats = try await get("api/users/me/trust-stats", as: guest) as? [String: Any]
        XCTAssertEqual(stats?["total_plans"] as? Int, 1)
        XCTAssertEqual(stats?["late_plans"] as? Int, 1)
        let score = Int(try XCTUnwrap(stats?["trust_level"] as? Double).rounded())
        let refreshed = NSPredicate(format: "identifier == 'home.summary' AND label CONTAINS %@ AND label CONTAINS %@",
                                    "\(score)%", "100%")
        try requireVisible(app.buttons.matching(refreshed).firstMatch, timeout: 6)
        XCTAssertEqual(reads?["/api/users/me/trust-stats"], 2)
        capture(app, "journey-past")
        try tapReachable(summary, in: app)
        let metrics = app.descendants(matching: .any)["profile.metrics"]
        try requireVisible(metrics)
        XCTAssertTrue(metrics.label.contains("\(score)%") && metrics.label.contains("100%"))
        let after = try await get("fixture/profile/reads", as: guest) as? [String: Int]
        // Two app reads and the direct verification above. Opening the profile
        // reuses Home’s refreshed record.
        XCTAssertEqual(after?["/api/users/me/trust-stats"], 3)
        app.terminate()
        app.launchJourney(fresh: false)
        try openPast(app, fixture: data)
        try tapReachable(app.buttons["plan.arrivalResult"], in: app)
        try requireVisible(app.descendants(matching: .any)["arrival.missed"])
        XCTAssertFalse(prompt.exists || app.descendants(matching: .any)["arrival.distance"].exists)
        let reopened = try await get(clock + "/submissions") as? [String: Int]
        XCTAssertEqual(reopened?["reads"], 1)
        XCTAssertEqual(reopened?["count"], 0)
    }

    @MainActor
    func testHostDetailsAndDeletionRecovery() async throws {
        try await waitForServer()
        let response = try await get("fixture/schedule")
        let fixture = try XCTUnwrap(response as? [String: String])
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        let row = app.buttons["schedule.row." + fixture["day2"]!]
        try requireVisible(row)
        row.tap()
        let share = app.buttons["plan.share"], edit = app.buttons["plan.edit"]
        try requireVisible(share)
        XCTAssertTrue(edit.isHittable && share.isHittable)
        XCTAssertFalse(share.frame.intersects(edit.frame))
        XCTAssertTrue(app.buttons["plan.route"].isHittable)
        capture(app, "detail-host")
        try confirmDeparture(app, host: true, cancel: true)
        XCTAssertTrue(share.exists)
        try await mutate("fixture/\(fixture["day2"]!)/fail/delete")
        try confirmDeparture(app, host: true)
        let ok = app.alerts.buttons["OK"]
        try requireVisible(ok)
        capture(app, "delete-failure")
        ok.tap()
        try requireVisible(share)
        let plan = try await get("api/plans/" + fixture["day2"]!, as: fixture["guest"]) as? [String: Any]
        XCTAssertEqual(plan?["id"] as? Int, Int(fixture["day2"]!))
        try confirmDeparture(app, host: true)
        try requireVisible(app.buttons["plans.create"])
        XCTAssertFalse(row.exists)
        let reminders = try await get("api/plans/arrival-reminders", as: fixture["guest"]) as? [[String: Any]]
        XCTAssertEqual(reminders?.count, 3)
        XCTAssertFalse(try XCTUnwrap(reminders).contains { $0["plan_id"] as? Int == Int(fixture["day2"]!) })
    }

    @MainActor
    func testGuestRosterReloadAndLeaveRecovery() async throws {
        try await waitForServer()
        let response = try await get("fixture/member")
        let fixture = try XCTUnwrap(response as? [String: String])
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        let ticket = app.buttons["schedule.ticket"]
        try requireVisible(ticket)
        try await mutate("fixture/\(fixture["id"]!)/fail/read")
        ticket.tap()
        let reload = app.buttons["detail.reload"]
        try requireVisible(reload)
        XCTAssertFalse(app.buttons["plan.route"].exists)
        capture(app, "detail-failure")
        reload.tap()
        let participants = app.buttons["plan.participants"]
        try requireVisible(participants)
        XCTAssertFalse(app.buttons["plan.edit"].exists)
        XCTAssertFalse(app.buttons["plan.share"].exists)
        XCTAssertTrue(participants.label.contains("alex") && participants.label.contains("blair"))
        XCTAssertTrue(app.buttons["plan.route"].exists)
        capture(app, "detail-guest")
        participants.tap()
        let peer = app.buttons["friend.profile." + fixture["hostId"]!]
        try requireVisible(peer)
        XCTAssertTrue(peer.label.contains("Host"))
        assertNoPrivateProfileData(app)
        capture(app, "detail-roster")
        app.navigationBars.buttons.firstMatch.tap()
        try confirmDeparture(app, host: false, cancel: true)
        XCTAssertTrue(participants.exists)
        try await mutate("fixture/\(fixture["id"]!)/fail/leave")
        try confirmDeparture(app, host: false)
        let ok = app.alerts.buttons["OK"]
        try requireVisible(ok)
        ok.tap()
        try requireVisible(participants)
        try confirmDeparture(app, host: false)
        try requireVisible(app.staticTexts["schedule.empty"])
        let reminders = try await get("api/plans/arrival-reminders", as: fixture["guest"]) as? [Any]
        XCTAssertEqual(reminders?.count, 0)
        let plan = try await get(fixture["path"]!, as: fixture["host"]) as? [String: Any]
        XCTAssertEqual((plan?["participants"] as? [Any])?.count, 1)
    }

    @MainActor
    func testLosingMembershipRemovesPrivateDetails() async throws {
        try await waitForServer()
        let response = try await get("fixture/member")
        let fixture = try XCTUnwrap(response as? [String: String])
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        app.terminate()
        app.launchJourney(fresh: false, language: "ja", contentSize: .extraExtraLarge)
        let ticket = app.buttons["schedule.ticket"]
        try requireVisible(ticket)
        ticket.tap()
        try requireVisible(app.buttons["plan.participants"])
        capture(app, "detail-guest-ja")
        try await mutate(fixture["path"]! + "/members/" + fixture["guestId"]!,
                         as: fixture["host"], method: "DELETE", expected: 204)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["plan.route"].waitForNonExistence(timeout: 10))
        XCTAssertFalse(app.buttons["plan.participants"].exists)
        XCTAssertFalse(app.buttons["plan.options"].exists)
        XCTAssertFalse(ticket.exists)
        try requireVisible(app.buttons["detail.reload"])
        capture(app, "detail-revoked-ja")
        app.navigationBars.buttons.firstMatch.tap()
        try requireVisible(app.staticTexts["schedule.empty"])
    }

    @MainActor
    func testScheduleAndAccountAtAccessibilitySize() async throws {
        try await waitForServer()
        let response = try await get("fixture/schedule")
        let fixture = try XCTUnwrap(response as? [String: String])
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        let ticket = app.buttons["schedule.ticket"], route = app.buttons["plan.route"]
        try requireVisible(ticket)
        let actions = app.buttons.allElementsBoundByAccessibilityElement.map(\.identifier)
        let entry = try XCTUnwrap(actions.firstIndex(of: "schedule.ticket"))
        let directions = try XCTUnwrap(actions.firstIndex(of: "plan.route"))
        XCTAssertLessThan(entry, directions)
        XCTAssertEqual(actions.filter { $0 == "schedule.ticket" }.count, 1)
        try app.performAccessibilityAudit(for: [.contrast, .hitRegion, .sufficientElementDescription, .textClipped])
        app.terminate()

        app.launchJourney(fresh: false, language: "ja", contentSize: .accessibilityExtraExtraExtraLarge)
        try requireVisible(ticket)
        let avatar = app.buttons["home.account"], summary = app.buttons["home.summary"]
        let join = app.buttons["plans.enterCode"], create = app.buttons["plans.create"]
        try requireVisible(summary)
        for button in [avatar, summary, app.buttons["home.requests"], ticket, route, join, create] {
            assertTarget(button)
            XCTAssertGreaterThanOrEqual(button.frame.minX, 0, button.identifier)
            XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX, button.identifier)
        }
        XCTAssertFalse(avatar.frame.intersects(summary.frame))
        XCTAssertFalse(ticket.frame.intersects(route.frame))
        XCTAssertLessThanOrEqual(join.frame.maxY, create.frame.minY)
        XCTAssertTrue(join.isHittable && create.isHittable)
        XCTAssertTrue(ticket.label.contains("Park West Gate"))
        XCTAssertEqual(route.label, "経路")
        capture(app, "schedule-largest-ja")
        try tapReachable(avatar, in: app)
        let close = app.buttons["account.close"]
        try requireVisible(close)
        for button in [avatar, summary, join, create, ticket, route] {
            XCTAssertFalse(button.exists, "The drawer must hide \(button) from accessibility")
        }
        capture(app, "drawer-largest-ja")
        try tapReachable(close, in: app)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        try requireVisible(avatar)
        XCTAssertTrue(avatar.isHittable)
        try tapReachable(summary, in: app)
        let metrics = app.descendants(matching: .any)["profile.metrics"]
        try requireVisible(metrics)
        XCTAssertTrue(metrics.label.contains("%"))
        capture(app, "profile-largest-ja")
        app.navigationBars.buttons.firstMatch.tap()
        try requireVisible(summary)
        try tapReachable(create, in: app)
        try requireVisible(app.buttons["editor.location"])
        capture(app, "editor-largest-ja")
        try tapReachable(app.buttons["editor.cancel"], in: app)
        try requireVisible(create)
        XCTAssertTrue(create.isHittable)
    }

    @MainActor
    func testNearestTicketOpensMapsSeparatelyFromDetails() async throws {
        try await waitForServer()
        let response = try await get("fixture/schedule")
        let fixture = try XCTUnwrap(response as? [String: String])
        let app = XCUIApplication()
        defer { app.terminate() }
        try signIn(app, fixture: fixture)
        let ticket = app.buttons["schedule.ticket"]
        try requireVisible(ticket)
        XCTAssertTrue(ticket.label.contains("Park West Gate"))
        let ids = try [1, 2, 4, 6].map { try XCTUnwrap(fixture["day\($0)"]) }
        let rows = ids.map { app.buttons["schedule.row." + $0] }
        XCTAssertFalse(rows[0].exists)
        for row in rows.dropFirst() { try requireVisible(row) }
        XCTAssertLessThan(rows[1].frame.minY, rows[2].frame.minY)
        XCTAssertLessThan(rows[2].frame.minY, rows[3].frame.minY)
        let route = app.buttons["plan.route"]
        try requireVisible(route)
        let join = app.buttons["plans.enterCode"], create = app.buttons["plans.create"]
        for button in [route, join, create] {
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        XCTAssertFalse(route.frame.intersects(ticket.frame))
        XCTAssertFalse(join.frame.intersects(create.frame))
        capture(app, "schedule-en")
        route.tap()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10)
                      || app.state == .runningBackgroundSuspended)
        app.activate()
        try requireVisible(ticket)
        XCTAssertTrue(app.buttons["schedule.upcoming"].isSelected)
        ticket.tap()
        try requireVisible(route)
        XCTAssertFalse(ticket.exists)
        app.navigationBars.buttons.firstMatch.tap()
        try requireVisible(ticket)
        app.buttons["schedule.past"].tap()
        try requireVisible(app.staticTexts["schedule.empty"])
        XCTAssertFalse(route.exists)
        capture(app, "schedule-empty-en")
        app.terminate()
        app.launchJourney(fresh: false, language: "ja", contentSize: .extraExtraExtraLarge)
        try requireVisible(ticket)
        XCTAssertEqual(route.label, "経路")
        XCTAssertTrue(join.isHittable && create.isHittable)
        XCTAssertFalse(join.frame.intersects(create.frame))
        capture(app, "schedule-ja")
    }

    @MainActor
    func testPreviewJoinAndRestore() async throws {
        try await waitForServer()
        let response = try await get("fixture")
        let fixture = try XCTUnwrap(response as? [String: String])
        let app = XCUIApplication()
        app.launchJourney(fresh: true)
        defer { app.terminate() }
        let login = app.buttons["auth.login"]
        try requireVisible(login)
        login.tap()
        let email = app.textFields["login.email"]
        try requireVisible(email)
        capture(app, "login-en")
        email.tap()
        email.typeText(fixture["email"]!)
        let password = app.secureTextFields["login.password"]
        password.tap()
        password.typeText(fixture["password"]!)
        app.buttons["login.submit"].tap()
        let entry = app.buttons["plans.enterCode"]
        try requireVisible(entry, timeout: 45)
        for decision in ["friend.decline", "friend.accept"] {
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
            if attempt == 0 { capture(app, "invitation-entry") }
            code.tap()
            code.typeText(fixture["code"]!)
            try tapReachable(app.buttons["plan.preview"], in: app)
            let join = app.buttons["plan.join"]
            try requireVisible(join)
            let pending = try await get("api/plans/arrival-reminders", as: fixture["guest"])
            XCTAssertEqual((pending as? [Any])?.count, 0)
            if attempt == 0 {
                try assertInvitationPreview(app, fixture: fixture)
                capture(app, "invitation-preview-en")
                try tapReachable(app.buttons["plan.cancel"], in: app)
                XCTAssertTrue(join.waitForNonExistence(timeout: 8))
            } else {
                try tapReachable(join, in: app)
                XCTAssertTrue(join.waitForNonExistence(timeout: 8))
                try requireVisible(app.buttons["plan.route"])
                try requireVisible(app.buttons["plan.participants"])
                XCTAssertTrue(app.buttons["plan.participants"].label.contains("blair"))
                XCTAssertFalse(app.buttons["created.share"].exists)
                capture(app, "invitation-member")
            }
        }
        app.terminate()
        let clock = base.appendingPathComponent("fixture").appendingPathComponent(fixture["id"]!)
        var schedule = URLRequest(url: clock.appendingPathComponent("schedule"))
        schedule.httpMethod = "POST"
        let (_, scheduled) = try await URLSession.shared.data(for: schedule)
        XCTAssertEqual((scheduled as? HTTPURLResponse)?.statusCode, 200)
        app.launchJourney(fresh: false)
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
        app.buttons["arrival.decline"].tap()
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 5))
        let inProgress = app.buttons["schedule.row." + fixture["id"]!]
        try requireVisible(inProgress)
        XCTAssertTrue(inProgress.label.contains(fixture["title"]!))
        XCTAssertFalse(app.buttons["schedule.ticket"].exists)
        capture(app, "schedule-active")
        let after = try await get(counts) as? [String: Int]
        XCTAssertEqual(after?["count"], 0)
        app.terminate()
        var expire = URLRequest(url: clock.appendingPathComponent("expire"))
        expire.httpMethod = "POST"
        let (_, settled) = try await URLSession.shared.data(for: expire)
        XCTAssertEqual((settled as? HTTPURLResponse)?.statusCode, 200)
        let past = app.buttons["schedule.past"]
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", fixture["title"]!)).firstMatch
        let complete = app.buttons["penalty.proof"]
        for language in ["ja", "en"] {
            app.launchJourney(fresh: false, language: language,
                              contentSize: language == "ja" ? .extraExtraLarge : .large)
            try requireVisible(past)
            XCTAssertFalse(past.label.isEmpty)
            past.tap()
            try requireVisible(row)
            row.tap()
            try requireVisible(complete)
            XCTAssertFalse(app.buttons["plan.route"].exists)
            XCTAssertFalse(complete.label.isEmpty)
            XCTAssertTrue(complete.isEnabled)
            capture(app, "proof-" + language)
            if language == "ja" { app.terminate() }
        }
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
            try requireVisible(app.staticTexts["penalty.waiting"])
            let waiting = NSPredicate(format: "label == %@", "Awaiting approval")
            XCTAssertEqual(app.staticTexts.matching(waiting).count, 1)
            if decision == "decline" { capture(app, "proof-waiting") }
            try tapReachable(app.buttons["penalty.request.\(id)"], in: app)
            try requireVisible(app.staticTexts["review.pending"])
            XCTAssertFalse(app.buttons["review.approve"].exists || app.buttons["review.decline"].exists)
            XCTAssertFalse(app.buttons["review.report"].exists)
            if decision == "decline" { capture(app, "review-own-pending") }
            try tapReachable(app.buttons["review.close"], in: app)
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
        app.launchJourney(fresh: true)
        defer { app.terminate() }
        let start = app.buttons["auth.signup"]
        try requireVisible(start)
        capture(app, "welcome-en")
        start.tap()
        let name = "case" + UUID().uuidString.prefix(6).lowercased()
        let next = app.buttons["signup.next"]
        for (field, value) in [("signup.name", "Casey"), ("signup.username", name),
                               ("signup.email", name + "@example.com")] {
            let input = app.textFields[field]
            try requireVisible(input)
            input.tap()
            input.typeText(value)
            next.tap()
        }
        let password = app.secureTextFields["signup.password"]
        let confirm = app.secureTextFields["signup.confirm"]
        try requireVisible(password)
        password.tap()
        password.typeText("ABCDEF1a")
        confirm.tap()
        confirm.typeText("ABCDEF1")
        XCTAssertTrue(app.staticTexts["signup.mismatch"].exists)
        XCTAssertFalse(next.isEnabled)
        confirm.typeText("a")
        XCTAssertTrue(next.isEnabled)
        next.tap()
        let register = app.buttons["signup.register"]
        try requireVisible(register)
        capture(app, "photo-en")
        register.tap()
        try requireVisible(app.buttons["plans.enterCode"])
        app.descendants(matching: .any)["home.account"].tap()
        let settings = app.buttons["account.settings"]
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
        app.launchJourney(fresh: false)
        try requireVisible(start)
    }
}
