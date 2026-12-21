import XCTest

#if targetEnvironment(simulator)
final class ExperienceTests: XCTestCase {
    @MainActor
    func testSleepAndHistory() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        func open(_ screen: String) {
            app.launchArguments = ["-freeband-demo", "full", "-freeband-screen", screen, "-AppleLanguages", "(tr)", "-AppleLocale", "tr_TR"]
            app.launch()
        }
        func press(_ id: String) {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 18), id)
            XCTAssertTrue(button.isEnabled, id)
            button.tap()
        }
        func save(_ label: String) {
            let picture = XCTAttachment(screenshot: app.screenshot())
            picture.name = label
            picture.lifetime = .keepAlways
            add(picture)
        }
        open("sleep")
        press("freeband.sleep.next")
        press("freeband.sleep.next")
        save("Stage")
        press("freeband.sleep.clear")
        XCTAssertFalse(app.buttons["freeband.sleep.clear"].exists)
        let stages = app.descendants(matching: .any)["freeband.sleep.chart"].firstMatch
        XCTAssertTrue(stages.exists)
        stages.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.5)).tap()
        press("freeband.sleep.clear")
        open("trends")
        let hrv = app.buttons["freeband.review.hrv"].firstMatch
        XCTAssertTrue(hrv.waitForExistence(timeout: 18))
        if !hrv.isHittable { app.swipeUp() }
        hrv.tap()
        XCTAssertTrue(app.navigationBars["HRV"].waitForExistence(timeout: 8))
        let zoom = app.buttons["freeband.trend.in"].firstMatch
        XCTAssertTrue(zoom.waitForExistence(timeout: 18))
        if !zoom.isEnabled { press("freeband.trend.out") }
        if !app.buttons["freeband.trend.out"].firstMatch.isEnabled { press("freeband.trend.in") }
        press("freeband.trend.in")
        XCTAssertFalse(app.buttons["freeband.trend.in"].firstMatch.isEnabled)
        press("freeband.trend.compare")
        XCTAssertTrue(app.staticTexts["Önceki dönem"].firstMatch.waitForExistence(timeout: 3) ||
                      app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Önceki dönem")).count > 0)
        save("Compare")
        let chart = app.descendants(matching: .any)["freeband.trend.chart"].firstMatch
        XCTAssertTrue(chart.exists)
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        save("Selected")
        press("freeband.trend.clear")
        let from = chart.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.52))
        let to = chart.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.52))
        from.press(forDuration: 0.12, thenDragTo: to)
        press("freeband.trend.clear")
        press("freeband.trend.out")
        XCTAssertTrue(app.buttons["freeband.trend.in"].firstMatch.isEnabled)
        chart.pinch(withScale: 1.8, velocity: 2)
        XCTAssertFalse(app.buttons["freeband.trend.in"].firstMatch.isEnabled)
    }
}
#endif
