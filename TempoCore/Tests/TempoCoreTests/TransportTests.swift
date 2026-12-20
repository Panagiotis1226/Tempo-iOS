import XCTest
@testable import TempoCore

/// The real network path, against Tools/mock_panel.py. Runs only when TEMPO_TEST_PANEL holds
/// the panel's address, e.g. TEMPO_TEST_PANEL=127.0.0.1:8080.
final class TransportTests: XCTestCase {
    func testSignInRefreshAndGuideOverPlainHttp() async throws {
        guard let panel = ProcessInfo.processInfo.environment["TEMPO_TEST_PANEL"], !panel.isEmpty else {
            throw XCTSkip("no panel to talk to")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tempo-net-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = Repo(store: MemoryStore(), http: URLSessionTransport(), bulkHttp: URLSessionTransport(), directory: folder)

        do {
            try await repo.login(panel, "demo", "nope")
            XCTFail("signed in with a wrong password")
        } catch let e as XtreamError {
            XCTAssertTrue(e.badCredentials)
        }
        let account = try await repo.login(panel, "demo", "demo")
        XCTAssertTrue(account.baseUrl.hasPrefix("http://"))
        await repo.sync()
        XCTAssertEqual(repo.sync, .idle)
        XCTAssertGreaterThan(repo.db.count(Kind.live), 0)
        XCTAssertGreaterThan(repo.db.count(Kind.movie), 0)
        XCTAssertGreaterThan(repo.db.count(Kind.series), 0)
        XCTAssertEqual(repo.db.archiveCount(), 1)

        let guide = Guide.at(await repo.epg(1001), now: Int64(Date().timeIntervalSince1970))
        XCTAssertNotNil(guide.current)
        XCTAssertEqual(guide.next.count, 5)
        let show = try await repo.api.seriesDetail(account, 900)
        XCTAssertEqual(show.seasons.map { $0.episodes.count }, [3, 2])
        let table = try await repo.epgTable(1001)
        XCTAssertTrue(table.contains { $0.archived })

        do {
            try await repo.login("127.0.0.1:9", "demo", "demo")
            XCTFail("signed in to a port nothing listens on")
        } catch let e as XtreamError {
            XCTAssertFalse(e.message.isEmpty)
        }
    }
}
