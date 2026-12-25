import XCTest
@testable import TempoCore

final class UpdatesTests: XCTestCase {
    private let sum = String(repeating: "ab", count: 32)

    private func release(_ build: Int) -> Updates.Release {
        Updates.Release(build: build, title: "Build \(build)", notes: "", page: "p", download: "d", size: 1, sha256: nil)
    }

    func test_the_build_is_read_from_the_name_of_the_file() {
        XCTAssertEqual(Updates.build(inAsset: "Tempo-mac-27.zip"), 27)
        XCTAssertEqual(Updates.build(inAsset: Updates.assetName(build: 1204)), 1204)
        // Anything else attached to a release is not the Mac app.
        for name in ["Tempo-unsigned.ipa", "Tempo-mac-unsigned.zip", "Tempo-mac-.zip", "Tempo-mac-0.zip",
                     "Tempo-mac-12.zip.sha256", "Tempo-mac--3.zip", "Tempo-mac-1e3.zip", "tempo-mac-5.zip",
                     "Tempo-mac-99999999999999999999.zip"] {
            XCTAssertNil(Updates.build(inAsset: name), name)
        }
    }

    func test_a_release_is_read_with_its_file_and_its_checksum() throws {
        let json = """
        {"tag_name":"mac-31","name":"Winter","html_url":"https://github.com/o/r/releases/tag/mac-31",
         "body":"\\n  Faster lists.\\n","assets":[
           {"name":"Tempo-unsigned.ipa","size":5,"browser_download_url":"https://github.com/o/r/a.ipa"},
           {"name":"Tempo-mac-31.zip","size":49123456,"digest":"sha256:\(sum.uppercased())",
            "browser_download_url":"https://github.com/o/r/releases/download/mac-31/Tempo-mac-31.zip"}]}
        """
        let found = try XCTUnwrap(Updates.release(from: Data(json.utf8)))
        XCTAssertEqual(found.build, 31)
        XCTAssertEqual(found.title, "Winter")
        XCTAssertEqual(found.notes, "Faster lists.")
        XCTAssertEqual(found.page, "https://github.com/o/r/releases/tag/mac-31")
        XCTAssertEqual(found.download, "https://github.com/o/r/releases/download/mac-31/Tempo-mac-31.zip")
        XCTAssertEqual(found.size, 49_123_456)
        XCTAssertEqual(found.sha256, sum)
    }

    func test_a_release_without_a_name_or_a_checksum_is_still_a_release() throws {
        let json = """
        {"tag_name":"v9","name":"","assets":[
           {"name":"Tempo-mac-8.zip","digest":"md5:abc","browser_download_url":"https://x/8.zip"},
           {"name":"Tempo-mac-9.zip","digest":null,"browser_download_url":"https://x/9.zip"}]}
        """
        let found = try XCTUnwrap(Updates.release(from: Data(json.utf8)))
        XCTAssertEqual(found.build, 9, "of two Mac files the newer one is the release")
        XCTAssertEqual(found.title, "v9")
        XCTAssertNil(found.sha256)
        XCTAssertEqual(found.notes, "")
    }

    func test_a_release_with_no_mac_app_and_answers_that_are_not_releases_give_nothing() {
        XCTAssertNil(Updates.release(from: Data(#"{"tag_name":"ios-3","assets":[{"name":"Tempo-unsigned.ipa","browser_download_url":"https://x/a"}]}"#.utf8)))
        XCTAssertNil(Updates.release(from: Data(#"{"tag_name":"mac-3","assets":[{"name":"Tempo-mac-3.zip"}]}"#.utf8)), "a file with nowhere to get it from")
        XCTAssertNil(Updates.release(from: Data(#"{"message":"Not Found","status":"404"}"#.utf8)))
        XCTAssertNil(Updates.release(from: Data("<html>rate limited</html>".utf8)))
        XCTAssertNil(Updates.release(from: Data()))
    }

    func test_the_newest_passing_run_is_read() {
        let json = #"{"total_count":2,"workflow_runs":[{"run_number":26,"html_url":"https://github.com/o/r/actions/runs/1"},{"run_number":27,"html_url":"https://github.com/o/r/actions/runs/2","conclusion":"success"},{"run_number":99}]}"#
        XCTAssertEqual(Updates.build(from: Data(json.utf8)), Updates.Build(number: 27, page: "https://github.com/o/r/actions/runs/2"))
        XCTAssertNil(Updates.build(from: Data(#"{"total_count":0,"workflow_runs":[]}"#.utf8)))
        XCTAssertNil(Updates.build(from: Data(#"{"message":"API rate limit exceeded"}"#.utf8)))
    }

    func test_a_newer_release_is_offered_for_installing() {
        let newer = release(31)
        XCTAssertEqual(Updates.offer(current: 27, release: newer, released: true, build: nil, asked: false), .install(newer))
        // Also when CI has gone further still: the release is what the app can install.
        let build = Updates.Build(number: 40, page: "p")
        XCTAssertEqual(Updates.offer(current: 27, release: newer, released: true, build: build, asked: true), .install(newer))
    }

    func test_nothing_is_offered_to_someone_on_the_newest() {
        let build = Updates.Build(number: 31, page: "p")
        XCTAssertEqual(Updates.offer(current: 31, release: release(31), released: true, build: build, asked: true), .none)
        XCTAssertEqual(Updates.offer(current: 35, release: release(31), released: true, build: build, asked: true), .none)
        XCTAssertEqual(Updates.offer(current: 31, release: nil, released: false, build: nil, asked: true), .none)
    }

    func test_a_build_from_ci_is_offered_unasked_only_while_nothing_was_ever_released() {
        let build = Updates.Build(number: 40, page: "p")
        XCTAssertEqual(Updates.offer(current: 27, release: nil, released: false, build: build, asked: false), .fetch(build))
        // With releases to follow, the builds between them are not pressed on anyone.
        XCTAssertEqual(Updates.offer(current: 31, release: release(31), released: true, build: build, asked: false), .none)
        XCTAssertEqual(Updates.offer(current: 31, release: nil, released: true, build: build, asked: false), .none)
        // Someone who asks is told.
        XCTAssertEqual(Updates.offer(current: 31, release: release(31), released: true, build: build, asked: true), .fetch(build))
    }
}
