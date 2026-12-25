import TempoCore
import VLCKit

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The video engine: VLCKit behind a small surface the rest of the app can use without
/// knowing it. VLC plays what providers actually send (MPEG-TS, HLS, MKV, AVI), which the
/// system player does not.
@MainActor
final class PlayerEngine {
    enum State: Int {
        case idle = 0, opening, playing, paused, stopped, stopping, failed
    }

    struct Track: Identifiable, Equatable {
        let id: String
        let name: String
        let selected: Bool
    }

    /// Where the picture is drawn.
    let surface = PlatformView()

    /// Called on the main thread for every change of state of the stream opened last.
    var onState: ((State) -> Void)?

    private let player: VLCMediaPlayer
    private var observer: NSObjectProtocol?
    // The player reports the old stream stopping after a new one was asked for. Nothing is
    // passed on until the new one says it is opening.
    private var awaitingOpen = false
    private var picture = Repo.pictureFit

    private static let prepared: Void = {
        #if os(macOS)
        // Left to itself on a Mac, VLCKit asks for one way of drawing, which leaves the
        // picture black where that way is not to be had, pauses at the end of a movie
        // instead of ending it, and puts up windows of its own. It takes its settings from
        // here when there are any, so the Mac gets the ones it uses on a phone, and VLC
        // picks the way of drawing itself. The list it saved on an earlier start goes.
        UserDefaults.standard.removeObject(forKey: "VLCParams")
        UserDefaults.standard.register(defaults: ["VLCParams": [
            "--no-color", "--no-osd", "--no-video-title-show", "--no-snapshot-preview",
            "--http-reconnect", "--text-renderer=freetype", "--avi-index=3",
            "--audio-resampler=soxr",
        ]])
        #endif
        // Player events on the main queue, as everything that listens to them is UI.
        VLCLibrary.sharedEventsConfiguration = VLCEventsLegacyConfiguration()
        VLCLog.startIfAsked()
    }()

    init() {
        _ = Self.prepared
        #if os(macOS)
        surface.wantsLayer = true
        surface.layer?.backgroundColor = NSColor.black.cgColor
        #else
        surface.backgroundColor = .black
        surface.isUserInteractionEnabled = false
        #endif
        player = VLCMediaPlayer()
        player.drawable = surface
        observer = NotificationCenter.default.addObserver(
            forName: VLCMediaPlayer.stateChangedNotification, object: player, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stateChanged()
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func stateChanged() {
        let state = State(rawValue: player.state.rawValue) ?? .idle
        playerLog.info("vlc \(String(describing: state), privacy: .public)\(self.awaitingOpen && state != .opening ? " (left out)" : "", privacy: .public)")
        if awaitingOpen {
            guard state == .opening else { return }
            awaitingOpen = false
        }
        onState?(state)
    }

    // MARK: - Opening and stopping

    /// - Parameters:
    ///   - options: VLC media options, each starting with ":"
    ///   - startMs: where to begin, for carrying on a movie or episode
    func open(_ address: String, options: [String], startMs: Int64 = 0) -> Bool {
        guard let url = URL(string: address), let media = VLCMedia(url: url) else { return false }
        for option in options { media.addOption(option) }
        if startMs > 0 { media.addOption(":start-time=\(Double(startMs) / 1000)") }
        awaitingOpen = true
        player.stop()
        Self.outlive(player.media)
        player.media = media
        applyPicture()
        player.play()
        return true
    }

    func stop() {
        awaitingOpen = true      // whatever the old stream still reports is of no interest
        player.stop()
    }

    /// Lets go of the picture and the stream for good.
    func shutDown() {
        onState = nil
        player.stop()
        Self.outlive(player.media)
        player.drawable = nil
    }

    /// Keeps a stream's media object for a while after the player has moved on from it.
    ///
    /// VLCKit passes events about a stream to the main queue with a bare pointer to its media.
    /// Stopping is not immediate, so an event can still be on its way when the media is let
    /// go of, and it then arrives at freed memory and the app is gone. HLS channels send such
    /// events all the time. Half a minute is far longer than a stream takes to stop.
    private static func outlive(_ media: VLCMedia?) {
        guard let media else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            withExtendedLifetime(media) {}
        }
    }

    // MARK: - Transport

    var isPlaying: Bool { player.isPlaying }
    var isSeekable: Bool { player.isSeekable }

    func play() {
        player.play()
    }

    func pause() {
        if player.canPause { player.pause() }
    }

    /// Milliseconds from the start.
    var position: Int64 { Int64(player.time.intValue) }

    /// Milliseconds; 0 when the stream has no known length, as with live channels.
    var duration: Int64 { Int64(player.media?.length.intValue ?? 0) }

    func seek(to ms: Int64) {
        guard player.isSeekable else { return }
        let length = duration
        let target = length > 0 ? min(max(ms, 0), max(length - 1000, 0)) : max(ms, 0)
        player.time = VLCTime(int: Int32(clamping: target))
    }

    // MARK: - Picture

    var videoSize: CGSize { player.videoSize }

    /// Pictures shown so far, for noticing a picture that has stopped.
    var picturesShown: Int64 {
        guard let stats = player.media?.statistics else { return 0 }
        return Int64(clamping: stats.displayedPictures)
    }

    /// Bytes received so far, for noticing a stream that has gone quiet.
    var bytesRead: Int64 {
        guard let stats = player.media?.statistics else { return 0 }
        return Int64(clamping: stats.readBytes)
    }

    func setPicture(_ mode: Int) {
        picture = mode
        applyPicture()
    }

    /// Call when the surface changes size: "stretch" depends on the shape of the screen.
    func surfaceResized() {
        if picture == Repo.pictureStretch { applyPicture() }
    }

    private func applyPicture() {
        // 1 fits the whole picture inside the screen, 2 fills the screen and crops.
        let fit = VLCMediaPlayer.VideoFitMode(rawValue: picture == Repo.pictureZoom ? 2 : 1)
        let size = surface.bounds.size
        if picture == Repo.pictureStretch, size.width > 0, size.height > 0 {
            player.videoAspectRatio = "\(Int(size.width)):\(Int(size.height))"
        } else {
            player.videoAspectRatio = nil
        }
        if let fit { player.videoFitMode = fit }
    }

    // MARK: - Tracks

    private func tracks(_ list: [VLCMediaPlayer.Track], fallback: String) -> [Track] {
        list.enumerated().map { n, track in
            var name = track.trackName
            if name.isEmpty { name = track.language ?? "" }
            if name.isEmpty { name = "\(fallback) \(n + 1)" }
            return Track(id: track.trackId, name: name, selected: track.isSelected)
        }
    }

    var audioTracks: [Track] { tracks(player.audioTracks, fallback: "Audio") }
    var subtitleTracks: [Track] { tracks(player.textTracks, fallback: "Subtitles") }

    func selectAudio(_ id: String) {
        player.audioTracks.first { $0.trackId == id }?.isSelectedExclusively = true
    }

    /// - Parameter id: the track to show, or nil for no subtitles
    func selectSubtitles(_ id: String?) {
        guard let id else {
            player.deselectAllTextTracks()
            return
        }
        player.textTracks.first { $0.trackId == id }?.isSelectedExclusively = true
    }

    // MARK: - What is playing, for the details sheet

    func details() -> [(String, String)] {
        var rows: [(String, String)] = []
        if let video = player.videoTracks.first(where: { $0.isSelected }) ?? player.videoTracks.first {
            var text = video.codecName()
            if let v = video.video, v.width > 0 {
                text += "  ·  \(v.width)×\(v.height)"
                if v.frameRateDenominator > 0, v.frameRate > 0 {
                    let fps = Double(v.frameRate) / Double(v.frameRateDenominator)
                    text += "  ·  " + String(format: fps.rounded() == fps ? "%.0f fps" : "%.2f fps", fps)
                }
            }
            rows.append(("Video", text))
        }
        if let audio = player.audioTracks.first(where: { $0.isSelected }) ?? player.audioTracks.first {
            // VLC has no name for some sound formats; the line then starts with what it does know.
            var parts = [audio.codecName()]
            if let a = audio.audio {
                if a.channelsNumber > 0 { parts.append("\(a.channelsNumber) ch") }
                if a.rate > 0 { parts.append("\(a.rate / 1000) kHz") }
            }
            if let language = audio.language { parts.append(language) }
            rows.append(("Audio", parts.filter { !$0.isEmpty }.joined(separator: "  ·  ")))
        }
        if let stats = player.media?.statistics {
            // VLC reports megabytes per second here; people expect megabits.
            let mbit = Double(stats.inputBitrate) * 8
            if mbit > 0 { rows.append(("Bit rate", String(format: "%.1f Mbit/s", mbit))) }
            rows.append(("Pictures dropped", "\(stats.lostPictures)"))
        }
        return rows
    }
}
