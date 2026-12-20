import XCTest
@testable import TempoCore

final class PlaylistTests: XCTestCase {
    private let account = Account(baseUrl: "http://h/", username: "u", password: "p", origin: "http://h:80", status: "Active", expDate: 0, maxConnections: 1)

    private func channel(_ id: Int) -> Item {
        Item(kind: Kind.live, id: id, num: id - 1000, name: "Channel \(id)", icon: "", ext: "", rating: "", fav: false)
    }

    func testChannelsAndLastChannel() {
        let list = Playlist()
        list.channels(account, format: "ts", list: [channel(1001), channel(1002), channel(1003)], index: 1, label: "News", tag: Playlist.category("1"))
        XCTAssertEqual(list.current().url, "http://h:80/live/u/p/1002.ts")
        XCTAssertEqual(list.current().number, 2)
        XCTAssertEqual(list.indexOf(1003), 2)
        XCTAssertEqual(list.indexOf(5), -1)
        XCTAssertTrue(list.hasNext && list.hasPrevious)

        list.noteWatched(owner: 0)
        list.index = 2
        list.noteWatched(owner: 0)
        let back = list.previous(1003, owner: 0)
        XCTAssertEqual(back?.streamId, 1002)
        XCTAssertNil(list.previous(1003, owner: 1), "another user's channels are not offered")
        list.single(PlayEntry(key: "m1", title: "Film", subtitle: "", url: "x", icon: "", live: false, streamId: 1))
        list.restore(back!)
        XCTAssertEqual(list.current().streamId, 1002)
        XCTAssertEqual(list.label, "News")
        XCTAssertEqual(list.tag, "cat:1")
    }

    func testEpisodesAndWhereToCarryOn() {
        let eps = [
            Episode(id: "9001", title: "Ep 1", season: 1, num: 1, ext: "mp4"),
            Episode(id: "9002", title: "", season: 1, num: 2, ext: "mkv"),
            Episode(id: "9003", title: "Ep 1", season: 2, num: 1, ext: ""),
        ]
        let list = Playlist()
        list.episodes(account, seriesId: 900, name: "Test Show", icon: "", episodes: eps, index: 1)
        let e = list.current()
        XCTAssertEqual(e.key, "e9002")
        XCTAssertEqual(e.subtitle, "S1 E2")
        XCTAssertEqual(e.url, "http://h:80/series/u/p/9002.mkv")
        XCTAssertEqual(e.episodeId, "9002")
        XCTAssertEqual(e.streamId, 900)
        XCTAssertEqual(list.entry(2).url, "http://h:80/series/u/p/9003.mp4")

        XCTAssertEqual(Playlist.resumeIndex(eps, nil), -1)
        XCTAssertEqual(Playlist.resumeIndex(eps, LastEpisode(episode: "9002", label: "S1 E2", done: false)), 1)
        XCTAssertEqual(Playlist.resumeIndex(eps, LastEpisode(episode: "9002", label: "S1 E2", done: true)), 2)
        XCTAssertEqual(Playlist.resumeIndex(eps, LastEpisode(episode: "9003", label: "S2 E1", done: true, wasLast: true)), -1)
        XCTAssertEqual(Playlist.resumeIndex(eps, LastEpisode(episode: "gone", label: "", done: false)), -1)
        XCTAssertEqual(LastEpisode(episode: "1", label: "S2 E5  ·  The Return", done: false).short, "S2 E5")
    }

    func testWording() {
        XCTAssertEqual(Choices.count(1, "channel", "channels"), "1 channel")
        XCTAssertEqual(Choices.count(12345, "title", "titles"), "12,345 titles")
        XCTAssertEqual(Choices.duration(3_723_000), "1:02:03")
        XCTAssertEqual(Choices.duration(123_000), "2:03")
        XCTAssertEqual(Choices.megabytes(50_000), "Empty")
        XCTAssertEqual(Choices.megabytes(12_400_000), "12.4 MB")
        XCTAssertEqual(Choices.initials("sky news hd"), "SN")
        XCTAssertEqual(Choices.refresh(6), "6 hours")
        XCTAssertEqual(Choices.cacheDays(3), "Every 3 days")
    }
}

final class FreezeWatchTests: XCTestCase {
    func testAStoppedPictureIsNoticedOnce() {
        var watch = FreezeWatch()
        var frames: Int64 = 0
        var clock: Int64 = 0
        // Ten seconds of normal playback.
        for _ in 0..<5 {
            clock += 2000
            frames += 50
            XCTAssertFalse(watch.check(positionMs: clock, frames: frames))
        }
        // The sound carries on, the picture does not.
        clock += 2000
        XCTAssertFalse(watch.check(positionMs: clock, frames: frames))
        clock += 2000
        XCTAssertFalse(watch.check(positionMs: clock, frames: frames))
        clock += 2000
        XCTAssertTrue(watch.check(positionMs: clock, frames: frames))
        clock += 2000
        XCTAssertFalse(watch.check(positionMs: clock, frames: frames), "said once, then counted afresh")
    }

    func testPausesStillPicturesAndNewDecodersAreLeftAlone() {
        var watch = FreezeWatch()
        // Paused: neither the clock nor the picture moves.
        for _ in 0..<6 { XCTAssertFalse(watch.check(positionMs: 5000, frames: 100)) }
        // A radio channel with a slide that changes now and then.
        watch.reset()
        var clock: Int64 = 0
        for n in 0..<10 {
            clock += 2000
            XCTAssertFalse(watch.check(positionMs: clock, frames: 1 + Int64(n / 4)))
        }
        // A decoder that starts over from zero is not a freeze.
        watch.reset()
        XCTAssertFalse(watch.check(positionMs: 2000, frames: 500))
        XCTAssertFalse(watch.check(positionMs: 4000, frames: 20))
        XCTAssertFalse(watch.check(positionMs: 6000, frames: 80))
        // Sound from the start and never a picture.
        watch.reset()
        XCTAssertFalse(watch.check(positionMs: 2000, frames: 0))
        XCTAssertFalse(watch.check(positionMs: 4000, frames: 0))
        XCTAssertFalse(watch.check(positionMs: 6000, frames: 0))
        XCTAssertTrue(watch.check(positionMs: 8000, frames: 0))
    }
}

final class QuietWatchTests: XCTestCase {
    func testAChannelThatSendsNothingAndStandsStillIsNoticed() {
        let start = Date()
        var watch = QuietWatch(limit: 15)
        watch.reset(now: start)
        XCTAssertFalse(watch.check(bytes: 4000, positionMs: 1000, now: start))
        XCTAssertFalse(watch.check(bytes: 4000, positionMs: 1000, now: start.addingTimeInterval(14)))
        XCTAssertTrue(watch.check(bytes: 4000, positionMs: 1000, now: start.addingTimeInterval(16)))
    }

    func testPlayingWhatWasFetchedAheadIsNotSilence() {
        // An HLS channel in 20-second pieces: one arrives, then nothing until the next.
        let start = Date()
        var watch = QuietWatch(limit: 15)
        watch.reset(now: start)
        for second in 0..<60 {
            let fetched = Int64(1 + second / 20) * 900_000
            let lost = watch.check(bytes: fetched, positionMs: Int64(second) * 1000, now: start.addingTimeInterval(Double(second)))
            XCTAssertFalse(lost, "called lost at \(second) s")
        }
    }

    func testCountingStartsAgainAfterAReset() {
        let start = Date()
        var watch = QuietWatch(limit: 15)
        XCTAssertFalse(watch.check(bytes: 10, positionMs: 500, now: start))
        // Paused for a minute, then carried on: the minute does not count.
        watch.reset(now: start.addingTimeInterval(60))
        XCTAssertFalse(watch.check(bytes: 10, positionMs: 500, now: start.addingTimeInterval(61)))
        XCTAssertTrue(watch.check(bytes: 10, positionMs: 500, now: start.addingTimeInterval(77)))
    }
}
