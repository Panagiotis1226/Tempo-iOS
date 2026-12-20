import Foundation

/// What the player is working through: a channel list for changing channel, or the episodes
/// of a series. Entries are produced on demand so a 50,000-channel list is never copied.
public final class Playlist {
    /// A list together with the place in it, so the player can come back to a channel later.
    public struct State {
        let size: Int
        let index: Int
        let provider: (Int) -> PlayEntry
        let idAt: ((Int) -> Int)?
        public let streamId: Int
        public let owner: Int
        let label: String
        let tag: String
    }

    public static let all = "all"
    public static let favourites = "fav"
    public static let recent = "recent"

    public static func category(_ id: String) -> String { "cat:\(id)" }

    public private(set) var size = 0
    public var index = 0
    private var provider: (Int) -> PlayEntry = { _ in fatalError("empty playlist") }
    private var idAt: ((Int) -> Int)?

    /// What the list is, in words ("Sports"), for the heading of the channel list over the
    /// picture. Empty when unknown.
    public private(set) var label = ""

    /// Which list it is: `all`, `favourites`, `recent`, `category(_:)` or empty for anything
    /// else (search results, say).
    public private(set) var tag = ""

    /// The channels watched most recently, newest first, for the "last channel" button.
    private var watched: [State] = []

    public init() {}

    /// - Parameter idAt: a cheap way to read the stream id at a position, so a channel can be
    ///   found in a long list without building every entry
    public func set(
        size: Int, index: Int, idAt: ((Int) -> Int)? = nil, label: String = "", tag: String = "",
        provider: @escaping (Int) -> PlayEntry
    ) {
        self.label = label
        self.tag = tag
        self.size = size
        self.index = min(max(index, 0), max(size - 1, 0))
        self.provider = provider
        self.idAt = idAt
    }

    public func single(_ entry: PlayEntry) {
        set(size: 1, index: 0) { _ in entry }
    }

    /// A list of live channels, in the order given.
    public func channels(_ account: Account, format: String, list: [Item], index: Int, label: String = "", tag: String = "") {
        set(size: list.count, index: index, idAt: { list[$0].id }, label: label, tag: tag) { i in
            let it = list[i]
            return PlayEntry(
                key: "l\(it.id)", title: it.name, subtitle: "", url: XtreamApi.liveUrl(account, it.id, format),
                icon: it.icon, live: true, streamId: it.id, number: it.num
            )
        }
    }

    /// The episodes of a series, every season in order, so "next episode" carries on into the
    /// next season.
    public func episodes(_ account: Account, seriesId: Int, name: String, icon: String, episodes: [Episode], index: Int) {
        set(size: episodes.count, index: index, label: name) { i in
            let e = episodes[i]
            return PlayEntry(
                key: "e\(e.id)", title: name, subtitle: e.label, url: XtreamApi.episodeUrl(account, e.id, e.ext),
                icon: icon, live: false, streamId: seriesId
            )
        }
    }

    /// Where to carry on in `episodes`: the one that was left part-way, or the one after it
    /// when it was watched to the end. -1 when there is nothing to carry on with.
    public static func resumeIndex(_ episodes: [Episode], _ last: LastEpisode?) -> Int {
        guard let last, let at = episodes.firstIndex(where: { $0.id == last.episode }) else { return -1 }
        if !last.done { return at }
        return at + 1 < episodes.count ? at + 1 : -1
    }

    public var isEmpty: Bool { size == 0 }

    public func current() -> PlayEntry { provider(index) }

    public func entry(_ i: Int) -> PlayEntry { provider(i) }

    public var hasNext: Bool { size > 1 && index < size - 1 }
    public var hasPrevious: Bool { size > 1 && index > 0 }

    /// Position of a stream in the list, or -1.
    public func indexOf(_ streamId: Int) -> Int {
        for i in 0..<size where (idAt.map { $0(i) } ?? provider(i).streamId) == streamId { return i }
        return -1
    }

    // MARK: - Last channel

    /// Call once the current channel has really been watched, not merely passed on the way
    /// to another.
    public func noteWatched(owner: Int) {
        guard size > 0 else { return }
        let e = current()
        guard e.live else { return }
        watched.removeAll { $0.streamId == e.streamId || $0.owner != owner }
        watched.insert(
            State(size: size, index: index, provider: provider, idAt: idAt, streamId: e.streamId, owner: owner, label: label, tag: tag),
            at: 0
        )
        while watched.count > 3 { watched.removeLast() }
    }

    /// The channel watched before `streamId`, if there is one for this user.
    public func previous(_ streamId: Int, owner: Int) -> State? {
        watched.first { $0.owner == owner && $0.streamId != streamId }
    }

    public func restore(_ state: State) {
        size = state.size
        index = state.index
        provider = state.provider
        idAt = state.idAt
        label = state.label
        tag = state.tag
    }

    public func forgetWatched() {
        watched.removeAll()
    }
}
