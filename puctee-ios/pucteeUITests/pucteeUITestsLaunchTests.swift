//
//  pucteeUITestsLaunchTests.swift
//  pucteeUITests
//
//  Created by kj on 5/8/25.
//

import XCTest

final class pucteeUITestsLaunchTests: XCTestCase {

    override class var runsForEachTargetApplicationUIConfiguration: Bool {
        true
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunch() throws {
        let app = XCUIApplication()
        app.launchJourney(fresh: true)
        XCTAssertTrue(app.buttons["auth.signup"].waitForExistence(timeout: 12))

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Launch Screen"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
