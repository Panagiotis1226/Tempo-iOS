import Foundation

public enum Kind {
    public static let live = 0
    public static let movie = 1
    public static let series = 2

    public static func name(_ kind: Int) -> String {
        switch kind {
        case live: return "Live TV"
        case movie: return "Movies"
        default: return "Series"
        }
    }
}

public struct Account: Equatable, Sendable {
    /// Where player_api.php lives; always ends with "/".
    public var baseUrl: String
    public var username: String
    public var password: String
    /// scheme://host:port that serves streams, from server_info.
    public var origin: String
    public var status: String
    /// Unix seconds; 0 means it never expires.
    public var expDate: Int64
    public var maxConnections: Int
    /// Local profile number; picks the catalogue file.
    public var id: Int

    public init(
        baseUrl: String, username: String, password: String, origin: String, status: String,
        expDate: Int64, maxConnections: Int, id: Int = 0
    ) {
        self.baseUrl = baseUrl
        self.username = username
        self.password = password
        self.origin = origin
        self.status = status
        self.expDate = expDate
        self.maxConnections = maxConnections
        self.id = id
    }

    /// The server as shown to the user: no scheme, no trailing slash.
    public var server: String {
        var s = baseUrl
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// What the user sees in the list of profiles.
    public var label: String { username + "  @  " + server }
}

public struct Category: Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let count: Int

    public init(id: String, name: String, count: Int) {
        self.id = id
        self.name = name
        self.count = count
    }
}

/// One row of the catalogue: a channel, a movie or a series. Kept small on purpose.
public struct Item: Equatable, Hashable, Sendable {
    public let kind: Int
    public let id: Int
    public let num: Int
    public let name: String
    public let icon: String
    public let ext: String
    public let rating: String
    public var fav: Bool
    /// Days of catch-up the channel keeps; 0 for none.
    public let archive: Int

    public init(
        kind: Int, id: Int, num: Int, name: String, icon: String, ext: String, rating: String,
        fav: Bool, archive: Int = 0
    ) {
        self.kind = kind
        self.id = id
        self.num = num
        self.name = name
        self.icon = icon
        self.ext = ext
        self.rating = rating
        self.fav = fav
        self.archive = archive
    }
}

public struct Epg: Equatable, Hashable, Sendable {
    public var title: String
    public var description: String
    /// Unix seconds.
    public var start: Int64
    public var end: Int64
    /// The start as the panel wrote it, in the panel's own time zone.
    public var startRaw: String
    /// The panel can replay it.
    public var archived: Bool

    public init(
        title: String, description: String, start: Int64, end: Int64, startRaw: String = "",
        archived: Bool = false
    ) {
        self.title = title
        self.description = description
        self.start = start
        self.end = end
        self.startRaw = startRaw
        self.archived = archived
    }
}

/// What is on now and what follows it, picked out of a channel's listings.
public struct Guide: Equatable, Sendable {
    /// How many programmes after the current one are shown.
    public static let upcoming = 5

    public let current: Epg?
    public let next: [Epg]

    /// - Parameter now: unix seconds
    public static func at(_ listings: [Epg], now: Int64, count: Int = upcoming) -> Guide {
        let sorted = listings.sorted { $0.start < $1.start }
        let current = sorted.last { $0.start <= now && now < $0.end }
        var next: [Epg] = []
        var lastStart = current?.start ?? Int64.min
        for e in sorted {
            // Panels sometimes send a listing twice; each start time is listed once.
            if e.end <= now || e.end <= e.start || e.start <= lastStart { continue }
            next.append(e)
            lastStart = e.start
            if next.count == count { break }
        }
        return Guide(current: current, next: next)
    }
}

public struct MovieDetail: Equatable, Sendable {
    public var plot = ""
    public var genre = ""
    public var cast = ""
    public var director = ""
    public var duration = ""
    public var releaseDate = ""
    public var rating = ""
    public var image = ""

    public init() {}
}

public struct Episode: Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let season: Int
    public let num: Int
    public let ext: String
    public let plot: String
    public let image: String
    public let duration: String

    public init(
        id: String, title: String, season: Int, num: Int, ext: String, plot: String = "",
        image: String = "", duration: String = ""
    ) {
        self.id = id
        self.title = title
        self.season = season
        self.num = num
        self.ext = ext
        self.plot = plot
        self.image = image
        self.duration = duration
    }

    /// "S2 E5  ·  The Return", or just "S2 E5" when the episode has no title.
    public var label: String {
        "S\(season) E\(num)" + (title.trimmingCharacters(in: .whitespaces).isEmpty ? "" : "  ·  \(title)")
    }
}

public struct SeriesDetail: Equatable, Sendable {
    public var plot = ""
    public var genre = ""
    public var cast = ""
    public var cover = ""
    /// Season numbers in order, each with its episodes in order.
    public var seasons: [(number: Int, episodes: [Episode])] = []

    public init() {}

    /// Every episode, season after season.
    public var episodes: [Episode] { seasons.flatMap { $0.episodes } }

    public static func == (a: SeriesDetail, b: SeriesDetail) -> Bool {
        a.plot == b.plot && a.genre == b.genre && a.cast == b.cast && a.cover == b.cover
            && a.seasons.map { $0.number } == b.seasons.map { $0.number }
            && a.seasons.map { $0.episodes } == b.seasons.map { $0.episodes }
    }
}

/// Where a series was left. `done` means `episode` was watched to the end, and `wasLast` that
/// no episode came after it then (one may have been added since).
public struct LastEpisode: Equatable, Sendable {
    public let episode: String
    public let label: String
    public let done: Bool
    public let wasLast: Bool

    public init(episode: String, label: String, done: Bool, wasLast: Bool = false) {
        self.episode = episode
        self.label = label
        self.done = done
        self.wasLast = wasLast
    }

    /// "S2 E5" out of "S2 E5  ·  The Return".
    public var short: String {
        guard let r = label.range(of: "  ·  ") else { return label }
        return String(label[..<r.lowerBound])
    }
}

/// Something the player can play.
public struct PlayEntry: Equatable, Sendable {
    /// Resume-position key, e.g. "m501" or "e9001".
    public let key: String
    public let title: String
    public let subtitle: String
    public let url: String
    public let icon: String
    public let live: Bool
    /// The channel or movie; for an episode, the series it belongs to.
    public let streamId: Int
    public let number: Int

    public init(
        key: String, title: String, subtitle: String, url: String, icon: String, live: Bool,
        streamId: Int, number: Int = 0
    ) {
        self.key = key
        self.title = title
        self.subtitle = subtitle
        self.url = url
        self.icon = icon
        self.live = live
        self.streamId = streamId
        self.number = number
    }

    /// The episode id when this is an episode of a series, otherwise nil.
    public var episodeId: String? {
        (!live && streamId > 0 && key.hasPrefix("e")) ? String(key.dropFirst()) : nil
    }
}

/// One way of asking for a recording.
public struct CatchupWay: Equatable, Sendable {
    public let url: String

    public init(url: String) {
        self.url = url
    }
}
