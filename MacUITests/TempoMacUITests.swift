import XCTest

/// Drives the Mac app against `Tools/mock_panel.py`, which CI starts on port 8080. The
/// iPhone tests in `UITests` go through every feature; these go through what the Mac does in
/// its own way: the window, the toolbar, sheets, the player laid over the window, the
/// keyboard. Every screen visited is saved as a screenshot.
final class TempoMacUITests: XCTestCase {
    private var server: String {
        ProcessInfo.processInfo.environment["TEMPO_UITEST_SERVER"] ?? "127.0.0.1:8080"
    }

    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        // The player's controls stay up: see `PlayerView.show`. Every argument is a name
        // with a value: AppKit takes one that stands alone for a document to open, and an
        // app started to open a document does not open its window.
        app.launchArguments = ["-uitest-reset", "YES", "-controlsStay", "YES", "-vlcLog", "YES"]
        app.launch()
        app.activate()
    }

    override func tearDown() {
        app.terminate()
    }

    private func shot(_ name: String) {
        let window = app.windows.firstMatch
        let picture = window.exists ? window.screenshot() : XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: picture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Something with an identifier, whatever kind of element the Mac makes of it: a button
    /// in a list is not always a button to the accessibility tree.
    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func click(_ id: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line) {
        let found = element(id)
        XCTAssertTrue(found.waitForExistence(timeout: timeout), "\(id) did not appear", file: file, line: line)
        found.click()
    }

    private func type(_ text: String, into id: String) {
        let field = element(id)
        XCTAssertTrue(field.waitForExistence(timeout: 30), "the \(id) field did not appear")
        field.click()
        field.typeText(text)
    }

    /// Signs in and waits until all three lists have arrived.
    private func signInAndWait() {
        type(server, into: "server")
        type("demo", into: "username")
        type("demo", into: "password")
        shot("00 sign in")
        click("signIn")
        XCTAssertTrue(element("tileLive").waitForExistence(timeout: 30), "Home did not appear after signing in")
        let done = NSPredicate(format: "identifier == 'status' AND (label BEGINSWITH 'Library updated' OR value BEGINSWITH 'Library updated')")
        let status = app.descendants(matching: .any).matching(done).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 90), "the lists were not downloaded")
    }

    private func shot(_ name: String, of other: XCUIApplication) {
        let window = other.windows.firstMatch
        let attachment = XCTAttachment(screenshot: window.exists ? window.screenshot() : XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The toolbar's way back to the screen before.
    private func back() {
        let toolbar = app.windows.firstMatch.toolbars.firstMatch
        let named = toolbar.buttons["Back"]
        if named.exists { named.click() } else { toolbar.buttons.element(boundBy: 0).click() }
    }

    func testLiveChannelPlaysInTheWindow() {
        signInAndWait()
        shot("01 home")

        click("tileLive")
        XCTAssertTrue(element("category-1").waitForExistence(timeout: 15))
        shot("02 live categories")
        click("category-1")
        XCTAssertTrue(element("channel-1001").waitForExistence(timeout: 15))
        shot("03 channel list")

        // The first click plays the channel in the small picture beside the list.
        click("channel-1001")
        XCTAssertTrue(element("previewOpen").waitForExistence(timeout: 10), "clicking a channel did not preview it")
        sleep(10)
        shot("04 channel preview")
        XCTAssertFalse(element("previewProblem").exists, "the preview did not play")

        // The picture opens it over the whole window, with the toolbar out of the way.
        click("previewOpen")
        XCTAssertTrue(element("playerTitle").waitForExistence(timeout: 20), "the player did not open")
        sleep(12)
        shot("05 live playing")
        XCTAssertFalse(element("playerMessage").exists, "the channel did not play")
        XCTAssertTrue(element("playerNow").waitForExistence(timeout: 10), "no guide on the banner")

        // Space pauses and plays; the arrow up goes to the next channel.
        app.typeKey(" ", modifierFlags: [])
        sleep(2)
        shot("06 paused with space")
        app.typeKey(" ", modifierFlags: [])
        app.typeKey(.upArrow, modifierFlags: [])
        sleep(8)
        shot("07 next channel with the arrow")

        click("playerChannels")
        XCTAssertTrue(element("panelCategories").waitForExistence(timeout: 10))
        shot("08 channel panel")
        // Escape closes the channel list first, then the player.
        app.typeKey(.escape, modifierFlags: [])
        sleep(1)
        XCTAssertFalse(element("panelCategories").exists, "Escape did not close the channel list")

        click("playerOptions")
        sleep(2)
        shot("09 playback options")
        app.buttons["Done"].firstMatch.click()

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element("channel-1001").waitForExistence(timeout: 10), "Escape did not come back to the list")
        sleep(1)
        shot("10 back in the list")
        XCTAssertFalse(element("playerTitle").exists, "the player was still there")
    }

    func testMovieAndSettings() {
        signInAndWait()

        click("tileMovies")
        click("category-10")
        let movie = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title-'")).firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 15))
        sleep(2)
        shot("11 movie grid")
        movie.click()
        XCTAssertTrue(element("play").waitForExistence(timeout: 15))
        sleep(2)
        shot("12 movie page")
        click("play")
        XCTAssertTrue(element("playerTitle").waitForExistence(timeout: 20))
        sleep(12)
        shot("13 movie playing")
        XCTAssertFalse(element("playerMessage").exists, "the movie did not play")
        // The arrow right moves half a minute on.
        app.typeKey(.rightArrow, modifierFlags: [])
        sleep(5)
        shot("14 moved on with the arrow")
        click("playerClose")
        XCTAssertTrue(element("play").waitForExistence(timeout: 10), "closing the player did not come back to the movie")

        back()
        back()
        back()
        XCTAssertTrue(element("tileLive").waitForExistence(timeout: 10), "the toolbar did not lead back to Home")

        click("users")
        sleep(2)
        shot("15 users sheet")
        app.buttons["Done"].firstMatch.click()

        click("settings")
        XCTAssertTrue(element("settings-playback").waitForExistence(timeout: 10))
        shot("16 settings")
        click("settings-playback")
        sleep(2)
        shot("17 playback settings")
        back()
        click("settings-library")
        sleep(2)
        shot("18 library settings")
    }

    /// The app replaces itself with a newer build and opens again. CI makes an older copy
    /// of the app and a stand-in for GitHub that offers a newer one; see
    /// `Tools/ci/update_fixture.sh`. Without those there is nothing to run this against.
    func testUpdateReplacesTheAppAndOpensItAgain() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["TEMPO_UPDATE_APP"], let feed = environment["TEMPO_UPDATE_FEED"],
              FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("no older copy of the app and no update to offer it")
        }
        app.terminate()
        let place = URL(fileURLWithPath: path)
        let plist = place.appendingPathComponent("Contents/Info.plist")
        XCTAssertEqual(NSDictionary(contentsOf: plist)?["TempoBuild"] as? String, "1")

        let older = XCUIApplication(url: place)
        older.launchArguments = ["-uitest-reset", "YES", "-updateFeed", feed]
        older.launch()
        older.activate()

        // The offer comes up by itself, over whatever screen the app opened on.
        let update = older.descendants(matching: .any).matching(identifier: "updateNow").firstMatch
        XCTAssertTrue(update.waitForExistence(timeout: 40), "the newer build was not offered")
        sleep(1)
        shot("19 update offered", of: older)
        update.click()

        XCTAssertTrue(older.wait(for: .notRunning, timeout: 180), "the app did not close to make room for the new one")
        XCTAssertEqual(NSDictionary(contentsOf: plist)?["TempoBuild"] as? String, "999", "the app on disk is not the new build")

        // Nobody opens it again but the app itself.
        XCTAssertTrue(older.wait(for: .runningForeground, timeout: 60), "the new build did not open")
        let server = older.descendants(matching: .any).matching(identifier: "server").firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 40), "the new build did not come up with its window")
        XCTAssertFalse(update.exists, "the new build offered the update it already is")
        sleep(1)
        shot("20 updated and open again", of: older)
        older.terminate()
    }
}
