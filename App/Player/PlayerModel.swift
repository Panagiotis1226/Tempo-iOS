import Foundation
import SwiftUI
import TempoCore
import UIKit

/// Everything the player does that is not drawing: which stream to open and in which form,
/// what to do when it will not start or drops, where a movie was left, which channel comes next.
@MainActor
final class PlayerModel: ObservableObject {
    static let maxRetries = 4
    /// Seconds a stream may take to start before it is treated as not answering.
    private static let startLimit: TimeInterval = 25
    /// Seconds a live channel may go without a single byte before it is opened again.

    let engine = PlayerEngine()
    let app: AppModel
    var repo: Repo { app.repo }
    var playlist: Playlist { app.playlist }

    @Published private(set) var entry: PlayEntry?
    @Published private(set) var playing = false
    @Published private(set) var loading = true
    /// What is wrong or being tried, shown over the picture until it is put right.
    @Published private(set) var message: String?
    /// True when `message` is final and the viewer can ask for another try.
    @Published private(set) var canRetry = false
    /// A short remark that goes away by itself.
    @Published private(set) var note: String?
    @Published private(set) var position: Int64 = 0
    @Published private(set) var duration: Int64 = 0
    @Published private(set) var seekable = false
    @Published private(set) var guide: Guide?
    @Published private(set) var software = false
    @Published private(set) var picture = Repo.pictureFit
    /// Goes up when the channel list over the picture has to be drawn again.
    @Published private(set) var listRevision = 0
    @Published private(set) var closed = false

    private var retries = 0
    private var freezes = 0
    private var playedOk = false
    private var settled = false
    private var switchAnnounced = false
    private var format = "ts"
    private var firstFormat = "ts"
    private var variants: [CatchupWay] = []
    private var variant = 0
    private var variantsTried = 0
    private var freeze = FreezeWatch()
    private var timer: Timer?
    private var ticks = 0
    private var openedAt = Date()
    private var quiet = QuietWatch()
    private var seeking: (target: Int64, since: Date)?
    /// When the last seek was asked for; what happens in the seconds after is written down.
    private var soughtAt: Date?
    private var subtitlesChosen = false
    private var startedAt = Date.distantPast
    private var pending: Task<Void, Never>?
    private var watched: Task<Void, Never>?
    private var guideTask: Task<Void, Never>?
    private var noteTask: Task<Void, Never>?

    init(app: AppModel) {
        self.app = app
        software = app.repo.softwareVideo
        picture = app.repo.picture
    }

    var isLive: Bool { entry?.live ?? false }
    var isCatchup: Bool { !variants.isEmpty }
    var hasNext: Bool { !isLive && playlist.hasNext }
    var hasPrevious: Bool { !isLive && playlist.hasPrevious }
    var canZap: Bool { isLive && playlist.size > 1 }
    var clock: DateFormatter { repo.clock() }

    // MARK: - Starting and leaving

    func start() {
        guard timer == nil else { return }
        engine.onState = { [weak self] state in self?.handle(state) }
        engine.setPicture(picture)
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        UIApplication.shared.isIdleTimerDisabled = true
        playCurrent()
    }

    func close() {
        guard !closed else { return }
        closed = true
        saveProgress()
        pending?.cancel()
        watched?.cancel()
        guideTask?.cancel()
        timer?.invalidate()
        timer = nil
        engine.shutDown()
        UIApplication.shared.isIdleTimerDisabled = false
        app.player = nil
        app.touch()
    }

    /// The app is going to the background: keep the place, in case it is not brought back.
    func enteringBackground() {
        saveProgress()
    }

    private func playCurrent() {
        guard !playlist.isEmpty else {
            close()
            return
        }
        let e = playlist.current()
        entry = e
        retries = 0
        freezes = 0
        freeze.reset()
        playedOk = false
        switchAnnounced = false
        subtitlesChosen = false
        watched?.cancel()
        guide = nil
        position = 0
        duration = 0
        if e.live {
            firstFormat = repo.formatFor(e.streamId)
            format = firstFormat
        }
        variants = e.live ? [] : XtreamApi.catchupWays(e.url)
        variant = variants.isEmpty ? 0 : min(max(repo.catchupForm, 0), variants.count - 1)
        variantsTried = 0
        let db = repo.db
        if e.live { db.touchRecent(Kind.live, e.streamId) }
        // The episode a series is on is noted as soon as it starts, so Home can bring it back.
        if let episode = e.episodeId { db.setLastEpisode(e.streamId, episode, e.subtitle) }
        var resumeAt: Int64 = 0
        if !e.live, let seen = db.progress(e.key), seen.pos > 10_000, seen.dur <= 0 || seen.pos < seen.dur - 20_000 {
            resumeAt = seen.pos
        }
        loadGuide(for: e)
        load(e, at: resumeAt)
    }

    private func load(_ e: PlayEntry, at positionMs: Int64) {
        message = nil
        canRetry = false
        loading = true
        settled = false
        openedAt = Date()
        quiet.reset()
        seeking = nil
        freeze.reset()
        let way = variants.indices.contains(variant) ? variants[variant] : nil
        playerLog.info("open \(e.key, privacy: .public) \(e.live ? self.format : "", privacy: .public) try \(self.retries)")
        let address = e.live ? XtreamApi.withLiveFormat(e.url, format) : (way?.url ?? e.url)
        var options = [
            ":network-caching=\(Choices.bufferMs(repo.buffer, live: e.live))",
            ":http-user-agent=\(repo.userAgent)",
            ":http-reconnect",
        ]
        if software { options.append(":codec=avcodec,all") }
        if !repo.audioLanguage.isEmpty { options.append(":audio-language=\(repo.audioLanguage)") }
        options.append(":sub-language=\(repo.subtitleLanguage.isEmpty ? "none" : repo.subtitleLanguage)")
        if !engine.open(address, options: options, startMs: positionMs) {
            settled = true
            loading = false
            message = "This address cannot be opened."
        }
    }

    // MARK: - What the engine reports

    private func handle(_ state: PlayerEngine.State) {
        guard !closed, let e = entry else { return }
        switch state {
        case .opening:
            loading = true
        case .playing:
            playing = true
            loading = false
            message = nil
            if !playedOk { started(e) }
        case .paused:
            playing = false
        case .failed:
            playing = false
            dropped(e, error: true)
        case .stopped:
            playing = false
            dropped(e, error: false)
        case .stopping, .idle:
            break
        }
    }

    private func started(_ e: PlayEntry) {
        playedOk = true
        retries = 0
        startedAt = Date()
        if !variants.isEmpty { repo.catchupForm = variant }
        playerLog.info("started \(e.key, privacy: .public)")
        guard e.live else { return }
        repo.reportFormat(e.streamId, format: format, firstChoice: firstFormat)
        // Passing a channel on the way to another does not make it the "last channel"; staying on it does.
        watched?.cancel()
        watched = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled, let owner = self.repo.account?.id else { return }
            self.playlist.noteWatched(owner: owner)
            playerLog.info("watched \(e.key, privacy: .public)")
        }
    }

    /// The stream stopped by itself: it ended, would not open, or was lost.
    private func dropped(_ e: PlayEntry, error: Bool) {
        guard !settled else { return }
        settled = true
        loading = false
        playerLog.info("dropped \(e.key, privacy: .public) error \(error) played \(self.playedOk)")
        if e.live {
            retryLive()      // a live stream that "ends" has dropped
            return
        }
        let length = engine.duration
        let at = max(engine.position, position)
        let reachedEnd = playedOk && !error && (length <= 0 || at >= length - 20_000)
        if reachedEnd {
            finished(e)
            if repo.autoNext && playlist.hasNext {
                playlist.index += 1
                playCurrent()      // next episode
            } else {
                close()
            }
            return
        }
        // A recording that would not open is asked for in the next of the ways panels serve them.
        if !playedOk && variantsTried < variants.count - 1 {
            variant = (variant + 1) % variants.count
            variantsTried += 1
            message = "Trying another way to open this recording…"
            load(e, at: 0)
            return
        }
        if playedOk { rememberPosition(force: true) }
        canRetry = true
        if playedOk {
            message = "The connection to the provider was lost."
        } else if isCatchup {
            message = "The provider did not send this recording. It may no longer be kept."
        } else {
            message = "This title cannot be played. The provider did not send it, or sent something this app cannot read."
        }
    }

    private func retryLive() {
        guard let e = entry else { return }
        if retries >= Self.maxRetries {
            message = "This channel is not responding."
            canRetry = true
            return
        }
        retries += 1
        // A channel that never started is more likely offered in the other stream format than
        // suffering a bad connection, so the other format is tried at once. A channel that was
        // playing gets a plain reconnect first. After that the two formats take turns.
        let change = XtreamApi.liveFormatOf(e.url) != nil && (!playedOk || retries >= 2)
        if change { format = format == "m3u8" ? "ts" : "m3u8" }
        let quick = change && !switchAnnounced
        message = quick ? "Trying another stream format…" : "Reconnecting…"
        if change { switchAnnounced = true }
        let wait = (quick && !playedOk) ? 0.3 : 1.2 * Double(retries)
        after(wait) { [weak self] in
            guard let self, self.entry == e else { return }
            self.load(e, at: 0)
        }
    }

    /// The button under a message that says a stream cannot be played.
    func retry() {
        guard let e = entry else { return }
        retries = 0
        variantsTried = 0
        switchAnnounced = false
        var at: Int64 = 0
        if !e.live, let seen = repo.db.progress(e.key) { at = seen.pos }
        load(e, at: at)
    }

    private func after(_ seconds: Double, _ work: @escaping () -> Void) {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { work() }
        }
    }

    // MARK: - Twice a second

    private func tick() {
        guard !closed, let e = entry else { return }
        ticks += 1
        let now = engine.position
        // VLC goes on reporting the old place until it has got to the new one. The bar stays
        // where it was put meanwhile, rather than jumping back and then forward again.
        if let (target, since) = seeking {
            let arrived = abs(now - target) < 2500
            if arrived || Date().timeIntervalSince(since) > 8 {
                playerLog.info("seek \(arrived ? "arrived" : "given up", privacy: .public) at \(now)")
                seeking = nil
            }
        }
        if seeking == nil && now != position && !settled { position = now }
        if let since = soughtAt, ticks % 4 == 0 {
            playerLog.info("after seek: at \(now), received \(self.engine.bytesRead), pictures \(self.engine.picturesShown), playing \(self.engine.isPlaying)")
            if Date().timeIntervalSince(since) > 14 { soughtAt = nil }
        }
        let length = engine.duration
        if length != duration { duration = length }
        let canSeek = engine.isSeekable && length > 0
        if canSeek != seekable { seekable = canSeek }
        let moving = engine.isPlaying
        if moving != playing && !settled { playing = moving }

        // Subtitles stay off unless a language was chosen in Settings or a track was picked here.
        if playedOk && !subtitlesChosen && repo.subtitleLanguage.isEmpty && Date().timeIntervalSince(startedAt) < 6 {
            if engine.subtitleTracks.contains(where: { $0.selected }) { engine.selectSubtitles(nil) }
        }
        if ticks % 4 == 0 { checkPicture(e) }
        if ticks % 20 == 0 { rememberPosition(force: false) }
        checkStream(e)
    }

    /// A stream that never starts, or a channel that stops sending, is treated like one that
    /// reported an error. Some servers accept the connection and then send nothing at all.
    private func checkStream(_ e: PlayEntry) {
        guard !settled else { return }
        if !playedOk {
            if Date().timeIntervalSince(openedAt) > Self.startLimit {
                playerLog.info("never started \(e.key, privacy: .public)")
                engine.stop()
                dropped(e, error: true)
            }
        } else if !e.live || !playing {
            quiet.reset()      // standing still is what a paused channel is meant to do
        } else if quiet.check(bytes: engine.bytesRead, positionMs: engine.position) {
            playerLog.info("went quiet \(e.key, privacy: .public)")
            engine.stop()
            dropped(e, error: true)
        }
    }

    /// Sound that carries on under a picture that has stopped is a video decoder that has given
    /// up, or a stream it lost its place in. The stream is opened again first; if the picture
    /// stops a second time the video is decoded in software instead, which is slower but does
    /// not depend on the device's video chip. After that it is left alone rather than
    /// interrupted over and over.
    private func checkPicture(_ e: PlayEntry) {
        let shown = engine.picturesShown
        // Only a stream that has shown pictures is watched: a radio channel never does.
        guard playing, playedOk, !settled, shown > 0 else {
            freeze.reset()
            return
        }
        guard freeze.check(positionMs: engine.position, frames: shown) else { return }
        freezes += 1
        if freezes == 1 {
            flash("The picture stopped. Opening the stream again…")
            load(e, at: e.live ? 0 : engine.position)
        } else if freezes == 2 && !software {
            software = true
            flash("The picture stopped again. Using the software video decoder.")
            load(e, at: e.live ? 0 : engine.position)
        }
    }

    // MARK: - Where a movie or episode was left

    /// Stores the place every few seconds while it plays, so being cut off (a flat battery, the
    /// app closed from the switcher) loses seconds, not the whole sitting.
    private func rememberPosition(force: Bool) {
        guard let e = entry, !e.live, force || engine.isPlaying else { return }
        let length = engine.duration
        let at = engine.position
        guard length > 0, at > 0, length - at >= 20_000 else { return }
        repo.db.saveProgress(e.key, pos: at, dur: length)
    }

    private func saveProgress() {
        guard let e = entry, !e.live, playedOk else { return }
        let length = engine.duration
        let at = engine.position
        guard length > 0, at > 0 else { return }
        if length - at < 20_000 {
            finished(e)
        } else {
            repo.db.saveProgress(e.key, pos: at, dur: length)
        }
    }

    /// Watched to the end, or near enough: nothing to resume, and for a series the next episode
    /// is where to carry on.
    private func finished(_ e: PlayEntry) {
        repo.db.clearProgress(e.key)
        if let episode = e.episodeId {
            repo.db.markEpisodeDone(e.streamId, episode, wasLast: !playlist.hasNext)
        }
    }

    // MARK: - Transport

    func togglePlay() {
        if engine.isPlaying {
            engine.pause()
            playing = false
        } else {
            engine.play()
            playing = true
        }
    }

    func seek(to ms: Int64) {
        playerLog.info("seek to \(ms) of \(self.duration), from \(self.engine.position), seekable \(self.engine.isSeekable)")
        engine.seek(to: ms)
        position = ms
        seeking = (ms, Date())
        soughtAt = Date()
    }

    func skip(_ seconds: Int64) {
        guard seekable else { return }
        seek(to: min(max(position + seconds * 1000, 0), max(duration - 1000, 0)))
    }

    func nextEpisode() {
        if hasNext { tune(playlist.index + 1, delay: 0) }
    }

    func previousEpisode() {
        if hasPrevious { tune(playlist.index - 1, delay: 0) }
    }

    // MARK: - Changing channel

    func zap(_ delta: Int) {
        guard canZap else { return }
        let n = playlist.size
        // Wait a beat so tapping through the list does not open every stream on the way.
        tune(((playlist.index + delta) % n + n) % n, delay: 0.25)
    }

    /// Switches to another place in the list.
    func tune(_ index: Int, delay: Double) {
        guard index >= 0, index < playlist.size else { return }
        let target = playlist.entry(index)
        let same = target.live && target.streamId == entry?.streamId
        playerLog.info("tune \(index) \(target.key, privacy: .public)\(same ? " (already on)" : "", privacy: .public)")
        saveProgress()
        playlist.index = index
        listRevision += 1
        if same { return }      // already on it
        entry = target
        engine.stop()
        settled = true
        message = nil
        canRetry = false
        loading = true
        guide = nil
        watched?.cancel()
        loadGuide(for: target)
        after(delay) { [weak self] in
            self?.playCurrent()
        }
    }

    /// Goes to the channel with this number, as typed on the number pad.
    func jump(toNumber n: Int) {
        guard let account = repo.account else { return }
        let hide = repo.hideLocked
        guard let item = repo.db.itemByNum(Kind.live, n, hideLocked: hide) else {
            // Panels that do not number their channels: the number is the place in this list.
            if n >= 1, n <= playlist.size, playlist.entry(n - 1).number == 0 {
                tune(n - 1, delay: 0)
            } else {
                flash("No channel \(n)")
            }
            return
        }
        var at = playlist.indexOf(item.id)
        if at < 0 {
            // Not in the list being watched (a single category, say): carry on in the full line-up.
            let all = repo.db.items(Kind.live, hideLocked: hide)
            guard let found = all.firstIndex(where: { $0.id == item.id }) else {
                flash("No channel \(n)")
                return
            }
            at = found
            playlist.channels(account, format: repo.liveFormat, list: all, index: at, label: "All channels", tag: Playlist.all)
        }
        tune(at, delay: 0)
    }

    func lastChannel() {
        guard let e = entry, let owner = repo.account?.id else { return }
        guard let previous = playlist.previous(e.streamId, owner: owner) else {
            playerLog.info("last channel: none before \(e.key, privacy: .public)")
            flash("No previous channel yet")
            return
        }
        playerLog.info("last channel: \(previous.streamId) from \(e.key, privacy: .public)")
        watched?.cancel()
        if playedOk { playlist.noteWatched(owner: owner) }      // so the same button comes back here
        playlist.restore(previous)
        tune(playlist.index, delay: 0)
    }

    /// Replaces the list being watched with another one and goes to a channel in it.
    func watch(_ list: [Item], at index: Int, label: String, tag: String) {
        guard let account = repo.account, list.indices.contains(index) else { return }
        playlist.channels(account, format: repo.liveFormat, list: list, index: index, label: label, tag: tag)
        // `tune` leaves a channel that is already on alone, which is right here too.
        tune(index, delay: 0)
    }

    // MARK: - Guide on the banner

    private func loadGuide(for e: PlayEntry) {
        guideTask?.cancel()
        guard e.live else { return }
        guideTask = Task { [weak self] in
            guard let self else { return }
            let list = await self.repo.epg(e.streamId)
            guard !Task.isCancelled, self.entry == e else { return }
            self.guide = Guide.at(list, now: Int64(Date().timeIntervalSince1970))
        }
    }

    /// Reads the guide again when the banner is brought up, so "now" is still now.
    func refreshGuide() {
        if let e = entry { loadGuide(for: e) }
    }

    // MARK: - Picture, decoder, tracks

    func flash(_ text: String) {
        note = text
        noteTask?.cancel()
        noteTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { self?.note = nil }
        }
    }

    func setPicture(_ mode: Int) {
        picture = mode
        repo.picture = mode
        engine.setPicture(mode)
    }

    /// Changes video decoder and opens the stream again where it was.
    func setSoftware(_ on: Bool) {
        guard on != software, let e = entry else { return }
        software = on
        repo.softwareVideo = on
        freezes = 0
        flash(on ? "Using the software video decoder" : "Using the hardware video decoder")
        load(e, at: e.live ? 0 : engine.position)
    }

    func selectAudio(_ id: String) {
        engine.selectAudio(id)
    }

    func selectSubtitles(_ id: String?) {
        subtitlesChosen = true
        engine.selectSubtitles(id)
    }

    /// What is playing, for the details sheet.
    func details() -> [(String, String)] {
        var rows = engine.details()
        if let e = entry {
            if e.live { rows.append(("Stream format", format == "m3u8" ? "HLS" : "MPEG-TS")) }
            rows.append(("Video decoder", software ? "Software" : "Hardware"))
        }
        return rows
    }
}
