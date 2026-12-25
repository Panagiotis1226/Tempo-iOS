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
        // The player's controls stay up: see `PlayerView.show`.
        app.launchArguments = ["-uitest-reset", "-controlsStay", "YES", "-vlcLog", "YES"]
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
        // iOS offers to keep the password once the sign-in screen has gone, and the offer
        // covers the app until it is answered. On a busy machine it can take a while to come.
        let offer = app.buttons["Not Now"]
        if offer.waitForExistence(timeout: 20) {
            // A tap that arrives while the offer is still sliding in does nothing.
            for _ in 0..<4 where offer.exists {
                offer.tap()
                let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: offer)
                if XCTWaiter().wait(for: [gone], timeout: 3) == .completed { break }
            }
        }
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

    /// With the preview on, the first tap shows a channel in the small picture and the
    /// picture opens it in full.
    private func openChannel(_ id: Int) {
        app.buttons["channel-\(id)"].tap()
        let picture = app.buttons["previewOpen"]
        XCTAssertTrue(picture.waitForExistence(timeout: 10), "tapping channel \(id) did not preview it")
        picture.tap()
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

        // The first tap plays the channel in a small picture; the picture opens it in full.
        let picture = app.buttons["previewOpen"]
        XCTAssertTrue(picture.waitForExistence(timeout: 10), "tapping a channel did not preview it")
        XCTAssertEqual(app.staticTexts["previewName"].label, "News 1")
        XCTAssertFalse(app.staticTexts["playerTitle"].exists, "the first tap opened the player")
        sleep(10)
        shot("04a channel preview")
        XCTAssertFalse(app.staticTexts["previewProblem"].exists, "the preview did not play")
        picture.tap()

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
        XCTAssertFalse(picture.exists, "the preview was still open after the player")

        // Several channels become favourites in one go.
        app.buttons["select"].tap()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'channel-'"))
        for n in 0..<3 { rows.element(boundBy: n).tap() }
        XCTAssertEqual(app.staticTexts["pickedCount"].label, "3 selected")
        XCTAssertFalse(app.staticTexts["playerTitle"].exists, "a tap opened a channel while selecting")
        shot("09a selecting channels")
        app.buttons["addPicked"].tap()
        XCTAssertTrue(app.buttons["select"].waitForExistence(timeout: 10), "selecting did not end")
        let starred = app.buttons.matching(NSPredicate(format: "identifier == 'favourite' AND label == 'Remove from favourites'"))
        let limit = Date().addingTimeInterval(10)
        while starred.count != 3 && Date() < limit { usleep(300_000) }
        XCTAssertEqual(starred.count, 3, "the selected channels were not made favourites")
        shot("09b favourites added")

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
        // Posters can be ticked too; Done leaves them as they were.
        app.buttons["select"].tap()
        movie.tap()
        XCTAssertEqual(app.staticTexts["pickedCount"].label, "1 selected")
        shot("11a selecting posters")
        app.buttons["selectDone"].tap()
        XCTAssertFalse(app.staticTexts["pickedCount"].exists)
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

        // The position bar and the skip buttons move a one-minute movie. The mock sends it
        // about as fast as it plays, so moving forward means fetching a part not yet received.
        let bar = app.sliders["playerPosition"]
        XCTAssertTrue(bar.isEnabled, "the position bar cannot be moved")
        bar.adjust(toNormalizedSliderPosition: 0.6)
        sleep(4)
        shot("13a dragged forward")
        let afterForward = elapsed()
        XCTAssertGreaterThan(afterForward, 30, "dragging the bar forward did not move the movie")
        sleep(3)
        let later = elapsed()
        XCTAssertGreaterThan(later, afterForward, "the time stood still after the bar was moved")
        XCTAssertFalse(app.staticTexts["playerMessage"].exists, "the movie stopped after being moved")
        app.buttons["Back 10 seconds"].tap()
        sleep(3)
        let afterSkip = elapsed()
        XCTAssertLessThan(afterSkip, later, "skipping back did not move the time")
        XCTAssertGreaterThan(afterSkip, later - 12, "skipping back went further than ten seconds")
        bar.adjust(toNormalizedSliderPosition: 0.3)
        sleep(4)
        shot("13b dragged back")
        let afterDrag = elapsed()
        XCTAssertTrue((8...30).contains(afterDrag), "dragging the bar back left the movie at \(afterDrag) s")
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
        // Settings is a short list of sections, each a page of its own.
        XCTAssertTrue(app.buttons["settings-library"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["settings-about"].isHittable, "the sections do not fit on one screen")
        shot("19 settings")
        app.buttons["settings-library"].tap()
        XCTAssertTrue(app.buttons["refreshAll"].waitForExistence(timeout: 10))
        shot("20 settings library")
        back()
        app.buttons["settings-parental"].tap()
        XCTAssertTrue(app.buttons["setPin"].waitForExistence(timeout: 10))
        shot("21 settings parental")
        back()
        app.buttons["settings-account"].tap()
        XCTAssertTrue(app.buttons["removeThisUser"].waitForExistence(timeout: 10))
        shot("22 settings account")
        back()
        app.buttons["settings-playback"].tap()
        let previews = app.switches["livePreview"]
        XCTAssertTrue(previews.waitForExistence(timeout: 10))
        shot("22a settings playback")
        // With the preview switched off a channel opens at the first tap, as it used to.
        previews.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        back()
        back()
        app.buttons["tileLive"].tap()
        XCTAssertTrue(app.buttons["list-all"].waitForExistence(timeout: 15))
        app.buttons["list-all"].tap()
        XCTAssertTrue(app.buttons["channel-1001"].waitForExistence(timeout: 15))
        app.buttons["channel-1001"].tap()
        XCTAssertTrue(app.staticTexts["playerTitle"].waitForExistence(timeout: 20), "one tap did not open the channel with the preview off")
        XCTAssertFalse(app.buttons["previewOpen"].exists)
        showControls()
        app.buttons["playerClose"].tap()
        XCTAssertTrue(app.buttons["channel-1001"].waitForExistence(timeout: 10))
        back()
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

    /// Where the movie is, in seconds, as the player shows it under the position bar.
    private func elapsed() -> Int {
        let parts = app.staticTexts["playerElapsed"].label.split(separator: ":").compactMap { Int($0) }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    /// Waits until the player is on the channel with this name. The controls go away by
    /// themselves, so they are brought back whenever the name is not on screen.
    private func waitForTitle(_ text: String, timeout: TimeInterval = 25) {
        let title = app.staticTexts["playerTitle"]
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if !title.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)).tap() }
            if title.exists, title.label == text { return }
            usleep(700_000)
        }
        XCTFail("the player never showed \(text)")
    }

    /// Waits for a stream to start and fails if the player is still complaining afterwards.
    private func expectPlaying(_ what: String, after seconds: UInt32) {
        XCTAssertTrue(app.staticTexts["playerTitle"].waitForExistence(timeout: 20), "the player did not open for \(what)")
        sleep(seconds)
        showControls()
        XCTAssertFalse(app.staticTexts["playerMessage"].exists, "\(what) did not play")
    }

    func testPlayerFeatures() {
        signInAndWait()

        // A channel the panel only serves as HLS: the first try fails and the other format plays.
        app.buttons["tileLive"].tap()
        XCTAssertTrue(app.buttons["list-all"].waitForExistence(timeout: 15))
        app.buttons["list-all"].tap()
        XCTAssertTrue(app.buttons["channel-1003"].waitForExistence(timeout: 15))
        openChannel(1003)
        expectPlaying("the HLS-only channel", after: 14)
        XCTAssertEqual(app.staticTexts["playerTitle"].label, "Entertainment 1")
        app.buttons["playerOptions"].tap()
        XCTAssertTrue(app.staticTexts["Picture size"].waitForExistence(timeout: 10))
        for _ in 0..<3 where !app.staticTexts["HLS"].exists { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(app.staticTexts["HLS"].waitForExistence(timeout: 5), "the channel is not playing as HLS")
        shot("30 stream details")
        app.buttons["Done"].tap()

        // By number, then back to the channel before, then the next one in the list.
        showControls()
        app.buttons["Go to channel number"].tap()
        let number = app.alerts.textFields.firstMatch
        XCTAssertTrue(number.waitForExistence(timeout: 10))
        number.tap()
        number.typeText("7")
        app.alerts.buttons["Go"].tap()
        waitForTitle("News 2")
        sleep(5)
        showControls()
        app.buttons["Last channel"].tap()
        waitForTitle("Entertainment 1")
        sleep(2)
        showControls()
        app.buttons["Next channel"].tap()
        waitForTitle("Kids 1")
        shot("31 after zapping")
        showControls()
        app.buttons["playerClose"].tap()

        // A favourite gets its own list.
        XCTAssertTrue(app.buttons["channel-1001"].waitForExistence(timeout: 10))
        app.buttons.matching(identifier: "favourite").element(boundBy: 0).tap()
        back()
        XCTAssertTrue(app.buttons["list-fav"].waitForExistence(timeout: 10), "Favourites did not appear")
        XCTAssertTrue(app.buttons["list-recent"].exists, "Recently watched did not appear")
        shot("32 favourites and recent")
        back()

        // An episode, the next one, and the way back to it.
        app.buttons["tileSeries"].tap()
        XCTAssertTrue(app.buttons["category-20"].waitForExistence(timeout: 15))
        app.buttons["category-20"].tap()
        let series = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'title-'")).firstMatch
        XCTAssertTrue(series.waitForExistence(timeout: 15))
        series.tap()
        let episode = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'episode-'")).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 15))
        episode.tap()
        expectPlaying("the first episode", after: 6)
        XCTAssertTrue(app.staticTexts["playerSubtitle"].label.hasPrefix("S1 E1"), app.staticTexts["playerSubtitle"].label)
        app.buttons["playerNext"].tap()
        expectPlaying("the second episode", after: 8)
        XCTAssertTrue(app.staticTexts["playerSubtitle"].label.hasPrefix("S1 E2"), app.staticTexts["playerSubtitle"].label)
        app.buttons["playerOptions"].tap()
        XCTAssertTrue(app.staticTexts["Sound track"].waitForExistence(timeout: 10), "the two sound tracks are not offered")
        shot("33 tracks")
        app.buttons["Done"].tap()
        showControls()
        app.buttons["playerClose"].tap()
        XCTAssertTrue(app.buttons["continue"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["continue"].label.contains("S1 E2"), app.buttons["continue"].label)
        shot("34 series continue")
        back()
        back()
        back()

        // Home carries on with that episode, not with the list of episodes.
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'recent-2-'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "the series is not in Continue watching")
        shot("35 home with series")
        card.tap()
        expectPlaying("the episode from Home", after: 5)
        XCTAssertTrue(app.staticTexts["playerSubtitle"].label.hasPrefix("S1 E2"), app.staticTexts["playerSubtitle"].label)
        app.buttons["playerClose"].tap()

        // A recording of a programme that is over.
        XCTAssertTrue(app.buttons["tileCatchup"].waitForExistence(timeout: 10))
        app.buttons["tileCatchup"].tap()
        XCTAssertTrue(app.buttons["channel-1001"].waitForExistence(timeout: 15))
        app.buttons["channel-1001"].tap()
        let replay = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'replay-'")).firstMatch
        XCTAssertTrue(replay.waitForExistence(timeout: 15), "the guide offers no recording")
        replay.tap()
        expectPlaying("the recording", after: 8)
        shot("36 catch-up playing")
        app.buttons["playerClose"].tap()
    }

    /// Picks an entry from the menu at the top of a section. The menu's button is tapped
    /// again if nothing came of it: a tap made while a sheet is still leaving is lost.
    private func choose(_ entry: String) {
        let item = app.buttons[entry]
        for _ in 0..<3 where !item.exists {
            app.buttons["browseMenu"].tap()
            if item.waitForExistence(timeout: 4) { break }
        }
        XCTAssertTrue(item.exists, "the menu did not offer \(entry)")
        item.tap()
    }

    func testLocksAndHiddenCategories() {
        signInAndWait()
        app.buttons["tileLive"].tap()
        let sports = app.buttons["category-2"]
        XCTAssertTrue(sports.waitForExistence(timeout: 15))

        // Locking the first category sets the PIN.
        sports.press(forDuration: 1.3)
        app.buttons["Lock with the PIN"].tap()
        let field = app.secureTextFields["pinField"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("1234")
        app.buttons["pinOK"].tap()
        // On a slow simulator the sheet stays for seconds after OK, and a tap on what is
        // under it meanwhile goes nowhere.
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: field)
        waitForExpectations(timeout: 20)
        choose("Lock now")
        shot("40 locked category")
        back()
        let live = app.buttons["tileLive"]
        expectation(for: NSPredicate(format: "label CONTAINS '50 channels'"), evaluatedWith: live)
        waitForExpectations(timeout: 10)

        // A wrong PIN keeps it shut; the right one opens it.
        live.tap()
        XCTAssertTrue(sports.waitForExistence(timeout: 15))
        sports.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("0000")
        app.buttons["pinOK"].tap()
        XCTAssertTrue(app.staticTexts["Wrong PIN"].waitForExistence(timeout: 5))
        shot("41 wrong pin")
        field.tap()
        field.typeText("1234")
        app.buttons["pinOK"].tap()
        XCTAssertTrue(app.buttons["channel-1002"].waitForExistence(timeout: 15), "the right PIN did not open the category")
        back()

        // Hiding a category takes it off the list.
        XCTAssertTrue(app.buttons["category-3"].waitForExistence(timeout: 10))
        choose("Hide categories…")
        let toggle = app.switches["show-3"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        shot("42 hide categories")
        app.buttons["Done"].tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.buttons["category-3"])
        waitForExpectations(timeout: 10)
        XCTAssertTrue(app.buttons["category-4"].exists)
        shot("43 category hidden")
    }
}
