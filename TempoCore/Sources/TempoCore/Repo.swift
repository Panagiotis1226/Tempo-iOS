import Foundation

public enum SyncState: Equatable, Sendable {
    case idle
    /// `done` of `total` lists are in; `now` is the list being downloaded (-1 between tries)
    /// and `queued` the ones still to come.
    case running(done: Int, total: Int, now: Int, queued: [Int])
    /// At least one list could not be downloaded; the text says which and why. Lists that did
    /// arrive are in use.
    case failed(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

/// Profiles, settings and the catalogue. Every profile keeps its own catalogue file, so
/// favourites, resume positions and locks stay with the profile they belong to.
public final class Repo: @unchecked Sendable {
    public enum Change: Equatable, Sendable {
        /// The refresh moved on: started, finished a list, failed or ended.
        case sync
        /// The list of this kind was replaced.
        case catalogue(Int)
        /// Another profile is current, or the current one was edited or removed.
        case account
        case settings
    }

    public static let all = [Kind.live, Kind.movie, Kind.series]
    public static let defaultRefreshHours = 6
    public static let defaultCacheDays = 3
    public static let bufferSmall = 0
    public static let bufferNormal = 1
    public static let bufferLarge = 2
    public static let pictureFit = 0
    public static let pictureStretch = 1
    public static let pictureZoom = 2
    private static let epgLifetime: TimeInterval = 5 * 60
    private static let epgKept = 300

    public let api: XtreamApi
    // Lists download through their own connection pool, so a guide lookup is never queued
    // behind a list that is still arriving.
    private let bulk: XtreamApi
    private let store: KeyValueStore
    private let secrets: KeyValueStore
    private let directory: URL
    private let fixedDb: Db?
    private let lock = NSRecursiveLock()

    private var databases: [Int: Db] = [:]
    private var pending: [Int] = []
    private var syncing = false
    private var observers: [Int: (Change) -> Void] = [:]
    private var nextObserver = 0
    private var epgCache: [Int: (at: Date, list: [Epg])] = [:]

    private var _accounts: [Account] = []
    private var _account: Account?
    private var _db: Db!
    private var _sync = SyncState.idle
    private var _version = 0
    private var _unlocked = false

    /// - Parameters:
    ///   - store: settings
    ///   - secrets: where the saved sign-ins go; the settings store when nil
    ///   - directory: folder for the catalogue files
    ///   - fixedDb: used by tests: one database for every profile
    public init(
        store: KeyValueStore, secrets: KeyValueStore? = nil, http: HTTPTransport, bulkHttp: HTTPTransport? = nil,
        directory: URL, fixedDb: Db? = nil
    ) {
        self.store = store
        self.secrets = secrets ?? store
        self.directory = directory
        self.fixedDb = fixedDb
        api = XtreamApi(http: http)
        bulk = XtreamApi(http: bulkHttp ?? http)
        api.userAgent = userAgent
        bulk.userAgent = userAgent
        _accounts = loadAccounts()
        let current = store.int("current") ?? 0
        _account = _accounts.first { $0.id == current } ?? _accounts.first
        _db = dbFor(_account?.id ?? 0)
    }

    // MARK: - Observers

    public final class Observation {
        private let cancel: () -> Void

        fileprivate init(_ cancel: @escaping () -> Void) {
            self.cancel = cancel
        }

        deinit {
            cancel()
        }
    }

    /// Calls `handler` after every change, on whichever thread made it. Lasts as long as the
    /// returned object is kept.
    public func observe(_ handler: @escaping (Change) -> Void) -> Observation {
        let id: Int = lock.withLock {
            nextObserver += 1
            observers[nextObserver] = handler
            return nextObserver
        }
        return Observation { [weak self] in
            guard let self else { return }
            self.lock.withLock { _ = self.observers.removeValue(forKey: id) }
        }
    }

    private func notify(_ change: Change) {
        let handlers = lock.withLock { Array(observers.values) }
        for handler in handlers { handler(change) }
    }

    // MARK: - Profiles

    public var accounts: [Account] { lock.withLock { _accounts } }
    public var account: Account? { lock.withLock { _account } }
    public var db: Db { lock.withLock { _db } }
    public var sync: SyncState { lock.withLock { _sync } }

    /// Goes up every time a list finishes importing or the profile changes.
    public var version: Int { lock.withLock { _version } }

    private func dbName(_ id: Int) -> String {
        id == 0 ? "catalogue.db" : "catalogue_\(id).db"
    }

    private func dbFor(_ id: Int) -> Db {
        if let fixedDb { return fixedDb }
        return lock.withLock {
            if let db = databases[id] { return db }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let path = directory.appendingPathComponent(dbName(id)).path
            let db: Db
            do {
                db = try Db(path: path)
            } catch {
                // The file holds nothing that cannot be fetched again except favourites and
                // resume positions; a file that will not open is replaced rather than leaving
                // the app unable to start.
                Self.deleteDatabase(at: path)
                // swiftlint:disable:next force_try
                db = try! Db(path: path)
            }
            databases[id] = db
            return db
        }
    }

    private static func deleteDatabase(at path: String) {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(atPath: path + suffix)
        }
    }

    private struct Saved: Codable {
        var id: Int
        var base: String
        var user: String
        var pass: String
        var origin: String
        var status: String
        var exp: Int64
        var maxcon: Int
    }

    private func loadAccounts() -> [Account] {
        guard let text = secrets.string("accounts"), let saved = try? JSONDecoder().decode([Saved].self, from: Data(text.utf8)) else {
            return []
        }
        return saved.map {
            Account(
                baseUrl: $0.base, username: $0.user, password: $0.pass, origin: $0.origin, status: $0.status,
                expDate: $0.exp, maxConnections: $0.maxcon, id: $0.id
            )
        }
    }

    private func saveAccounts(_ list: [Account], current: Int?) {
        let saved = list.map {
            Saved(
                id: $0.id, base: $0.baseUrl, user: $0.username, pass: $0.password, origin: $0.origin,
                status: $0.status, exp: $0.expDate, maxcon: $0.maxConnections
            )
        }
        if let data = try? JSONEncoder().encode(saved) {
            secrets.setString(String(decoding: data, as: UTF8.self), "accounts")
        }
        if let current { store.setInt(current, "current") } else { store.remove("current") }
    }

    private func select(_ a: Account?) {
        lock.withLock {
            _account = a
            _db = dbFor(a?.id ?? 0)
            _unlocked = false
            forgetFormats()
            epgCache.removeAll()
            _version += 1
        }
        notify(.account)
    }

    /// Signs in and makes that profile the current one. A profile that already exists is updated.
    @discardableResult
    public func login(_ url: String, _ username: String, _ password: String) async throws -> Account {
        var a = try await api.login(url, username, password)
        lock.withLock {
            let existing = _accounts.first { $0.baseUrl == a.baseUrl && $0.username == a.username }
            a.id = existing?.id ?? ((_accounts.map { $0.id }.max() ?? -1) + 1)
            _accounts = _accounts.filter { $0.id != a.id } + [a]
            saveAccounts(_accounts, current: a.id)
        }
        select(a)
        return a
    }

    /// Changes the sign-in details of the current profile where it stands: a new server address,
    /// username or password. The profile keeps its number, and with it its favourites, resume
    /// positions, locks and hidden categories. The new details are tried on the provider first,
    /// and nothing is changed when they are refused.
    /// - Returns: true when the server or the username changed, so the lists have to be fetched again
    @discardableResult
    public func editAccount(_ url: String, _ username: String, _ password: String) async throws -> Bool {
        guard let current = account else { throw XtreamError("No user is signed in") }
        var a = try await api.login(url, username, password)
        a.id = current.id
        let moved = a.baseUrl != current.baseUrl || a.username != current.username
        try lock.withLock {
            if _accounts.contains(where: { $0.id != current.id && $0.baseUrl == a.baseUrl && $0.username == a.username }) {
                throw XtreamError("That server and username are already saved as another user")
            }
            _accounts = _accounts.map { $0.id == a.id ? a : $0 }
            saveAccounts(_accounts, current: a.id)
            // Lists from the old address stay on screen until the new ones land, but count as never fetched.
            if moved { forgetSync(a.id) }
        }
        select(a)
        return moved
    }

    public func switchTo(_ id: Int) {
        guard let a = accounts.first(where: { $0.id == id }) else { return }
        store.setInt(id, "current")
        select(a)
    }

    /// Removes the current profile and everything stored for it.
    public func logout() {
        if let a = account { remove(a.id) }
    }

    /// Removes one profile, current or not, and everything stored for it. When it was the
    /// current one, the first of those left takes over.
    public func remove(_ id: Int) {
        var wasCurrent = false
        var next: Account?
        let found: Bool = lock.withLock {
            guard _accounts.contains(where: { $0.id == id }) else { return false }
            wasCurrent = _account?.id == id
            _accounts = _accounts.filter { $0.id != id }
            next = wasCurrent ? _accounts.first : _account
            saveAccounts(_accounts, current: next?.id)
            forgetSync(id)
            store.remove("catchup_form_\(id)")
            if let fixedDb {
                if wasCurrent { fixedDb.clearAll() }
            } else {
                databases[id] = nil
                Self.deleteDatabase(at: directory.appendingPathComponent(dbName(id)).path)
            }
            return true
        }
        guard found else { return }
        if wasCurrent { select(next) } else { notify(.account) }
    }

    private func forgetSync(_ id: Int) {
        for kind in Self.all {
            store.remove(syncKey(id, kind))
            store.remove(errorKey(id, kind))
        }
    }

    // MARK: - Settings

    private func changed() {
        notify(.settings)
    }

    /// "ts" or "m3u8": the format tried first for a live channel.
    public var liveFormat: String {
        get { store.string("live_format") ?? "ts" }
        set {
            store.setString(newValue, "live_format")
            lock.withLock { forgetFormats() }
            changed()
        }
    }

    // What the player learned this session about which stream format really plays. Nothing here
    // is saved: the setting above stays the user's choice, and a restart starts from it again.
    private var channelFormat: [Int: String] = [:]
    private var sessionFormat: String?
    private var fallbackStreak = 0

    /// Which of `XtreamApi.catchupWays` last played for this user, so the next recording starts with it.
    public var catchupForm: Int {
        get { store.int("catchup_form_\(account?.id ?? 0)") ?? 0 }
        set { store.setInt(newValue, "catchup_form_\(account?.id ?? 0)") }
    }

    /// The format to try first for a channel: what worked for it before, else what has been
    /// working, else the setting.
    public func formatFor(_ streamId: Int) -> String {
        lock.withLock { channelFormat[streamId] ?? sessionFormat ?? liveFormat }
    }

    /// The player reports each channel that starts. After two channels in a row only played in
    /// the other format, that format is tried first for the rest of the session, so changing
    /// channel is not slowed down by a failed attempt every time.
    public func reportFormat(_ streamId: Int, format: String, firstChoice: String) {
        lock.withLock {
            if format != firstChoice {
                channelFormat[streamId] = format
                fallbackStreak += 1
                if fallbackStreak >= 2 { sessionFormat = format }
            } else if channelFormat[streamId] == nil {
                fallbackStreak = 0
            }
        }
    }

    private func forgetFormats() {
        channelFormat.removeAll()
        sessionFormat = nil
        fallbackStreak = 0
    }

    /// 12-hour until the user chooses otherwise.
    public var time24: Bool {
        get { store.bool("time24") ?? false }
        set {
            store.setBool(newValue, "time24")
            changed()
        }
    }

    /// Hours added to every guide time, for panels whose guide is off by a time zone.
    public var epgShift: Int {
        get { store.int("epg_shift") ?? 0 }
        set {
            store.setInt(newValue, "epg_shift")
            forgetGuide()
            changed()
        }
    }

    /// Days between automatic clear-outs of the cache; 0 for never. Every three days until the
    /// user chooses.
    public var cacheClearDays: Int {
        get { store.int("cache_clear_days") ?? Self.defaultCacheDays }
        set {
            // The count starts when the option is switched on, not from a clear-out long ago.
            store.setInt(newValue, "cache_clear_days")
            cacheClearedAt = Self.nowMs()
            changed()
        }
    }

    /// The cache is cleared when it grows past this many megabytes; 0 for no limit.
    public var cacheLimitMb: Int {
        get { store.int("cache_limit_mb") ?? 0 }
        set {
            store.setInt(newValue, "cache_limit_mb")
            changed()
        }
    }

    /// Milliseconds since 1970; 0 when the cache was never looked at.
    public var cacheClearedAt: Int64 {
        get { store.int64("cache_cleared_at") ?? 0 }
        set { store.setInt64(newValue, "cache_cleared_at") }
    }

    /// Whether the cache is due for an automatic clear-out. The first look only starts the
    /// count, so a fresh install does not clear on its first day.
    public func cacheIsDue(sizeBytes: Int64, now: Int64 = Repo.nowMs()) -> Bool {
        if cacheClearedAt == 0 { cacheClearedAt = now }
        let days = Int64(cacheClearDays)
        if days > 0 && now - cacheClearedAt >= days * 24 * 60 * 60 * 1000 { return true }
        let limit = Int64(cacheLimitMb)
        return limit > 0 && sizeBytes > limit * 1024 * 1024
    }

    public var autoRefresh: Bool {
        get { store.bool("auto_refresh") ?? true }
        set {
            store.setBool(newValue, "auto_refresh")
            changed()
        }
    }

    /// How old a list may get before it is fetched again when the app opens.
    public var refreshHours: Int {
        get { max(store.int("refresh_hours") ?? Self.defaultRefreshHours, 1) }
        set {
            store.setInt(newValue, "refresh_hours")
            changed()
        }
    }

    /// The player name sent to the provider. Blank puts the standard one back.
    public var userAgent: String {
        get {
            let saved = store.string("user_agent") ?? ""
            return saved.trimmingCharacters(in: .whitespaces).isEmpty ? XtreamApi.defaultUserAgent : saved
        }
        set {
            // Header values cannot hold line breaks or anything outside plain ASCII.
            let clean = String(newValue.unicodeScalars.filter { $0.value >= 32 && $0.value < 127 }.map(Character.init))
                .trimmingCharacters(in: .whitespaces)
            if clean.isEmpty || clean == XtreamApi.defaultUserAgent {
                store.remove("user_agent")
            } else {
                store.setString(clean, "user_agent")
            }
            api.userAgent = userAgent
            bulk.userAgent = userAgent
            changed()
        }
    }

    /// `bufferSmall`, `bufferNormal` or `bufferLarge`: how much video is held before it is shown.
    public var buffer: Int {
        get { store.int("buffer") ?? Self.bufferNormal }
        set {
            store.setInt(newValue, "buffer")
            changed()
        }
    }

    /// True to decode video in software instead of with the device's video chip.
    public var softwareVideo: Bool {
        get { store.bool("software_video") ?? false }
        set {
            store.setBool(newValue, "software_video")
            changed()
        }
    }

    /// `pictureFit`, `pictureStretch` or `pictureZoom`.
    public var picture: Int {
        get { store.int("picture") ?? Self.pictureFit }
        set {
            store.setInt(newValue, "picture")
            changed()
        }
    }

    /// Two-letter language code, or empty to take whichever sound track the stream puts first.
    public var audioLanguage: String {
        get { store.string("audio_lang") ?? "" }
        set {
            store.setString(newValue, "audio_lang")
            changed()
        }
    }

    /// Two-letter language code, or empty for no subtitles unless they are picked while watching.
    public var subtitleLanguage: String {
        get { store.string("subtitle_lang") ?? "" }
        set {
            store.setString(newValue, "subtitle_lang")
            changed()
        }
    }

    public var autoNext: Bool {
        get { store.bool("auto_next") ?? true }
        set {
            store.setBool(newValue, "auto_next")
            changed()
        }
    }

    /// True to play the channel tapped in a Live TV list in a small picture first. A setting
    /// that was never stored reads as on, so data from before it existed needs no migration.
    public var livePreview: Bool {
        get { store.bool("live_preview") ?? true }
        set {
            store.setBool(newValue, "live_preview")
            changed()
        }
    }

    /// True to hand every channel and title to another player app instead of the built-in one.
    public var externalPlayer: Bool {
        get { store.bool("external_player") ?? false }
        set {
            store.setBool(newValue, "external_player")
            changed()
        }
    }

    public func sort(_ kind: Int) -> Int {
        store.int("sort_\(kind)") ?? Db.sortDefault
    }

    public func setSort(_ kind: Int, _ sort: Int) {
        store.setInt(sort, "sort_\(kind)")
    }

    /// Formats a time of day the way the Clock setting says.
    public func clock() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = time24 ? "HH:mm" : "h:mm a"
        return f
    }

    // MARK: - Parental lock

    public var hasPin: Bool { store.string("pin") != nil }

    /// True once the PIN was entered; lasts until the app is closed or locked again.
    public var unlocked: Bool {
        get { lock.withLock { _unlocked } }
        set {
            lock.withLock { _unlocked = newValue }
            changed()
        }
    }

    /// Locked categories stay out of lists and search until the PIN is entered.
    public var hideLocked: Bool { hasPin && !unlocked }

    public func checkPin(_ pin: String) -> Bool {
        store.string("pin") == Self.hash(pin)
    }

    public func setPin(_ pin: String?) {
        store.setString(pin.map(Self.hash), "pin")
        changed()
    }

    private static func hash(_ pin: String) -> String {
        SHA256.hex("tempo:\(pin)")
    }

    // MARK: - Catalogue refresh

    private func syncKey(_ id: Int, _ kind: Int) -> String { "synced_\(id)_\(kind)" }
    private func errorKey(_ id: Int, _ kind: Int) -> String { "sync_error_\(id)_\(kind)" }

    public static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    /// Why the last attempt at this list failed; nil when it worked, or was never made.
    public func lastSyncError(_ kind: Int) -> String? {
        store.string(errorKey(account?.id ?? 0, kind))
    }

    /// Pauses, in seconds, before a list that failed is asked for again. Providers commonly
    /// refuse or cut off a big download that follows straight after another one, and answer it
    /// a little later.
    public var retryPauses: [TimeInterval] = [4, 15]

    /// When the list was last fetched, in milliseconds since 1970; 0 for never.
    public func lastSync(_ kind: Int) -> Int64 {
        store.int64(syncKey(account?.id ?? 0, kind)) ?? 0
    }

    /// When the oldest of the three lists was fetched; 0 when one never was.
    public var lastSync: Int64 {
        Self.all.map { lastSync($0) }.min() ?? 0
    }

    public func staleKinds(now: Int64 = Repo.nowMs()) -> [Int] {
        let limit = Int64(refreshHours) * 60 * 60 * 1000
        return Self.all.filter { now - lastSync($0) > limit }
    }

    public func needsSync() -> Bool {
        !staleKinds().isEmpty
    }

    /// Refreshes the given lists in the background. Requests made during a refresh run after it.
    public func startSync(_ kinds: [Int] = Repo.all) {
        Task.detached(priority: .utility) { await self.sync(kinds) }
    }

    public func sync(_ kinds: [Int] = Repo.all) async {
        let mine: Bool = lock.withLock {
            for kind in kinds where !pending.contains(kind) { pending.append(kind) }
            if syncing { return false }      // the running refresh picks these up when it is done
            syncing = true
            return true
        }
        guard mine else { return }
        while true {
            let next: (kinds: [Int], account: Account)? = lock.withLock {
                let batch = pending
                pending.removeAll()
                guard !batch.isEmpty, let a = _account else {
                    syncing = false
                    return nil
                }
                return (batch, a)
            }
            guard let next else { break }
            await runBatch(next.account, dbFor(next.account.id), next.kinds)
        }
    }

    private func setSync(_ state: SyncState) {
        lock.withLock { _sync = state }
        notify(.sync)
    }

    private func runBatch(_ a: Account, _ target: Db, _ kinds: [Int]) async {
        let order = Array(Set(kinds)).sorted()
        var reasons: [Int: String] = [:]
        // One list at a time, Live TV first: each list is usable as soon as it lands, and
        // providers that allow one connection are not asked for three downloads at once.
        var todo = order
        for round in 0...retryPauses.count {
            var failed: [Int] = []
            for (i, kind) in todo.enumerated() {
                let done = order.count - todo.count + i - failed.count
                setSync(.running(done: max(done, 0), total: order.count, now: kind, queued: Array(todo.dropFirst(i + 1))))
                var reason: String?
                do {
                    try await importKind(a, target, kind)
                } catch {
                    reason = Self.reason(for: error)
                }
                if let reason {
                    reasons[kind] = reason
                    failed.append(kind)
                    store.setString(reason, errorKey(a.id, kind))
                } else {
                    reasons[kind] = nil
                    store.setInt64(Self.nowMs(), syncKey(a.id, kind))
                    store.remove(errorKey(a.id, kind))
                }
                lock.withLock { _version += 1 }
                notify(.catalogue(kind))
            }
            // When nothing at all came through, the provider is down or the device is offline:
            // waiting would only delay saying so. When some lists arrived, the rest are worth
            // another go after a pause.
            if failed.isEmpty || failed.count == order.count || round == retryPauses.count { break }
            setSync(.running(done: order.count - failed.count, total: order.count, now: -1, queued: failed))
            try? await Task.sleep(nanoseconds: UInt64(retryPauses[round] * 1_000_000_000))
            todo = failed
        }
        if reasons.isEmpty {
            setSync(.idle)
        } else if reasons.count == order.count && Set(reasons.values).count == 1 {
            // Everything failed the same way: the reason alone says it.
            setSync(.failed(reasons.values.first!))
        } else {
            setSync(.failed(reasons.keys.sorted().map { "\(Kind.name($0)) (\(reasons[$0]!))" }.joined(separator: ", ")))
        }
    }

    private static func reason(for error: Error) -> String {
        if let e = error as? XtreamError {
            // The lead-in reads well on the sign-in screen and badly in "Could not update: …".
            let lead = "Cannot reach the server ("
            if e.message.hasPrefix(lead) && e.message.hasSuffix(")") {
                return String(e.message.dropFirst(lead.count).dropLast())
            }
            return e.message
        }
        if let e = error as? SQLiteError { return "this device could not store the list (\(e.message))" }
        return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }

    /// The fields of a list row that are kept; the parser passes over everything else.
    private static let stored: Set<String> = [
        "stream_id", "series_id", "num", "name", "stream_icon", "cover", "category_id", "container_extension",
        "rating", "tv_archive", "tv_archive_duration", "added", "last_modified",
    ]

    private final class Collected {
        var categories: [(id: String, name: String)] = []
    }

    private func importKind(_ a: Account, _ target: Db, _ kind: Int) async throws {
        let actions: (cats: String, list: String, id: String, icon: String)
        switch kind {
        case Kind.live: actions = ("get_live_categories", "get_live_streams", "stream_id", "stream_icon")
        case Kind.movie: actions = ("get_vod_categories", "get_vod_streams", "stream_id", "stream_icon")
        default: actions = ("get_series_categories", "get_series", "series_id", "cover")
        }
        let collected = Collected()
        try await bulk.eachRow(a, actions.cats) { r in
            if let id = r["category_id"], !id.isEmpty {
                collected.categories.append((id, (r["category_name"] ?? "").trimmingCharacters(in: .whitespaces)))
            }
        }
        let imp = try target.importer(kind)
        do {
            try await bulk.eachRow(a, actions.list, only: Self.stored) { r in
                guard let id = r[actions.id].flatMap({ Int($0) }) else { return }
                let archived = r["tv_archive"].flatMap { Int($0) } == 1
                try imp.add(
                    id: id,
                    num: r["num"].flatMap { Int($0) } ?? 0,
                    name: (r["name"] ?? "").trimmingCharacters(in: .whitespaces),
                    icon: r[actions.icon] ?? "",
                    cat: r["category_id"] ?? "",
                    ext: r["container_extension"] ?? "",
                    rating: r["rating"] ?? "",
                    archive: archived ? max(r["tv_archive_duration"].flatMap { Int($0) } ?? 1, 1) : 0,
                    added: (r["added"] ?? r["last_modified"]).flatMap { Int64($0) } ?? 0
                )
            }
        } catch {
            imp.abort()
            throw error
        }
        // A provider that is overloaded sometimes answers with nothing at all. That is not taken
        // to mean the list is now empty: the one already here is kept and the refresh counts as
        // failed.
        if imp.size == 0 && target.stored(kind) > 0 {
            imp.abort()
            throw XtreamError("the provider sent an empty list")
        }
        try imp.commit(collected.categories)
    }

    // MARK: - Guide (on demand)

    private func shifted(_ list: [Epg]) -> [Epg] {
        let by = Int64(epgShift) * 3600
        if by == 0 { return list }
        return list.map {
            var e = $0
            e.start += by
            e.end += by
            return e
        }
    }

    /// Drops the guide entries held in memory, so the next look at a channel asks the provider again.
    public func forgetGuide() {
        lock.withLock { epgCache.removeAll() }
    }

    /// Now and next for one channel. Kept for a few minutes; never throws.
    public func epg(_ streamId: Int) async -> [Epg] {
        guard let a = account else { return [] }
        let now = Date()
        if let hit = lock.withLock({ epgCache[streamId] }), now.timeIntervalSince(hit.at) < Self.epgLifetime {
            return hit.list
        }
        // A request that failed, or was dropped because the viewer moved on, says nothing
        // about the channel. Keeping its empty answer would hide the guide for minutes.
        guard let fetched = try? await api.shortEpg(a, streamId), !Task.isCancelled else { return [] }
        let list = shifted(fetched)
        lock.withLock {
            // Listings fetched for one profile must not show up under another.
            guard _account?.id == a.id else { return }
            epgCache[streamId] = (now, list)
            if epgCache.count > Self.epgKept, let oldest = epgCache.min(by: { $0.value.at < $1.value.at }) {
                epgCache[oldest.key] = nil
            }
        }
        return list
    }

    /// The whole guide for one channel, past and future. Throws when the panel cannot be reached.
    public func epgTable(_ streamId: Int) async throws -> [Epg] {
        guard let a = account else { return [] }
        return shifted(try await api.epgTable(a, streamId))
    }

    // MARK: - Continue watching

    public struct Recent: Equatable, Sendable {
        public let item: Item
        /// How far through, 1 to 99; nil when that is not known or does not apply.
        public let percent: Int?
        /// For a series: the episode it was left on.
        public let last: LastEpisode?

        /// The line under the name: what opening it will do.
        public var tag: String {
            switch item.kind {
            case Kind.movie: return "Resume movie"
            case Kind.series:
                guard let last else { return "Continue series" }
                if !last.done { return "Continue  ·  \(last.short)" }
                return last.wasLast ? "Watched to \(last.short)" : "Next after \(last.short)"
            default: return "Live TV"
            }
        }
    }

    /// Movies part-way through, then series an episode was last played from, then channels.
    public func continueWatching() -> [Recent] {
        let hide = hideLocked
        let db = db
        var out = db.inProgress(limit: 6, hideLocked: hide).map { Recent(item: $0.item, percent: $0.percent, last: nil) }
        for series in db.items(Kind.series, limit: 6, recentOnly: true, hideLocked: hide) {
            let last = db.lastEpisode(series.id)
            var percent: Int?
            if let last, !last.done, let seen = db.progress("e\(last.episode)"), seen.dur > 0 {
                percent = min(max(Int(seen.pos * 100 / seen.dur), 1), 99)
            }
            out.append(Recent(item: series, percent: percent, last: last))
        }
        out += db.items(Kind.live, limit: 10, recentOnly: true, hideLocked: hide).map { Recent(item: $0, percent: nil, last: nil) }
        return out
    }

    /// Takes one entry out of Continue watching. A movie is listed because it has a place to
    /// resume from; channels and series because they were watched lately.
    public func removeFromContinueWatching(_ item: Item) {
        if item.kind == Kind.movie {
            db.clearProgress("m\(item.id)")
        } else {
            db.removeRecent(item.kind, item.id)
        }
        notify(.settings)
    }
}
