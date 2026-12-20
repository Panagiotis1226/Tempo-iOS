import XCTest

/// Drives the app against `Tools/mock_panel.py`, which CI starts on port 8080. Every screen
/// visited is saved as a screenshot, so a run can be looked at as well as counted.
final class TempoUITests: XCTestCase {
    /// CI points this name at 127.0.0.1, so sign-in goes to an ordinary host name over plain
    /// http rather than to an address the system treats as local.
    private var server: String {
        ProcessInfo.processInfo.environment["TEMPO_UITEST_SERVER"] ?? "127.0.0.1:8080"
    }

    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-uitest-reset"]
        app.launch()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func signIn(password: String = "demo") {
        let field = app.textFields["server"]
        XCTAssertTrue(field.waitForExistence(timeout: 30), "the sign-in screen did not appear")
        field.tap()
        field.typeText(server)
        let user = app.textFields["username"]
        user.tap()
        user.typeText("demo")
        let pass = app.secureTextFields["password"]
        pass.tap()
        pass.typeText(password)
        app.buttons["signIn"].tap()
    }

    /// Signs in and waits until all three lists have arrived.
    private func signInAndWait() {
        signIn()
        XCTAssertTrue(app.buttons["tileLive"].waitForExistence(timeout: 30), "Home did not appear after signing in")
        // iOS offers to keep the password once the sign-in screen has gone; the offer covers
        // the app until it is answered.
        let offer = app.buttons["Not Now"]
        if offer.waitForExistence(timeout: 6) { offer.tap() }
        let done = NSPredicate(format: "label BEGINSWITH 'Library updated'")
        let status = app.staticTexts.matching(identifier: "status").matching(done).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 90), "the lists were not downloaded")
    }

    /// Brings the player's controls up when they have gone away by themselves.
    private func showControls() {
        if app.buttons["playerClose"].exists { return }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)).tap()
        XCTAssertTrue(app.buttons["playerClose"].waitForExistence(timeout: 5), "the player's controls did not come up")
    }

    private func back() {
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    func testWrongPasswordIsExplained() {
        signIn(password: "nope")
        let error = app.staticTexts["loginError"]
        XCTAssertTrue(error.waitForExistence(timeout: 30))
        shot("01 wrong password")
        XCTAssertFalse(app.buttons["tileLive"].exists)
    }

    func testBrowseAndPlay() {
        signInAndWait()
        XCTAssertTrue(app.buttons["tileLive"].label.contains("60 channels"), app.buttons["tileLive"].label)
        XCTAssertTrue(app.buttons["tileMovies"].label.contains("40 movies"), app.buttons["tileMovies"].label)
        shot("02 home")

        // Live TV: categories, a list, a channel.
        app.buttons["tileLive"].tap()
        XCTAssertTrue(app.buttons["category-1"].waitForExistence(timeout: 15))
        shot("03 live categories")
        app.buttons["category-1"].tap()
        let channel = app.buttons["channel-1001"]
        XCTAssertTrue(channel.waitForExistence(timeout: 15))
        shot("04 channel list")
        channel.tap()

        XCTAssertTrue(app.staticTexts["playerTitle"].waitForExistence(timeout: 20), "the player did not open")
        XCTAssertEqual(app.staticTexts["playerTitle"].label, "News 1")
        // Give the stream time to start, then make sure nothing is being complained about.
        sleep(12)
        shot("05 live playing")
        showControls()
        XCTAssertFalse(app.staticTexts["playerMessage"].exists, "the channel did not play")
        XCTAssertTrue(app.staticTexts["playerNow"].waitForExistence(timeout: 10), "no guide on the banner")
        shot("06 live banner")

        app.buttons["playerChannels"].tap()
        XCTAssertTrue(app.buttons["panelCategories"].waitForExistence(timeout: 10))
        shot("07 channel panel")
        app.buttons["panelCategories"].tap()
        sleep(1)
        shot("08 panel categories")
        app.buttons["Close the channel list"].tap()

        showControls()
        app.buttons["playerOptions"].tap()
        XCTAssertTrue(app.staticTexts["Picture size"].waitForExistence(timeout: 10))
        shot("09 playback options")
        app.buttons["Done"].tap()

        showControls()
        app.buttons["playerClose"].tap()
        XCTAssertTrue(channel.waitForExistence(timeout: 10), "closing the player did not come back to the list")

        // The guide of the channel with catch-up.
        app.buttons["guide-1001"].tap()
        XCTAssertTrue(app.buttons["watchLive"].waitForExistence(timeout: 15))
        sleep(2)
        shot("10 guide")
        back()
        back()
        back()

        // Movies: a poster, its page, playing it.
        app.buttons["tileMovies"].tap()
        XCTAssertTrue(app.buttons["category-10"].waitForExistence(timeout: 15))
        app.buttons["category-10"].tap()
        let movie = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'title-'")).firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 15))
        shot("11 movie grid")
        movie.tap()
        XCTAssertTrue(app.buttons["play"].waitForExistence(timeout: 15))
        sleep(2)
        shot("12 movie page")
        app.buttons["play"].tap()
        XCTAssertTrue(app.staticTexts["playerTitle"].waitForExistence(timeout: 20))
        sleep(15)
        showControls()
        shot("13 movie playing")
        XCTAssertFalse(app.staticTexts["playerMessage"].exists, "the movie did not play")
        app.buttons["playerClose"].tap()
        // It played for longer than ten seconds, so there is a place to carry on from.
        XCTAssertTrue(app.buttons["restart"].waitForExistence(timeout: 10), "no resume position was kept")
        shot("14 movie resume")
        back()
        back()
        back()

        // Series: seasons and episodes.
        app.buttons["tileSeries"].tap()
        XCTAssertTrue(app.buttons["category-20"].waitForExistence(timeout: 15))
        app.buttons["category-20"].tap()
        let series = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'title-'")).firstMatch
        XCTAssertTrue(series.waitForExistence(timeout: 15))
        series.tap()
        XCTAssertTrue(app.buttons["season-2"].waitForExistence(timeout: 15))
        shot("15 series page")
        app.buttons["season-2"].tap()
        sleep(1)
        shot("16 season two")
        back()
        back()
        back()

        // Home now has something to continue with.
        XCTAssertTrue(app.buttons["recentEdit"].waitForExistence(timeout: 10), "Continue watching stayed empty")
        shot("17 home continue watching")
    }

    func testSearchSettingsAndUsers() {
        signInAndWait()

        app.buttons["search"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("north")
        XCTAssertTrue(app.staticTexts["North of Midnight"].waitForExistence(timeout: 15))
        shot("18 search")
        // The button that ends a search is "Close" from iOS 26 and "Cancel" before.
        (app.buttons["Close"].exists ? app.buttons["Close"] : app.buttons["Cancel"]).firstMatch.tap()
        back()

        app.buttons["settings"].tap()
        XCTAssertTrue(app.buttons["refreshAll"].waitForExistence(timeout: 10))
        shot("19 settings library")
        app.swipeUp()
        shot("20 settings playback")
        app.swipeUp()
        shot("21 settings guide and parental")
        app.swipeUp()
        app.swipeUp()
        shot("22 settings storage and account")
        back()

        app.buttons["users"].tap()
        XCTAssertTrue(app.buttons["addUser"].waitForExistence(timeout: 10))
        shot("23 users")
        app.buttons["removeUser-demo"].tap()
        let remove = app.buttons["Remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        shot("24 remove user")
        remove.tap()
        XCTAssertTrue(app.textFields["server"].waitForExistence(timeout: 15), "removing the only user did not lead back to sign-in")
    }
}
