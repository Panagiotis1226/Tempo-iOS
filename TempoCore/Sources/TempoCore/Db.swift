import Foundation

/// Local copy of the catalogue. The app always reads from here, so screens open instantly and
/// scrolling never waits on the network.
public final class Db: @unchecked Sendable {
    public static let sortDefault = 0
    public static let sortAZ = 1
    public static let sortZA = 2
    public static let sortNewest = 3

    private static let staging = 10
    private static let batch = 2000
    private static let recentMax = 60
    private static let purgeChunk = 4000
    private static let columns = "i.id, i.num, i.name, i.icon, i.ext, i.rating, f.id IS NOT NULL, i.archive"

    public let path: String
    // Two connections on a write-ahead log: lists stay readable while a refresh is writing.
    private let writer: Connection
    private let reader: Connection
    private let slotLock = NSLock()
    private var slots = [-1, -1, -1]

    public init(path: String) throws {
        self.path = path
        writer = try Connection(path: path)
        try writer.run("PRAGMA journal_mode=WAL")
        // Everything here can be fetched again, so a write need not wait for the storage to
        // confirm every batch.
        try writer.run("PRAGMA synchronous=NORMAL")
        try Self.create(writer)
        reader = try Connection(path: path)
    }

    private static func create(_ db: Connection) throws {
        if db.scalar("PRAGMA user_version") >= 1 { return }
        try db.transaction {
            try db.run("CREATE TABLE IF NOT EXISTS category(kind INTEGER NOT NULL, id TEXT NOT NULL, name TEXT NOT NULL, pos INTEGER NOT NULL, PRIMARY KEY(kind, id))")
            try db.run(
                "CREATE TABLE IF NOT EXISTS item(kind INTEGER NOT NULL, id INTEGER NOT NULL, pos INTEGER NOT NULL, num INTEGER NOT NULL, "
                    + "name TEXT NOT NULL, icon TEXT NOT NULL, cat TEXT NOT NULL, ext TEXT NOT NULL, rating TEXT NOT NULL, "
                    + "archive INTEGER NOT NULL DEFAULT 0, added INTEGER NOT NULL DEFAULT 0, "
                    + "PRIMARY KEY(kind, id)) WITHOUT ROWID"
            )
            try db.run("CREATE INDEX IF NOT EXISTS item_cat ON item(kind, cat, pos)")
            try db.run("CREATE INDEX IF NOT EXISTS item_pos ON item(kind, pos)")
            // Only channels with catch-up, so listing them never reads the whole channel list.
            try db.run("CREATE INDEX IF NOT EXISTS item_arch ON item(kind, pos) WHERE archive>0")
            try db.run("CREATE TABLE IF NOT EXISTS fav(kind INTEGER NOT NULL, id INTEGER NOT NULL, PRIMARY KEY(kind, id)) WITHOUT ROWID")
            try db.run("CREATE TABLE IF NOT EXISTS progress(key TEXT PRIMARY KEY, pos INTEGER NOT NULL, dur INTEGER NOT NULL, at INTEGER NOT NULL)")
            try db.run("CREATE TABLE IF NOT EXISTS recent(kind INTEGER NOT NULL, id INTEGER NOT NULL, at INTEGER NOT NULL, PRIMARY KEY(kind, id)) WITHOUT ROWID")
            try db.run("CREATE TABLE IF NOT EXISTS lock(kind INTEGER NOT NULL, cat TEXT NOT NULL, PRIMARY KEY(kind, cat)) WITHOUT ROWID")
            try db.run("CREATE TABLE IF NOT EXISTS hidden(kind INTEGER NOT NULL, cat TEXT NOT NULL, PRIMARY KEY(kind, cat)) WITHOUT ROWID")
            // Under which value of item.kind the list in use is stored. A refresh writes the new
            // list under the other value and then flips this one row.
            try db.run("CREATE TABLE IF NOT EXISTS slot(kind INTEGER PRIMARY KEY, slot INTEGER NOT NULL)")
            // How many items each category has, worked out once per import, so totals come from
            // a few hundred small rows instead of every item.
            try db.run("CREATE TABLE IF NOT EXISTS tally(kind INTEGER NOT NULL, cat TEXT NOT NULL, n INTEGER NOT NULL, arch INTEGER NOT NULL, PRIMARY KEY(kind, cat)) WITHOUT ROWID")
            try db.run(
                "CREATE TABLE IF NOT EXISTS last_episode(series INTEGER PRIMARY KEY, episode TEXT NOT NULL, label TEXT NOT NULL, "
                    + "done INTEGER NOT NULL DEFAULT 0, at INTEGER NOT NULL)"
            )
            try db.run("PRAGMA user_version=1")
        }
    }

    private static func now() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    private static func rebuildTally(_ db: Connection, _ kind: Int, _ slot: Int) throws {
        try db.run("DELETE FROM tally WHERE kind=\(kind)")
        try db.run("INSERT INTO tally(kind, cat, n, arch) SELECT \(kind), cat, COUNT(*), 0 FROM item INDEXED BY item_cat WHERE kind=\(slot) GROUP BY cat")
        if kind != Kind.live { return }
        let archived = db.rows("SELECT cat, COUNT(*) FROM item INDEXED BY item_arch WHERE kind=\(slot) AND archive>0 GROUP BY cat") {
            ($0.text(0), $0.int(1))
        }
        for (cat, n) in archived {
            try db.run("UPDATE tally SET arch=? WHERE kind=\(kind) AND cat=?", [.int(n), .text(cat)])
        }
    }

    // MARK: - Where each list lives

    /// The value of item.kind the current list of `kind` is stored under.
    private func slot(_ kind: Int) -> Int {
        slotLock.lock()
        defer { slotLock.unlock() }
        if slots[kind] < 0 {
            var found = [0, 1, 2]
            for (k, s) in writer.rows("SELECT kind, slot FROM slot", [], { ($0.int(0), $0.int(1)) }) where (0...2).contains(k) {
                found[k] = s
            }
            slots = found
        }
        return slots[kind]
    }

    private func setSlot(_ kind: Int, _ slot: Int) {
        slotLock.lock()
        slots[kind] = slot
        slotLock.unlock()
    }

    /// Removes one slot's rows a few thousand at a time, so other writes get a turn in between.
    private func purge(_ slot: Int) {
        let sql = "DELETE FROM item WHERE kind=\(slot) AND id IN (SELECT id FROM item WHERE kind=\(slot) LIMIT \(Self.purgeChunk))"
        while true {
            let removed: Int = writer.locked {
                guard (try? writer.run(sql)) != nil else { return 0 }
                return writer.changes
            }
            if removed == 0 { break }
        }
    }

    // MARK: - Import

    /// Writes a fresh list for one kind. Rows land in the slot that is not in use, in short
    /// batches; `commit` then makes that slot the current one, which is a one-row change however
    /// long the list is, and the old rows are cleared away afterwards. Until `commit` the old
    /// list stays visible.
    public final class Importer {
        private struct Row {
            let id: Int, num: Int, name: String, icon: String, cat: String, ext: String, rating: String
            let archive: Int, added: Int64
        }

        private let db: Db
        private let kind: Int
        private let current: Int
        private let staging: Int
        private var insert: Statement?
        private var waiting: [Row] = []

        /// Rows handed over so far.
        public private(set) var size = 0

        fileprivate init(_ db: Db, _ kind: Int) throws {
            self.db = db
            self.kind = kind
            current = db.slot(kind)
            staging = current == kind ? kind + Db.staging : kind
            db.purge(staging)
            insert = try db.writer.prepare(
                "INSERT OR REPLACE INTO item(kind, id, pos, num, name, icon, cat, ext, rating, archive, added) VALUES(?,?,?,?,?,?,?,?,?,?,?)"
            )
            waiting.reserveCapacity(Db.batch)
        }

        public func add(
            id: Int, num: Int, name: String, icon: String, cat: String, ext: String, rating: String,
            archive: Int = 0, added: Int64 = 0
        ) throws {
            waiting.append(Row(id: id, num: num, name: name, icon: icon, cat: cat, ext: ext, rating: rating, archive: archive, added: added))
            size += 1
            if waiting.count >= Db.batch { try flush() }
        }

        // Each batch is its own short transaction, so a favourite or a resume position saved
        // while a long list is arriving waits for one batch at most.
        private func flush() throws {
            guard !waiting.isEmpty, let insert else { return }
            let first = size - waiting.count
            try db.writer.transaction {
                for (n, r) in waiting.enumerated() {
                    try insert.run([
                        .int(staging), .int(r.id), .int(first + n), .int(r.num), .text(r.name), .text(r.icon),
                        .text(r.cat), .text(r.ext), .text(r.rating), .int(r.archive), .int(r.added),
                    ])
                }
            }
            waiting.removeAll(keepingCapacity: true)
        }

        @discardableResult
        public func commit(_ categories: [(id: String, name: String)]) throws -> Int {
            try flush()
            insert = nil
            let w = db.writer
            try w.transaction {
                try w.run("INSERT OR REPLACE INTO slot(kind, slot) VALUES(\(kind), \(staging))")
                try Db.rebuildTally(w, kind, staging)
                try w.run("DELETE FROM category WHERE kind=?", [.int(kind)])
                let c = try w.prepare("INSERT OR REPLACE INTO category(kind, id, name, pos) VALUES(?,?,?,?)")
                for (n, cat) in categories.enumerated() {
                    try c.run([.int(kind), .text(cat.id), .text(cat.name), .int(n)])
                }
            }
            db.setSlot(kind, staging)
            db.purge(current)
            return size
        }

        public func abort() {
            waiting.removeAll()
            insert = nil
            db.purge(staging)
        }
    }

    public func importer(_ kind: Int) throws -> Importer {
        try Importer(self, kind)
    }

    // MARK: - Reads

    // Written without a reference to the outer row, so SQLite works each list out once per query
    // and not once per item.
    private func notHidden(_ kind: Int, _ column: String = "i.cat") -> String {
        " AND \(column) NOT IN (SELECT cat FROM hidden WHERE kind=\(kind))"
    }

    private func notLocked(_ kind: Int, _ column: String = "i.cat") -> String {
        " AND \(column) NOT IN (SELECT cat FROM lock WHERE kind=\(kind))"
    }

    /// Every row of the list in use, hidden and locked categories included.
    public func stored(_ kind: Int) -> Int {
        reader.scalar("SELECT COUNT(*) FROM item WHERE kind=\(slot(kind))")
    }

    public func count(_ kind: Int, hideLocked: Bool = false) -> Int {
        reader.scalar("SELECT COALESCE(SUM(n), 0) FROM tally WHERE kind=\(kind)" + notHidden(kind, "cat") + (hideLocked ? notLocked(kind, "cat") : ""))
    }

    // Favourites and recently watched are short lists: start from them and look each item up,
    // never the other way round.
    public func favCount(_ kind: Int, hideLocked: Bool = false) -> Int {
        reader.scalar("SELECT COUNT(*) FROM fav f CROSS JOIN item i ON i.kind=\(slot(kind)) AND i.id=f.id WHERE f.kind=\(kind)" + (hideLocked ? notLocked(kind) : ""))
    }

    public func recentCount(_ kind: Int, hideLocked: Bool = false) -> Int {
        reader.scalar("SELECT COUNT(*) FROM recent r CROSS JOIN item i ON i.kind=\(slot(kind)) AND i.id=r.id WHERE r.kind=\(kind)" + (hideLocked ? notLocked(kind) : ""))
    }

    /// Channels the panel keeps a replay archive for.
    public func archiveCount(hideLocked: Bool = false) -> Int {
        reader.scalar(
            "SELECT COALESCE(SUM(arch), 0) FROM tally WHERE kind=\(Kind.live)" + notHidden(Kind.live, "cat")
                + (hideLocked ? notLocked(Kind.live, "cat") : "")
        )
    }

    /// - Parameter includeHidden: also list the categories the user chose to hide
    public func categories(_ kind: Int, includeHidden: Bool = false) -> [Category] {
        reader.rows(
            "SELECT c.id, c.name, COALESCE(t.n, 0) FROM category c LEFT JOIN tally t ON t.kind=\(kind) AND t.cat=c.id WHERE c.kind=\(kind)"
                + (includeHidden ? "" : notHidden(kind, "c.id")) + " ORDER BY c.pos"
        ) { Category(id: $0.text(0), name: $0.text(1), count: $0.int(2)) }.filter { $0.count > 0 }
    }

    /// One page of a list.
    ///
    /// Hidden categories are left out unless one is asked for by id. Favourites and recently
    /// watched always show: the user picked those by hand.
    ///
    /// - Parameters:
    ///   - cat: category id, or nil for every category
    ///   - query: words to look for in the name, or nil
    ///   - limit: maximum rows, or -1 for all
    ///   - recentOnly: only what was watched lately, newest first
    ///   - archiveOnly: only channels with catch-up
    ///   - hideLocked: leave out everything in a locked category
    public func items(
        _ kind: Int, cat: String? = nil, favOnly: Bool = false, query: String? = nil, limit: Int = -1,
        offset: Int = 0, recentOnly: Bool = false, archiveOnly: Bool = false, sort: Int = Db.sortDefault,
        hideLocked: Bool = false
    ) -> [Item] {
        let slot = slot(kind)
        let fav = "fav f ON f.kind=\(kind) AND f.id=i.id"
        let searching = !(query ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        var sql = "SELECT \(Self.columns) FROM "
        if recentOnly {
            // Short lists the user made: start from them and look each item up.
            sql += "recent r CROSS JOIN item i ON i.kind=\(slot) AND i.id=r.id \(favOnly ? "JOIN" : "LEFT JOIN") \(fav) WHERE r.kind=\(kind)"
        } else if favOnly {
            sql += "fav f CROSS JOIN item i ON i.kind=\(slot) AND i.id=f.id WHERE f.kind=\(kind)"
        } else {
            // Say which index walks the list, so a long one comes out in order without being
            // sorted first. A search is left to SQLite: it has to read every name anyway.
            var index = ""
            if searching {
                index = ""
            } else if cat != nil {
                index = " INDEXED BY item_cat"
            } else if archiveOnly {
                index = " INDEXED BY item_arch"
            } else if sort == Self.sortDefault {
                index = " INDEXED BY item_pos"
            }
            sql += "item i\(index) LEFT JOIN \(fav) WHERE i.kind=\(slot)"
        }
        var args: [Bind] = []
        if let cat {
            sql += " AND i.cat=?"
            args.append(.text(cat))
        }
        if archiveOnly { sql += " AND i.archive>0" }
        if cat == nil && !favOnly && !recentOnly { sql += notHidden(kind) }
        if hideLocked { sql += notLocked(kind) }
        if searching, let query { sql += Self.match(query, &args) }
        if recentOnly {
            sql += " ORDER BY r.at DESC"
        } else {
            switch sort {
            case Self.sortAZ: sql += " ORDER BY i.name COLLATE NOCASE, i.pos"
            case Self.sortZA: sql += " ORDER BY i.name COLLATE NOCASE DESC, i.pos"
            case Self.sortNewest: sql += " ORDER BY i.added DESC, i.pos"
            default: sql += " ORDER BY i.pos"
            }
        }
        sql += " LIMIT \(limit) OFFSET \(offset)"
        return reader.rows(sql, args) { Self.read(kind, $0) }
    }

    private static func escape(_ word: String) -> String {
        word.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    /// The WHERE part for a typed search: every word has to be somewhere in the name, in any
    /// order. SQLite only ignores case for plain Latin letters, so each word is also tried in
    /// lower case, upper case and with a capital first letter; that covers Greek, Cyrillic and
    /// accented names.
    private static func match(_ query: String, _ args: inout [Bind]) -> String {
        var sql = ""
        for word in query.split(whereSeparator: { $0.isWhitespace }).prefix(6).map(String.init) {
            var forms: [String] = []
            for form in [word, word.lowercased(), word.uppercased(), word.lowercased().prefix(1).uppercased() + word.lowercased().dropFirst()]
            where !forms.contains(form) {
                forms.append(form)
            }
            sql += " AND (" + forms.map { _ in "i.name LIKE ? ESCAPE '\\'" }.joined(separator: " OR ") + ")"
            for form in forms { args.append(.text("%" + escape(form) + "%")) }
        }
        return sql
    }

    /// Search across a whole section, for the search screen: hidden categories are left out,
    /// names that start with what was typed come first, then names with a word that starts
    /// with it.
    public func search(_ kind: Int, _ query: String, limit: Int, hideLocked: Bool = false) -> [Item] {
        var args: [Bind] = []
        let wanted = Self.match(query, &args)
        if wanted.isEmpty { return [] }
        let typed = Self.escape(query.trimmingCharacters(in: .whitespaces))
        args.append(.text("\(typed)%"))
        args.append(.text("% \(typed)%"))
        return reader.rows(
            "SELECT \(Self.columns) FROM item i LEFT JOIN fav f ON f.kind=\(kind) AND f.id=i.id WHERE i.kind=\(slot(kind))"
                + notHidden(kind) + (hideLocked ? notLocked(kind) : "") + wanted
                + " ORDER BY CASE WHEN i.name LIKE ? ESCAPE '\\' THEN 0 WHEN i.name LIKE ? ESCAPE '\\' THEN 1 ELSE 2 END, i.pos LIMIT \(limit)",
            args
        ) { Self.read(kind, $0) }
    }

    /// How many names in a section `search` would find without its limit.
    public func searchCount(_ kind: Int, _ query: String, hideLocked: Bool = false) -> Int {
        var args: [Bind] = []
        let wanted = Self.match(query, &args)
        if wanted.isEmpty { return 0 }
        return reader.scalar(
            "SELECT COUNT(*) FROM item i WHERE i.kind=\(slot(kind))" + notHidden(kind) + (hideLocked ? notLocked(kind) : "") + wanted, args
        )
    }

    public func item(_ kind: Int, _ id: Int) -> Item? {
        reader.rows(
            "SELECT \(Self.columns) FROM item i LEFT JOIN fav f ON f.kind=\(kind) AND f.id=i.id WHERE i.kind=\(slot(kind)) AND i.id=?",
            [.int(id)]
        ) { Self.read(kind, $0) }.first
    }

    /// The channel with this number, for going to a channel by typing its number.
    public func itemByNum(_ kind: Int, _ num: Int, hideLocked: Bool = false) -> Item? {
        reader.rows(
            "SELECT \(Self.columns) FROM item i LEFT JOIN fav f ON f.kind=\(kind) AND f.id=i.id WHERE i.kind=\(slot(kind)) AND i.num=?"
                + notHidden(kind) + (hideLocked ? notLocked(kind) : "") + " ORDER BY i.pos LIMIT 1",
            [.int(num)]
        ) { Self.read(kind, $0) }.first
    }

    private static func read(_ kind: Int, _ c: Statement) -> Item {
        Item(
            kind: kind, id: c.int(0), num: c.int(1), name: c.text(2), icon: c.text(3), ext: c.text(4),
            rating: c.text(5), fav: c.int(6) != 0, archive: c.int(7)
        )
    }

    /// Movies that were started and not finished, most recent first, each with the percentage watched.
    public func inProgress(limit: Int, hideLocked: Bool = false) -> [(item: Item, percent: Int)] {
        // From the handful of resume positions to their movies by id. Matching the other way,
        // building a key from every movie, would read the whole movie list each time Home opens.
        reader.rows(
            "SELECT \(Self.columns), p.pos, p.dur FROM progress p CROSS JOIN item i ON i.kind=\(slot(Kind.movie)) AND i.id=CAST(substr(p.key, 2) AS INTEGER) "
                + "LEFT JOIN fav f ON f.kind=\(Kind.movie) AND f.id=i.id WHERE p.key LIKE 'm%' AND p.pos>10000"
                + (hideLocked ? notLocked(Kind.movie) : "") + " ORDER BY p.at DESC LIMIT \(limit)"
        ) { c in
            let dur = c.int64(9)
            return (Self.read(Kind.movie, c), dur > 0 ? min(max(Int(c.int64(8) * 100 / dur), 1), 99) : 0)
        }
    }

    // MARK: - Recently watched

    public func touchRecent(_ kind: Int, _ id: Int) {
        writer.attempt("INSERT OR REPLACE INTO recent(kind, id, at) VALUES(?,?,?)", [.int(kind), .int(id), .int(Self.now())])
        writer.attempt(
            "DELETE FROM recent WHERE kind=? AND id NOT IN (SELECT id FROM recent WHERE kind=? ORDER BY at DESC LIMIT \(Self.recentMax))",
            [.int(kind), .int(kind)]
        )
    }

    /// Takes one channel, movie or series out of "recently watched".
    public func removeRecent(_ kind: Int, _ id: Int) {
        writer.attempt("DELETE FROM recent WHERE kind=? AND id=?", [.int(kind), .int(id)])
    }

    public func clearRecent(_ kind: Int) {
        writer.attempt("DELETE FROM recent WHERE kind=?", [.int(kind)])
    }

    // MARK: - Parental lock

    public func lockedCategories(_ kind: Int) -> Set<String> {
        Set(reader.rows("SELECT cat FROM lock WHERE kind=?", [.int(kind)]) { $0.text(0) })
    }

    public func setLocked(_ kind: Int, _ cat: String, _ on: Bool) {
        if on {
            writer.attempt("INSERT OR IGNORE INTO lock(kind, cat) VALUES(?,?)", [.int(kind), .text(cat)])
        } else {
            writer.attempt("DELETE FROM lock WHERE kind=? AND cat=?", [.int(kind), .text(cat)])
        }
    }

    // MARK: - Hidden categories

    public func hiddenCategories(_ kind: Int) -> Set<String> {
        Set(reader.rows("SELECT cat FROM hidden WHERE kind=?", [.int(kind)]) { $0.text(0) })
    }

    /// How many of the categories the panel currently lists are hidden.
    public func hiddenCount(_ kind: Int) -> Int {
        reader.scalar("SELECT COUNT(*) FROM hidden h JOIN category c ON c.kind=h.kind AND c.id=h.cat WHERE h.kind=\(kind)")
    }

    public func setHidden(_ kind: Int, _ cat: String, _ on: Bool) {
        if on {
            writer.attempt("INSERT OR IGNORE INTO hidden(kind, cat) VALUES(?,?)", [.int(kind), .text(cat)])
        } else {
            writer.attempt("DELETE FROM hidden WHERE kind=? AND cat=?", [.int(kind), .text(cat)])
        }
    }

    /// Replaces the whole hidden set for one kind.
    public func setHiddenAll(_ kind: Int, _ cats: [String]) {
        try? writer.transaction {
            try writer.run("DELETE FROM hidden WHERE kind=?", [.int(kind)])
            for c in cats { try writer.run("INSERT OR IGNORE INTO hidden(kind, cat) VALUES(?,?)", [.int(kind), .text(c)]) }
        }
    }

    // MARK: - Favourites and resume

    public func setFav(_ kind: Int, _ id: Int, _ on: Bool) {
        if on {
            writer.attempt("INSERT OR IGNORE INTO fav(kind, id) VALUES(?,?)", [.int(kind), .int(id)])
        } else {
            writer.attempt("DELETE FROM fav WHERE kind=? AND id=?", [.int(kind), .int(id)])
        }
    }

    /// Many at once, in one transaction: a long selection is one write, and is all or nothing.
    public func setFavs(_ kind: Int, _ ids: [Int], _ on: Bool) {
        try? writer.transaction {
            for id in ids {
                if on {
                    try writer.run("INSERT OR IGNORE INTO fav(kind, id) VALUES(?,?)", [.int(kind), .int(id)])
                } else {
                    try writer.run("DELETE FROM fav WHERE kind=? AND id=?", [.int(kind), .int(id)])
                }
            }
        }
    }

    /// Position and duration in milliseconds, or nil.
    public func progress(_ key: String) -> (pos: Int64, dur: Int64)? {
        reader.rows("SELECT pos, dur FROM progress WHERE key=?", [.text(key)]) { ($0.int64(0), $0.int64(1)) }.first
    }

    public func saveProgress(_ key: String, pos: Int64, dur: Int64) {
        writer.attempt(
            "INSERT OR REPLACE INTO progress(key, pos, dur, at) VALUES(?,?,?,?)",
            [.text(key), .int(pos), .int(dur), .int(Self.now())]
        )
    }

    public func clearProgress(_ key: String) {
        writer.attempt("DELETE FROM progress WHERE key=?", [.text(key)])
    }

    // MARK: - The episode a series was left on

    /// - Parameter label: how the episode is shown, e.g. "S2 E5  ·  The Return"
    public func setLastEpisode(_ series: Int, _ episode: String, _ label: String) {
        writer.attempt(
            "INSERT OR REPLACE INTO last_episode(series, episode, label, done, at) VALUES(?,?,?,0,?)",
            [.int(series), .text(episode), .text(label), .int(Self.now())]
        )
    }

    /// The episode was watched to the end: the one after it is where to carry on.
    /// - Parameter wasLast: there was no episode after it at the time
    public func markEpisodeDone(_ series: Int, _ episode: String, wasLast: Bool = false) {
        writer.attempt(
            "UPDATE last_episode SET done=? WHERE series=? AND episode=?", [.int(wasLast ? 2 : 1), .int(series), .text(episode)]
        )
    }

    public func lastEpisode(_ series: Int) -> LastEpisode? {
        reader.rows("SELECT episode, label, done FROM last_episode WHERE series=?", [.int(series)]) {
            LastEpisode(episode: $0.text(0), label: $0.text(1), done: $0.int(2) != 0, wasLast: $0.int(2) == 2)
        }.first
    }

    public func clearAll() {
        for table in ["item", "category", "fav", "progress", "recent", "lock", "hidden", "tally", "slot", "last_episode"] {
            writer.attempt("DELETE FROM \(table)")
        }
        slotLock.lock()
        slots = [0, 1, 2]
        slotLock.unlock()
    }
}
