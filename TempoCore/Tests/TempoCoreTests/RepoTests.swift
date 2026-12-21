import XCTest
@testable import TempoCore

final class RepoTests: XCTestCase {
    func testSyncImportsEverythingAndQueriesWork() async throws {
        let b = Bench()
        try await b.signIn()
        XCTAssertTrue(b.repo.needsSync())
        await b.repo.sync()
        XCTAssertEqual(b.repo.sync, .idle)
        XCTAssertFalse(b.repo.needsSync())
        let db = b.repo.db
        XCTAssertEqual(db.count(Kind.live), 50)
        XCTAssertEqual(db.count(Kind.movie), 1)
        XCTAssertEqual(db.count(Kind.series), 1)
        XCTAssertEqual(db.archiveCount(), 1)
        // The category the panel lists but has nothing in is left out.
        XCTAssertEqual(db.categories(Kind.live), [Category(id: "1", name: "News", count: 25), Category(id: "2", name: "Sports", count: 25)])

        let all = db.items(Kind.live)
        XCTAssertEqual(all.count, 50)
        XCTAssertEqual(all.first?.name, "Channel 1 SD")
        XCTAssertEqual(all.first?.archive, 3)
        XCTAssertEqual(db.items(Kind.live, cat: "2", limit: 10, offset: 20).map { $0.id }, [1042, 1044, 1046, 1048, 1050])
        XCTAssertEqual(db.items(Kind.live, query: "sd 7").map { $0.id }, [1007, 1017, 1027, 1037, 1047])
        XCTAssertEqual(db.items(Kind.live, archiveOnly: true).map { $0.id }, [1001])
        XCTAssertEqual(db.item(Kind.movie, 501)?.ext, "mkv")
        XCTAssertEqual(db.item(Kind.series, 900)?.name, "Test Show")
        XCTAssertEqual(db.itemByNum(Kind.live, 12)?.id, 1012)
        XCTAssertNil(db.item(Kind.live, 4))
    }

    func testFavouritesAndResumeSurviveARefresh() async throws {
        let b = Bench()
        try await b.signIn()
        await b.repo.sync()
        let db = b.repo.db
        db.setFav(Kind.live, 1003, true)
        db.saveProgress("m501", pos: 60_000, dur: 600_000)
        db.touchRecent(Kind.live, 1005)
        await b.repo.sync()
        await b.repo.sync([Kind.live])
        XCTAssertEqual(db.items(Kind.live, favOnly: true).map { $0.id }, [1003])
        XCTAssertEqual(db.favCount(Kind.live), 1)
        XCTAssertTrue(db.item(Kind.live, 1003)!.fav)
        XCTAssertEqual(db.progress("m501")?.pos, 60_000)
        XCTAssertEqual(db.items(Kind.live, recentOnly: true).map { $0.id }, [1005])
        XCTAssertEqual(db.count(Kind.live), 50)
        XCTAssertEqual(db.stored(Kind.live), 50)
    }

    func testSeveralFavouritesAreSetAndClearedTogether() async throws {
        let b = Bench()
        try await b.signIn()
        await b.repo.sync()
        let db = b.repo.db
        db.setFav(Kind.live, 1003, true)

        // One already there, three new, and the same id twice: each ends up there once.
        db.setFavs(Kind.live, [1003, 1001, 1007, 1010, 1001], true)
        XCTAssertEqual(db.favCount(Kind.live), 4)
        XCTAssertEqual(Set(db.items(Kind.live, favOnly: true).map { $0.id }), [1001, 1003, 1007, 1010])
        XCTAssertEqual(db.favCount(Kind.movie), 0, "another section is not touched")

        // Taking some out leaves the rest; one that was never a favourite is no trouble.
        db.setFavs(Kind.live, [1001, 1010, 1020], false)
        XCTAssertEqual(db.items(Kind.live, favOnly: true).map { $0.id }.sorted(), [1003, 1007])
        db.setFavs(Kind.live, [], true)
        XCTAssertEqual(db.favCount(Kind.live), 2)

        // A whole list at once.
        db.setFavs(Kind.live, db.items(Kind.live).map { $0.id }, true)
        XCTAssertEqual(db.favCount(Kind.live), 50)
        db.setFavs(Kind.live, db.items(Kind.live, cat: "1").map { $0.id }, false)
        XCTAssertEqual(db.favCount(Kind.live), 25)
        XCTAssertTrue(db.items(Kind.live, favOnly: true).allSatisfy { $0.fav })
    }

    func testSyncHandlesObjectShapedListsAndTextIds() async throws {
        let b = Bench(channels: 9, quirks: true)
        try await b.signIn()
        await b.repo.sync()
        XCTAssertEqual(b.repo.db.items(Kind.live).map { $0.id }, Array(1001...1009))
    }

    func testSyncCopesWithALargeList() async throws {
        let b = Bench(channels: 30_000)
        b.panel.chunk = 16 * 1024
        try await b.signIn()
        await b.repo.sync([Kind.live])
        let db = b.repo.db
        XCTAssertEqual(db.count(Kind.live), 30_000)
        XCTAssertEqual(db.items(Kind.live, limit: 3, offset: 29_997).map { $0.id }, [30_998, 30_999, 31_000])
        // A second refresh replaces the list without ever showing a half-written one.
        await b.repo.sync([Kind.live])
        XCTAssertEqual(db.stored(Kind.live), 30_000)
        XCTAssertEqual(db.items(Kind.live, limit: 1).first?.id, 1001)
    }

    func testAListThatFailsIsTriedAgainAndTheReasonIsKept() async throws {
        let b = Bench()
        try await b.signIn()
        // Movies fail once: the retry gets them.
        b.panel.failing["get_vod_streams"] = 1
        var states: [SyncState] = []
        let watching = b.repo.observe { [repo = b.repo] change in
            if change == .sync { states.append(repo.sync) }
        }
        await b.repo.sync()
        XCTAssertEqual(b.repo.sync, .idle)
        XCTAssertEqual(b.repo.db.count(Kind.movie), 1)
        XCTAssertNil(b.repo.lastSyncError(Kind.movie))
        XCTAssertEqual(b.panel.requests("get_vod_streams"), 2)
        XCTAssertTrue(states.contains(.running(done: 0, total: 3, now: Kind.live, queued: [Kind.movie, Kind.series])))
        XCTAssertTrue(states.contains(.running(done: 2, total: 3, now: -1, queued: [Kind.movie])))
        _ = watching

        // Series fail every time: the others land, and the reason is there to read.
        b.panel.failing["get_series"] = -1
        await b.repo.sync()
        XCTAssertEqual(b.repo.sync, .failed("Series (HTTP 500 for get_series)"))
        XCTAssertEqual(b.repo.lastSyncError(Kind.series), "HTTP 500 for get_series")
        XCTAssertEqual(b.panel.requests("get_series"), 1 + 3)
        XCTAssertEqual(b.repo.db.count(Kind.series), 1, "the list from before is kept")
        XCTAssertEqual(b.repo.staleKinds(), [])

        // Everything fails alike: said once, and not retried.
        b.panel.failing = [:]
        b.panel.unreachable = true
        await b.repo.sync()
        XCTAssertEqual(b.repo.sync, .failed("could not connect to the provider"))
        b.panel.unreachable = false
        await b.repo.sync()
        XCTAssertEqual(b.repo.sync, .idle)
        XCTAssertNil(b.repo.lastSyncError(Kind.series))
    }

    func testAnEmptyOrCutOffReplyDoesNotReplaceAList() async throws {
        let b = Bench()
        try await b.signIn()
        await b.repo.sync()
        b.panel.blank = ["get_live_streams"]
        await b.repo.sync([Kind.live])
        XCTAssertEqual(b.repo.sync, .failed("the provider sent an empty list"))
        XCTAssertEqual(b.repo.db.count(Kind.live), 50)

        b.panel.blank = []
        b.panel.cut = ["get_live_streams"]
        await b.repo.sync([Kind.live])
        XCTAssertEqual(b.repo.sync, .failed("Unreadable reply for get_live_streams"))
        XCTAssertEqual(b.repo.db.count(Kind.live), 50)
        XCTAssertEqual(b.repo.db.stored(Kind.live), 50)
    }

    func testOneSectionCanBeRefreshedOnItsOwn() async throws {
        let b = Bench()
        try await b.signIn()
        await b.repo.sync([Kind.movie])
        XCTAssertEqual(b.repo.db.count(Kind.movie), 1)
        XCTAssertEqual(b.repo.db.count(Kind.live), 0)
        XCTAssertEqual(b.panel.requests("get_live_streams"), 0)
        XCTAssertGreaterThan(b.repo.lastSync(Kind.movie), 0)
        XCTAssertEqual(b.repo.lastSync(Kind.live), 0)
        XCTAssertEqual(b.repo.lastSync, 0)
        XCTAssertEqual(b.repo.staleKinds(), [Kind.live, Kind.series])
    }

    func testRefreshIntervalDecidesWhichListsAreOld() async throws {
        let b = Bench()
        try await b.signIn()
        await b.repo.sync()
        XCTAssertEqual(b.repo.refreshHours, 6)
        let later = Repo.nowMs() + 7 * 60 * 60 * 1000
        XCTAssertEqual(b.repo.staleKinds(now: later), Repo.all)
        b.repo.refreshHours = 12
        XCTAssertEqual(b.repo.staleKinds(now: later), [])
    }

    func testSortingRecentsCatchupAndLocks() async throws {
        let b = Bench(channels: 6)
        try await b.signIn()
        await b.repo.sync()
        let db = b.repo.db
        XCTAssertEqual(db.items(Kind.live, sort: Db.sortZA).first?.name, "Channel 6 HD")
        XCTAssertEqual(db.items(Kind.live, sort: Db.sortAZ).first?.name, "Channel 1 SD")
        XCTAssertEqual(db.items(Kind.live, sort: Db.sortNewest).first?.id, 1006)

        db.touchRecent(Kind.live, 1002)
        db.touchRecent(Kind.live, 1004)
        try await Task.sleep(nanoseconds: 3_000_000)
        db.touchRecent(Kind.live, 1002)
        XCTAssertEqual(db.items(Kind.live, recentOnly: true).map { $0.id }, [1002, 1004])
        db.removeRecent(Kind.live, 1002)
        XCTAssertEqual(db.recentCount(Kind.live), 1)
        db.clearRecent(Kind.live)
        XCTAssertEqual(db.recentCount(Kind.live), 0)

        XCTAssertFalse(b.repo.hasPin)
        XCTAssertFalse(b.repo.hideLocked)
        b.repo.setPin("1234")
        XCTAssertTrue(b.repo.checkPin("1234"))
        XCTAssertFalse(b.repo.checkPin("0000"))
        db.setLocked(Kind.live, "2", true)
        XCTAssertEqual(db.lockedCategories(Kind.live), ["2"])
        XCTAssertTrue(b.repo.hideLocked)
        XCTAssertEqual(db.items(Kind.live, hideLocked: b.repo.hideLocked).map { $0.id }, [1001, 1003, 1005])
        XCTAssertEqual(db.count(Kind.live, hideLocked: true), 3)
        XCTAssertNil(db.itemByNum(Kind.live, 2, hideLocked: true))
        XCTAssertEqual(db.search(Kind.live, "channel", limit: 10, hideLocked: true).count, 3)
        b.repo.unlocked = true
        XCTAssertFalse(b.repo.hideLocked)
        b.repo.setPin(nil)
        XCTAssertFalse(b.repo.hasPin)
    }

    func testHiddenCategoriesLeaveListsSearchAndCounts() async throws {
        let b = Bench(channels: 10)
        try await b.signIn()
        await b.repo.sync()
        let db = b.repo.db
        db.setFav(Kind.live, 1002, true)
        db.setHidden(Kind.live, "2", true)
        XCTAssertEqual(db.hiddenCategories(Kind.live), ["2"])
        XCTAssertEqual(db.hiddenCount(Kind.live), 1)
        XCTAssertEqual(db.count(Kind.live), 5)
        XCTAssertEqual(db.categories(Kind.live).map { $0.id }, ["1"])
        XCTAssertEqual(db.categories(Kind.live, includeHidden: true).map { $0.id }, ["1", "2"])
        XCTAssertEqual(db.items(Kind.live).count, 5)
        XCTAssertEqual(db.search(Kind.live, "HD", limit: 10).count, 0)
        XCTAssertEqual(db.searchCount(Kind.live, "channel"), 5)
        // Asked for by id, and picked by hand, they still show.
        XCTAssertEqual(db.items(Kind.live, cat: "2").count, 5)
        XCTAssertEqual(db.items(Kind.live, favOnly: true).map { $0.id }, [1002])
        db.setHiddenAll(Kind.live, [])
        XCTAssertEqual(db.count(Kind.live), 10)
        db.setHiddenAll(Kind.live, ["1", "2"])
        XCTAssertEqual(db.count(Kind.live), 0)
    }

    func testSearchMatchesWordsInAnyOrderAndRanks() async throws {
        let b = Bench(channels: 30)
        try await b.signIn()
        await b.repo.sync()
        let db = b.repo.db
        XCTAssertEqual(db.search(Kind.live, "hd 2", limit: 50).map { $0.id }, [1002, 1012, 1020, 1022, 1024, 1026, 1028])
        XCTAssertEqual(db.search(Kind.live, "CHANNEL 3", limit: 2).map { $0.id }, [1003, 1030])
        XCTAssertEqual(db.searchCount(Kind.live, "channel 3"), 4)
        XCTAssertEqual(db.search(Kind.live, "   ", limit: 5).count, 0)
        XCTAssertEqual(db.search(Kind.live, "100%_", limit: 5).count, 0)
        XCTAssertEqual(db.search(Kind.movie, "test", limit: 5).map { $0.id }, [501])
    }

    func testStreamFormatFallbackIsRememberedForTheSession() async throws {
        let b = Bench()
        try await b.signIn()
        let repo = b.repo
        XCTAssertEqual(repo.liveFormat, "ts")
        XCTAssertEqual(repo.formatFor(1), "ts")
        repo.reportFormat(1, format: "m3u8", firstChoice: "ts")
        XCTAssertEqual(repo.formatFor(1), "m3u8")
        XCTAssertEqual(repo.formatFor(2), "ts", "one channel does not decide for the rest")
        repo.reportFormat(2, format: "m3u8", firstChoice: "ts")
        XCTAssertEqual(repo.formatFor(3), "m3u8", "two in a row do")
        repo.liveFormat = "ts"
        XCTAssertEqual(repo.formatFor(3), "ts", "choosing the setting again starts over")
        repo.reportFormat(4, format: "m3u8", firstChoice: "ts")
        repo.reportFormat(5, format: "ts", firstChoice: "ts")
        repo.reportFormat(6, format: "m3u8", firstChoice: "ts")
        XCTAssertEqual(repo.formatFor(7), "ts")
    }

    func testGuideIsKeptForAWhileAndShifted() async throws {
        let b = Bench()
        try await b.signIn()
        let first = await b.repo.epg(1001)
        _ = await b.repo.epg(1001)
        XCTAssertEqual(first.map { $0.title }, ["Evening News", "Weather"])
        XCTAssertEqual(b.panel.requests("get_short_epg"), 1)
        b.repo.epgShift = 2
        let shifted = await b.repo.epg(1001)
        XCTAssertEqual(b.panel.requests("get_short_epg"), 2)
        XCTAssertEqual(shifted[0].start - first[0].start, 7200)

        b.panel.longGuide = true
        b.repo.forgetGuide()
        let now = Int64(Date().timeIntervalSince1970) + 7200
        let guide = Guide.at(await b.repo.epg(1001), now: now)
        XCTAssertEqual(guide.current?.title, "Evening News")
        XCTAssertEqual(guide.next.map { $0.title }, ["Weather", "Quiz Hour", "Documentary", "Football", "Late Film"])

        b.repo.epgShift = 0
        let table = try await b.repo.epgTable(1001)
        XCTAssertEqual(table.map { $0.title }, ["Morning Show", "Evening News", "Weather"])
        XCTAssertTrue(table[0].archived)
        XCTAssertEqual(table[0].startRaw, "2026-01-01 08:30:00")
        b.panel.unreachable = true
        let none = await b.repo.epg(1002)
        XCTAssertEqual(none, [])
    }

    func testAGuideThatCouldNotBeFetchedIsAskedForAgain() async throws {
        let b = Bench()
        try await b.signIn()
        b.panel.failing["get_short_epg"] = 1
        let failed = await b.repo.epg(1001)
        XCTAssertEqual(failed, [])
        let second = await b.repo.epg(1001)
        XCTAssertEqual(second.map { $0.title }, ["Evening News", "Weather"])
        XCTAssertEqual(b.panel.requests("get_short_epg"), 2)

        // One given up on because the viewer changed channel is not remembered either.
        b.repo.forgetGuide()
        let repo = b.repo
        let abandoned = Task { await repo.epg(1001) }
        abandoned.cancel()
        _ = await abandoned.value
        let after = await b.repo.epg(1001)
        XCTAssertEqual(after.map { $0.title }, ["Evening News", "Weather"])
    }

    func testTheEpisodeASeriesWasLeftOnIsKept() async throws {
        let b = Bench()
        try await b.signIn()
        await b.repo.sync()
        let db = b.repo.db
        XCTAssertNil(db.lastEpisode(900))
        db.setLastEpisode(900, "9001", "S1 E1  ·  Ep 1")
        XCTAssertEqual(db.lastEpisode(900), LastEpisode(episode: "9001", label: "S1 E1  ·  Ep 1", done: false))
        db.markEpisodeDone(900, "9001")
        XCTAssertEqual(db.lastEpisode(900)?.done, true)
        XCTAssertEqual(db.lastEpisode(900)?.wasLast, false)
        db.markEpisodeDone(900, "other")
        db.setLastEpisode(900, "9003", "S2 E1")
        db.markEpisodeDone(900, "9003", wasLast: true)
        XCTAssertEqual(db.lastEpisode(900)?.wasLast, true)
    }

    func testContinueWatchingListsMoviesSeriesThenChannels() async throws {
        let b = Bench()
        b.panel.movies = 3
        try await b.signIn()
        await b.repo.sync()
        let db = b.repo.db
        XCTAssertEqual(b.repo.continueWatching(), [])
        db.saveProgress("m501", pos: 300_000, dur: 600_000)
        try await Task.sleep(nanoseconds: 3_000_000)
        db.saveProgress("m502", pos: 5_000, dur: 600_000)          // barely started: not listed
        db.saveProgress("m503", pos: 599_000, dur: 600_000)
        db.touchRecent(Kind.series, 900)
        db.setLastEpisode(900, "9002", "S1 E2  ·  Ep 2")
        db.saveProgress("e9002", pos: 100_000, dur: 400_000)
        db.touchRecent(Kind.live, 1004)

        let list = b.repo.continueWatching()
        XCTAssertEqual(list.map { $0.item.id }, [503, 501, 900, 1004])
        XCTAssertEqual(list.map { $0.percent }, [99, 50, 25, nil])
        XCTAssertEqual(list.map { $0.tag }, ["Resume movie", "Resume movie", "Continue  ·  S1 E2", "Live TV"])

        db.markEpisodeDone(900, "9002")
        XCTAssertEqual(b.repo.continueWatching()[2].tag, "Next after S1 E2")
        XCTAssertNil(b.repo.continueWatching()[2].percent)
        db.markEpisodeDone(900, "9002", wasLast: true)
        XCTAssertEqual(b.repo.continueWatching()[2].tag, "Watched to S1 E2")

        b.repo.removeFromContinueWatching(list[1].item)
        b.repo.removeFromContinueWatching(list[2].item)
        b.repo.removeFromContinueWatching(list[3].item)
        XCTAssertEqual(b.repo.continueWatching().map { $0.item.id }, [503])
        XCTAssertNil(db.progress("m501"))
    }

    func testSeveralUsersCanBeKeptSwitchedEditedAndRemoved() async throws {
        let b = Bench()
        try await b.signIn()
        await b.repo.sync()
        b.repo.db.setFav(Kind.live, 1001, true)
        b.repo.setPin("1111")
        b.repo.unlocked = true

        b.panel.username = "second"
        try await b.repo.login(b.panel.url, "second", "demo")
        XCTAssertEqual(b.repo.accounts.map { $0.id }, [0, 1])
        XCTAssertEqual(b.repo.account?.id, 1)
        XCTAssertFalse(b.repo.unlocked, "the PIN is asked for again after a change of user")
        XCTAssertEqual(b.repo.db.count(Kind.live), 0, "each user has their own library")
        XCTAssertEqual(b.repo.lastSync, 0)
        await b.repo.sync()
        XCTAssertEqual(b.repo.db.favCount(Kind.live), 0)

        b.repo.switchTo(0)
        XCTAssertEqual(b.repo.account?.username, "demo")
        XCTAssertEqual(b.repo.db.favCount(Kind.live), 1)

        // Closing and opening the app keeps the users and which one was in use.
        let again = b.reopened()
        XCTAssertEqual(again.accounts.map { $0.username }, ["demo", "second"])
        XCTAssertEqual(again.account?.id, 0)
        XCTAssertEqual(again.accounts[0].password, "demo")

        // A new password for the same user: nothing stored is lost, nothing is fetched again.
        b.panel.username = "demo"
        b.panel.password = "changed"
        do {
            try await b.repo.editAccount(b.panel.url, "demo", "wrong")
            XCTFail("saved a password the provider refuses")
        } catch {
            XCTAssertEqual(b.repo.account?.password, "demo")
        }
        let synced = b.repo.lastSync(Kind.live)
        var moved = try await b.repo.editAccount(b.panel.url, "demo", "changed")
        XCTAssertFalse(moved)
        XCTAssertEqual(b.repo.account?.password, "changed")
        XCTAssertEqual(b.repo.account?.id, 0)
        XCTAssertEqual(b.repo.lastSync(Kind.live), synced)
        XCTAssertEqual(b.repo.db.favCount(Kind.live), 1)

        // Details that belong to another saved user are refused.
        b.panel.username = "second"
        do {
            try await b.repo.editAccount(b.panel.url, "second", "changed")
            XCTFail("two users with the same sign-in")
        } catch let e as XtreamError {
            XCTAssertEqual(e.message, "That server and username are already saved as another user")
        }

        // A new username: the lists count as never fetched, favourites stay.
        b.panel.username = "renamed"
        moved = try await b.repo.editAccount(b.panel.url, "renamed", "changed")
        XCTAssertTrue(moved)
        XCTAssertEqual(b.repo.lastSync(Kind.live), 0)
        XCTAssertEqual(b.repo.db.favCount(Kind.live), 1)
        XCTAssertEqual(b.repo.accounts.map { $0.username }, ["renamed", "second"])

        // Removing a user that is not the current one leaves the current one alone.
        b.repo.remove(1)
        XCTAssertEqual(b.repo.accounts.map { $0.id }, [0])
        XCTAssertEqual(b.repo.account?.id, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.folder.appendingPathComponent("catalogue_1.db").path))
        // Removing the last one leaves nobody signed in.
        b.repo.logout()
        XCTAssertNil(b.repo.account)
        XCTAssertEqual(b.repo.accounts, [])
        XCTAssertEqual(b.reopened().accounts, [])
        XCTAssertEqual(b.repo.db.count(Kind.live), 0)
    }

    func testUserAgentCanBeChangedAndPutBack() async throws {
        let b = Bench()
        try await b.signIn()
        XCTAssertEqual(b.panel.agents["login"], "IPTVSmartersPlayer")
        b.repo.userAgent = "  My\nPlayer/1.0  "
        XCTAssertEqual(b.repo.userAgent, "MyPlayer/1.0")
        await b.repo.sync([Kind.live])
        _ = await b.repo.epg(1001)
        XCTAssertEqual(b.panel.agents["get_live_streams"], "MyPlayer/1.0")
        XCTAssertEqual(b.panel.agents["get_short_epg"], "MyPlayer/1.0")
        XCTAssertEqual(b.reopened().userAgent, "MyPlayer/1.0")
        b.repo.userAgent = ""
        XCTAssertEqual(b.repo.userAgent, XtreamApi.defaultUserAgent)
        XCTAssertEqual(Choices.userAgent(b.repo.userAgent), "Standard")
    }

    func testDefaultsAndCacheClearing() async throws {
        let b = Bench()
        let repo = b.repo
        XCTAssertEqual(repo.liveFormat, "ts")
        XCTAssertFalse(repo.time24)
        XCTAssertEqual(repo.refreshHours, 6)
        XCTAssertEqual(repo.cacheClearDays, 3)
        XCTAssertEqual(repo.cacheLimitMb, 0)
        XCTAssertTrue(repo.autoRefresh)
        XCTAssertTrue(repo.autoNext)
        // Nothing is stored for a setting added later: it reads as its default, and a
        // choice made since is there after the app is opened again.
        XCTAssertNil(b.store.bool("live_preview"))
        XCTAssertTrue(repo.livePreview)
        repo.livePreview = false
        XCTAssertFalse(b.reopened().livePreview)
        XCTAssertEqual(repo.clock().string(from: Date(timeIntervalSince1970: 0)).count >= 7, true)

        let day: Int64 = 24 * 60 * 60 * 1000
        let start: Int64 = 1_000_000_000_000
        XCTAssertFalse(repo.cacheIsDue(sizeBytes: 500_000_000, now: start), "the first look only starts the count")
        XCTAssertFalse(repo.cacheIsDue(sizeBytes: 0, now: start + 2 * day))
        XCTAssertTrue(repo.cacheIsDue(sizeBytes: 0, now: start + 3 * day))
        repo.cacheClearedAt = start + 3 * day
        XCTAssertFalse(repo.cacheIsDue(sizeBytes: 0, now: start + 4 * day))
        repo.cacheLimitMb = 50
        XCTAssertFalse(repo.cacheIsDue(sizeBytes: 40 * 1024 * 1024, now: start + 4 * day))
        XCTAssertTrue(repo.cacheIsDue(sizeBytes: 60 * 1024 * 1024, now: start + 4 * day))
        repo.cacheClearDays = 0
        repo.cacheLimitMb = 0
        XCTAssertFalse(repo.cacheIsDue(sizeBytes: 900 * 1024 * 1024, now: start + 400 * day))

        repo.time24 = true
        XCTAssertEqual(repo.clock().dateFormat, "HH:mm")
    }

    func testRequestsMadeDuringARefreshRunAfterIt() async throws {
        let b = Bench(channels: 2000)
        try await b.signIn()
        async let first: Void = b.repo.sync([Kind.live])
        async let second: Void = b.repo.sync([Kind.movie])
        _ = await (first, second)
        // Whichever call got there first did the work of both.
        for _ in 0..<200 where b.repo.sync.isRunning { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(b.repo.db.count(Kind.live), 2000)
        XCTAssertEqual(b.repo.db.count(Kind.movie), 1)
        XCTAssertEqual(b.repo.sync, .idle)
    }
}
