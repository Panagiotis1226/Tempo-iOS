import Foundation
import SwiftUI
import TempoCore

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One thing to play, handed to the player screen. The list it belongs to is `AppModel.playlist`.
struct PlaySession: Identifiable {
    let id = UUID()
}

/// What the screens share: the library, who is signed in, and what is playing.
@MainActor
final class AppModel: ObservableObject {
    let repo: Repo
    let playlist = Playlist()
    let images: ImageStore

    @Published private(set) var account: Account?
    @Published private(set) var accounts: [Account] = []
    @Published private(set) var sync: SyncState = .idle
    /// Goes up whenever lists on screen may be out of date: a list was refreshed, a favourite
    /// changed, playback ended, a setting was changed.
    @Published private(set) var revision = 0
    @Published var player: PlaySession?
    @Published var toast: String?

    private var observation: Repo.Observation?
    private var toastTask: Task<Void, Never>?
    private var lastTidy = Date.distantPast

    init() {
        let files = FileManager.default
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tempo", isDirectory: true)
        #if os(macOS)
        // A Mac app outside the sandbox shares ~/Library/Caches with everything else, and
        // clearing the cache deletes this folder: it has to be one nothing else can own.
        let caches = files.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("app.tempo.player", isDirectory: true)
            .appendingPathComponent("Pictures", isDirectory: true)
        #else
        let caches = files.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Pictures", isDirectory: true)
        #endif
        let defaults = UserDefaults.standard
        let settings = DefaultsStore(defaults)
        let secrets = KeychainStore(service: "app.tempo.player.accounts", fallback: settings)

        if ProcessInfo.processInfo.arguments.contains("-uitest-reset") {
            if let domain = Bundle.main.bundleIdentifier { defaults.removePersistentDomain(forName: domain) }
            secrets.setString(nil, "accounts")
            try? files.removeItem(at: support)
            try? files.removeItem(at: caches)
        }
        // The Keychain outlives the app: without this, deleting and reinstalling would bring
        // back users whose libraries are gone.
        if !defaults.bool(forKey: "tempo.installed") {
            secrets.setString(nil, "accounts")
            defaults.set(true, forKey: "tempo.installed")
        }

        images = ImageStore(folder: caches)
        repo = Repo(
            store: settings, secrets: secrets, http: URLSessionTransport(),
            bulkHttp: URLSessionTransport(idleTimeout: 60), directory: support
        )
        account = repo.account
        accounts = repo.accounts
        sync = repo.sync
        observation = repo.observe { [weak self] change in
            Task { @MainActor in self?.apply(change) }
        }
    }

    private func apply(_ change: Repo.Change) {
        switch change {
        case .sync:
            let before = sync
            sync = repo.sync
            if before.isRunning, case .failed(let why) = sync { show("Could not refresh: \(why)") }
        case .account:
            account = repo.account
            accounts = repo.accounts
            playlist.forgetWatched()
            revision += 1
        case .catalogue, .settings:
            revision += 1
        }
    }

    /// Tells every list on screen to read the library again.
    func touch() {
        revision += 1
    }

    func show(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    // MARK: - Library upkeep

    /// Called when the app comes to the front: refreshes lists that have grown old and clears
    /// the picture cache when it is due.
    func becameActive() {
        guard repo.account != nil else { return }
        if repo.autoRefresh || repo.lastSync == 0 {
            // A list that has never arrived is fetched whatever the setting says.
            let stale = repo.autoRefresh ? repo.staleKinds() : Repo.all.filter { repo.lastSync($0) == 0 }
            if !stale.isEmpty && !repo.sync.isRunning { repo.startSync(stale) }
        }
        tidyCache()
    }

    func refresh(_ kinds: [Int], _ what: String) {
        show("Refreshing \(what)…")
        repo.startSync(kinds)
    }

    private func tidyCache() {
        // Measuring the folder is cheap, but not something to do on every tap.
        guard Date().timeIntervalSince(lastTidy) > 5 * 60 else { return }
        lastTidy = Date()
        let images = images
        let repo = repo
        Task.detached(priority: .utility) {
            if repo.cacheIsDue(sizeBytes: images.sizeOnDisk()) {
                images.clear()
                repo.cacheClearedAt = Repo.nowMs()
            }
        }
    }

    /// Deletes stored pictures and forgets the guide held in memory. Users, lists, favourites
    /// and settings are not touched.
    func clearCache() async {
        let images = images
        await Task.detached(priority: .userInitiated) { images.clear() }.value
        repo.forgetGuide()
        repo.cacheClearedAt = Repo.nowMs()
        show("Cache cleared")
    }

    // MARK: - Playback

    /// Starts the player on whatever `playlist` now holds.
    func play() {
        guard !playlist.isEmpty else { return }
        if repo.externalPlayer {
            openElsewhere(playlist.current())
        } else {
            player = PlaySession()
        }
    }

    func playChannels(_ list: [Item], at index: Int, label: String, tag: String) {
        guard let account = repo.account, !list.isEmpty else { return }
        playlist.channels(account, format: repo.liveFormat, list: list, index: index, label: label, tag: tag)
        play()
    }

    func playMovie(_ item: Item) {
        guard let account = repo.account else { return }
        playlist.single(PlayEntry(
            key: "m\(item.id)", title: item.name, subtitle: "", url: XtreamApi.movieUrl(account, item.id, item.ext),
            icon: item.icon, live: false, streamId: item.id
        ))
        play()
    }

    func playEpisodes(_ series: Item, _ episodes: [Episode], at index: Int) {
        guard let account = repo.account, !episodes.isEmpty else { return }
        playlist.episodes(account, seriesId: series.id, name: series.name, icon: series.icon, episodes: episodes, index: index)
        repo.db.touchRecent(Kind.series, series.id)
        play()
    }

    /// A recording of a past programme on a channel with catch-up.
    func playCatchup(_ channel: Item, _ programme: Epg) {
        guard let account = repo.account else { return }
        let minutes = Int(max(programme.end - programme.start, 60) / 60)
        // The guide times shown may have been shifted by the user; the panel wants its own.
        let start = programme.start - Int64(repo.epgShift) * 3600
        let url = XtreamApi.timeshiftUrl(account, channel.id, startRaw: programme.startRaw, startUnix: start, minutes: minutes)
        playlist.single(PlayEntry(
            key: "c\(channel.id)_\(programme.start)", title: programme.title, subtitle: channel.name, url: url,
            icon: channel.icon, live: false, streamId: 0
        ))
        play()
    }

    /// Hands a stream to the VLC app, for people who prefer it or for a stream the built-in
    /// player will not play.
    func openElsewhere(_ entry: PlayEntry) {
        #if os(macOS)
        // VLC for Mac takes a stream as a document to open; it has no address scheme of
        // its own for that.
        guard let url = URL(string: entry.url) else { return }
        guard let vlc = Platform.vlcApp else {
            show("VLC is not installed. Get it from videolan.org, or switch Video player back to Built-in in Settings.")
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: vlc, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            if error != nil {
                Task { @MainActor in self?.show("VLC could not be opened. Switch Video player back to Built-in in Settings.") }
            }
        }
        #else
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = entry.url.addingPercentEncoding(withAllowedCharacters: allowed) ?? entry.url
        guard let url = URL(string: "vlc-x-callback://x-callback-url/stream?url=\(encoded)") else { return }
        UIApplication.shared.open(url, options: [:]) { [weak self] opened in
            if !opened {
                Task { @MainActor in self?.show("VLC is not installed. Get it from the App Store, or switch Video player back to Built-in in Settings.") }
            }
        }
        #endif
    }
}
