import XCTest
@testable import TempoCore

final class ApiTests: XCTestCase {
    func testLoginReadsAccountAndStreamOrigin() async throws {
        let panel = FakePanel()
        let a = try await XtreamApi(http: panel).login("  \(panel.url)/player_api.php ", "demo", "demo")
        XCTAssertEqual(a.baseUrl, "http://panel.test:8080/")
        XCTAssertEqual(a.origin, "http://panel.test:8080")
        XCTAssertEqual(a.status, "Active")
        XCTAssertEqual(a.expDate, 1_893_456_000)
        XCTAssertEqual(a.maxConnections, 2)
        XCTAssertEqual(a.label, "demo  @  panel.test:8080")
    }

    func testLoginRejectsBadPasswordAndNonPanels() async {
        let panel = FakePanel()
        let api = XtreamApi(http: panel)
        do {
            _ = try await api.login(panel.url, "demo", "wrong")
            XCTFail("signed in with a wrong password")
        } catch let e as XtreamError {
            XCTAssertTrue(e.badCredentials)
            XCTAssertEqual(e.message, "Wrong username or password")
        } catch {
            XCTFail("\(error)")
        }
        do {
            _ = try await api.login(panel.url + "/elsewhere", "demo", "demo")
            XCTFail("signed in to a page that is not there")
        } catch let e as XtreamError {
            XCTAssertEqual(e.message, "Server not found at that address (404)")
        } catch {
            XCTFail("\(error)")
        }
        do {
            _ = try await api.login("ht tp://nope", "demo", "demo")
            XCTFail("accepted an address that is not one")
        } catch let e as XtreamError {
            XCTAssertEqual(e.message, "That server address is not valid")
        } catch {
            XCTFail("\(error)")
        }
        panel.unreachable = true
        do {
            _ = try await api.login(panel.url, "demo", "demo")
            XCTFail("signed in to a server that is down")
        } catch let e as XtreamError {
            XCTAssertEqual(e.message, "could not connect to the provider")
        } catch {
            XCTFail("\(error)")
        }
    }

    func testLoginFollowsARedirectAndKeepsTheNewAddress() async throws {
        let panel = FakePanel()
        let a = try await XtreamApi(http: panel).login("http://\(panel.url)/old/", "demo", "demo")
        XCTAssertEqual(a.baseUrl, "http://panel.test:8080/")
    }

    func testAddressHelpers() {
        XCTAssertEqual(XtreamApi.normalizeBaseUrl("example.com"), "http://example.com/")
        XCTAssertEqual(XtreamApi.normalizeBaseUrl("HTTP://Example.com:80/"), "http://example.com/")
        XCTAssertEqual(XtreamApi.normalizeBaseUrl("https://example.com:8443/panel/get.php"), "https://example.com:8443/panel/")
        XCTAssertEqual(XtreamApi.normalizeBaseUrl("http://1.2.3.4:25461"), "http://1.2.3.4:25461/")
        XCTAssertNil(XtreamApi.normalizeBaseUrl("   "))

        let a = Account(baseUrl: "http://h/", username: "u s", password: "p", origin: "http://h:80", status: "Active", expDate: 0, maxConnections: 1)
        XCTAssertEqual(XtreamApi.liveUrl(a, 7, "ts"), "http://h:80/live/u%20s/p/7.ts")
        XCTAssertEqual(XtreamApi.liveUrl(a, 7, "m3u8"), "http://h:80/live/u%20s/p/7.m3u8")
        XCTAssertEqual(XtreamApi.movieUrl(a, 9, ""), "http://h:80/movie/u%20s/p/9.mp4")
        XCTAssertEqual(XtreamApi.episodeUrl(a, "33", "mkv"), "http://h:80/series/u%20s/p/33.mkv")

        XCTAssertEqual(XtreamApi.liveFormatOf("http://h/live/u/p/7.ts"), "ts")
        XCTAssertEqual(XtreamApi.liveFormatOf("http://h/live/u/p/7.m3u8?x=1"), "m3u8")
        XCTAssertNil(XtreamApi.liveFormatOf("http://h/movie/u/p/7.mkv"))
        XCTAssertEqual(XtreamApi.withLiveFormat("http://h/live/u/p/7.ts", "m3u8"), "http://h/live/u/p/7.m3u8")
        XCTAssertEqual(XtreamApi.withLiveFormat("http://h/live/u/p/7.m3u8?x=1", "ts"), "http://h/live/u/p/7.ts?x=1")
        XCTAssertEqual(XtreamApi.withLiveFormat("http://h/movie/u/p/7.mkv", "m3u8"), "http://h/movie/u/p/7.mkv")
    }

    func testAPasswordWithSymbolsReachesThePanelUnchanged() async throws {
        let panel = FakePanel()
        panel.password = "p+a ss&w=ord#é"
        let a = try await XtreamApi(http: panel).login(panel.url, "demo", "p+a ss&w=ord#é")
        XCTAssertEqual(a.password, "p+a ss&w=ord#é")
    }

    func testDetailsAndGuide() async throws {
        let panel = FakePanel()
        let api = XtreamApi(http: panel)
        let a = try await api.login(panel.url, "demo", "demo")
        let movie = try await api.movieDetail(a, 501)
        XCTAssertEqual(movie.plot, "Movie plot.")
        XCTAssertEqual(movie.rating, "7.5")
        XCTAssertEqual(movie.releaseDate, "2021-05-05")

        let show = try await api.seriesDetail(a, 900)
        XCTAssertEqual(show.seasons.map { $0.number }, [1, 2])
        XCTAssertEqual(show.seasons[0].episodes.map { $0.id }, ["9001", "9002"])
        XCTAssertEqual(show.episodes.map { $0.id }, ["9001", "9002", "9003"])
        XCTAssertEqual(show.episodes[0].label, "S1 E1  ·  Ep 1")

        let epg = try await api.shortEpg(a, 1001)
        XCTAssertEqual(epg.map { $0.title }, ["Evening News", "Weather"])
        XCTAssertEqual(epg[0].description, "Headlines")
        XCTAssertTrue(panel.paths.last!.contains("limit=8"))
    }

    func testSeriesDetailAcceptsAnArrayOfArrays() async throws {
        let panel = FakePanel(quirks: true)
        let api = XtreamApi(http: panel)
        let a = try await api.login(panel.url, "demo", "demo")
        let show = try await api.seriesDetail(a, 900)
        XCTAssertEqual(show.seasons.map { $0.number }, [1, 2])
        XCTAssertEqual(show.episodes.count, 3)
    }

    func testGuidePicksWhatIsOnAndTheFiveAfter() {
        func e(_ title: String, _ start: Int64, _ end: Int64) -> Epg { Epg(title: title, description: "", start: start, end: end) }
        let list = [
            e("past", 0, 100), e("now", 100, 200), e("a", 200, 300), e("a again", 200, 300), e("b", 300, 400),
            e("c", 400, 500), e("d", 500, 600), e("e", 600, 700), e("f", 700, 800),
        ]
        let guide = Guide.at(list.shuffled(), now: 150)
        XCTAssertEqual(guide.current?.title, "now")
        XCTAssertEqual(guide.next.count, 5)
        XCTAssertEqual(guide.next.map { $0.start }, [200, 300, 400, 500, 600])

        let gap = Guide.at([e("later", 500, 600)], now: 150)
        XCTAssertNil(gap.current)
        XCTAssertEqual(gap.next.map { $0.title }, ["later"])
    }

    func testCatchupAddresses() {
        let a = Account(baseUrl: "http://h/", username: "u", password: "p", origin: "http://h:80", status: "Active", expDate: 0, maxConnections: 1)
        let url = XtreamApi.timeshiftUrl(a, 1001, startRaw: "2026-01-01 08:30:00", startUnix: 0, minutes: 90)
        XCTAssertEqual(url, "http://h:80/timeshift/u/p/90/2026-01-01:08-30/1001.ts")
        XCTAssertEqual(XtreamApi.catchupWays(url).map { $0.url }, [
            "http://h:80/timeshift/u/p/90/2026-01-01:08-30/1001.ts",
            "http://h:80/timeshift/u/p/90/2026-01-01:08-30/1001.m3u8",
            "http://h:80/streaming/timeshift.php?username=u&password=p&stream=1001&start=2026-01-01:08-30&duration=90",
        ])
        XCTAssertTrue(XtreamApi.catchupWays("http://h:80/live/u/p/1001.ts").isEmpty)
        XCTAssertTrue(XtreamApi.timeshiftUrl(a, 5, startRaw: "", startUnix: 86_400 * 365, minutes: 0).contains("/timeshift/u/p/1/19"))
    }

    func testGuideTextIsDecoded() {
        XCTAssertEqual(XtreamApi.decodeText("RXZlbmluZyBOZXdz"), "Evening News")
        XCTAssertEqual(XtreamApi.decodeText("zpXOuc60zq7Pg861zrnPgg"), "Ειδήσεις")       // padding left off
        XCTAssertEqual(XtreamApi.decodeText("Plain title!"), "Plain title!")
        XCTAssertEqual(XtreamApi.decodeText(""), "")
    }

    func testPinHashMatchesSha256() {
        XCTAssertEqual(SHA256.hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256.hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(
            SHA256.hex(String(repeating: "a", count: 119)),
            "31eba51c313a5c08226adf18d4a359cfdfd8d2e816b13f4af952f7ea6584dcfb"
        )
    }
}

final class JSONTests: XCTestCase {
    func testValues() {
        let json = JSON.parse(Data(#" {"a":1,"b":"x\n\"y\" \u00e9 \ud83d\ude00","c":[true,false,null,-2.5e3],"d":{"e":{}}} "#.utf8))!
        XCTAssertEqual(json.str("a"), "1")
        XCTAssertEqual(json.str("b"), "x\n\"y\" é 😀")
        XCTAssertEqual(json["c"]?.items?.compactMap { $0.text }, ["1", "0", "-2.5e3"])
        XCTAssertNotNil(json.obj("d")?.obj("e"))
        XCTAssertNil(JSON.parse(Data("{\"a\":".utf8)))
        XCTAssertNil(JSON.parse(Data("<html>".utf8)))
    }

    private func rows(_ text: String, chunk: Int, only: Set<String>? = nil) throws -> [[String: String]] {
        var out: [[String: String]] = []
        let stream = RowStream(only: only) { out.append($0) }
        let bytes = Array(text.utf8)
        var at = 0
        while at < bytes.count {
            let end = min(at + chunk, bytes.count)
            try stream.feed(Data(bytes[at..<end]))
            at = end
        }
        try stream.finish()
        return out
    }

    func testRowsArriveWhateverThePieceSize() throws {
        let text = #" [{"id":1,"name":"A {tricky} \"name\" ]","skip":{"x":[1,2,{"y":"}"}]},"ok":true,"none":null},"#
            + #" {"id":"2","name":"Β","list":[1,2]} , 5, "stray", [1] ]"#
        for chunk in [1, 2, 3, 7, 64, 4096] {
            let got = try rows(text, chunk: chunk)
            XCTAssertEqual(got.count, 2, "piece size \(chunk)")
            XCTAssertEqual(got[0], ["id": "1", "name": "A {tricky} \"name\" ]", "ok": "1"])
            XCTAssertEqual(got[1], ["id": "2", "name": "Β"])
        }
    }

    func testObjectShapedListsAndFieldFilter() throws {
        let got = try rows(#"{"7":{"id":7,"name":"x","big":"y"},"8":{"id":8,"name":"z"}}"#, chunk: 5, only: ["id"])
        XCTAssertEqual(got, [["id": "7"], ["id": "8"]])
    }

    func testEmptyAndOddReplies() throws {
        XCTAssertEqual(try rows("", chunk: 8).count, 0)
        XCTAssertEqual(try rows("[]", chunk: 8).count, 0)
        XCTAssertEqual(try rows("false", chunk: 8).count, 0)
        XCTAssertEqual(try rows("\u{FEFF}[{\"a\":1}]", chunk: 2).count, 1)
        XCTAssertThrowsError(try rows("<html><body>Blocked</body></html>", chunk: 8))
        XCTAssertThrowsError(try rows(#"[{"id":1},{"id":2"#, chunk: 8))
    }
}
