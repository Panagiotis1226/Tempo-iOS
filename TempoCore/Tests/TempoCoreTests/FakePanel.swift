import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import TempoCore

/// An Xtream Codes panel small enough to live inside a unit test. Login: demo / demo.
final class FakePanel: HTTPTransport, @unchecked Sendable {
    struct Down: Error {}

    private let lock = NSLock()
    let channels: Int
    let quirks: Bool

    /// Every request, as path?query.
    private(set) var paths: [String] = []
    /// The User-Agent each action was last asked for with.
    private(set) var agents: [String: String] = [:]

    /// The short guide lists a whole evening instead of two programmes.
    var longGuide = false
    /// The sign-in the panel accepts; a provider can change either.
    var username = "demo"
    var password = "demo"
    /// How many more times an action is answered with HTTP 500; -1 for every time.
    var failing: [String: Int] = [:]
    /// Actions answered with nothing at all, as an overloaded panel does.
    var blank: Set<String> = []
    /// Actions whose reply stops half-way.
    var cut: Set<String> = []
    /// Nothing answers at all, as when the device is offline.
    var unreachable = false
    /// How big the pieces of a reply are; small ones exercise rows split across pieces.
    var chunk = 700
    var movies = 1

    init(channels: Int = 50, quirks: Bool = false) {
        self.channels = channels
        self.quirks = quirks
    }

    let url = "panel.test:8080"

    func requests(_ action: String) -> Int {
        lock.withLock { paths.filter { $0.hasSuffix("action=\(action)") || $0.contains("action=\(action)&") }.count }
    }

    private func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }

    func get(_ url: URL, userAgent: String, body: @escaping (Data) throws -> Void) async throws -> HTTPReply {
        if unreachable { throw URLError(.cannotConnectToHost) }
        var url = url
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        if parts.path == "/old/player_api.php" {
            url = URL(string: "http://\(self.url)/player_api.php?\(parts.percentEncodedQuery ?? "")")!
        }
        let query = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let action = query["action"]
        lock.withLock {
            paths.append(parts.path + "?" + (parts.percentEncodedQuery ?? ""))
            agents[action ?? "login"] = userAgent
        }
        let reply = answer(path: URLComponents(url: url, resolvingAgainstBaseURL: false)!.path, query: query, action: action)
        if (200..<300).contains(reply.status) {
            var bytes = Array(reply.body.utf8)
            if let action, cut.contains(action) { bytes.removeLast(bytes.count / 2) }
            var at = 0
            while at < bytes.count {
                let end = min(at + chunk, bytes.count)
                try body(Data(bytes[at..<end]))
                at = end
            }
        }
        return HTTPReply(status: reply.status, url: url)
    }

    private func answer(path: String, query: [String: String], action: String?) -> (status: Int, body: String) {
        if path != "/player_api.php" { return (404, "") }
        if query["username"] != username || query["password"] != password { return (200, #"{"user_info":{"auth":0}}"#) }
        let failed: Bool = lock.withLock {
            let left = failing[action ?? ""] ?? 0
            if left == 0 { return false }
            if left > 0 { failing[action ?? ""] = left - 1 }
            return true
        }
        if failed { return (500, "") }
        if let action, blank.contains(action) { return (200, "") }
        let now = Int(Date().timeIntervalSince1970)
        switch action {
        case nil:
            return (200, """
            {"user_info":{"username":"demo","password":"demo","message":"","auth":1,"status":"Active",
             "exp_date":"1893456000","is_trial":"0","active_cons":"0","created_at":"1700000000",
             "max_connections":"2","allowed_output_formats":["m3u8","ts"]},
             "server_info":{"url":"panel.test","port":"8080","https_port":"443",
             "server_protocol":"http","rtmp_port":"1935","timezone":"UTC","timestamp_now":1,"time_now":"x"}}
            """)
        case "get_live_categories":
            return (200, """
            [{"category_id":"1","category_name":"News","parent_id":0},
             {"category_id":"2","category_name":"Sports","parent_id":0},
             {"category_id":"3","category_name":"Empty","parent_id":0}]
            """)
        case "get_vod_categories": return (200, #"[{"category_id":"10","category_name":"Action","parent_id":0}]"#)
        case "get_series_categories": return (200, #"[{"category_id":"20","category_name":"Drama","parent_id":0}]"#)
        case "get_live_streams":
            var s = quirks ? "{" : "["
            for i in 1...max(channels, 1) where channels > 0 {
                if i > 1 { s += "," }
                if quirks { s += "\"\(i)\":" }
                let id = quirks ? "\"\(1000 + i)\"" : "\(1000 + i)"
                s += #"{"num":\#(i),"name":"Channel \#(i) \#(i % 2 == 0 ? "HD" : "SD")","stream_type":"live","stream_id":\#(id),"#
                s += #""stream_icon":"","epg_channel_id":null,"added":"\#(1_700_000_000 + i)","category_id":"\#(i % 2 == 0 ? 2 : 1)","#
                s += #""custom_sid":"","tv_archive":\#(i == 1 ? 1 : 0),"direct_source":"","tv_archive_duration":\#(i == 1 ? 3 : 0),"category_ids":[1,2]}"#
            }
            return (200, s + (quirks ? "}" : "]"))
        case "get_vod_streams":
            let rows = (0..<movies).map { n -> String in
                let name = n == 0 ? "Test Movie" : "Movie \(n + 1)"
                return #"{"num":\#(n + 1),"name":"\#(name)","stream_type":"movie","stream_id":\#(501 + n),"#
                    + #""stream_icon":"","rating":"7.5","rating_5based":3.8,"added":"\#(n + 1)","category_id":"10","#
                    + #""container_extension":"mkv","custom_sid":"","direct_source":""}"#
            }
            return (200, "[" + rows.joined(separator: ",") + "]")
        case "get_series":
            return (200, """
            [{"num":1,"name":"Test Show","series_id":900,"cover":"","plot":"A \\"quoted\\" plot.",
              "cast":"A","director":"B","genre":"Drama","releaseDate":"2020","last_modified":"1","rating":"8",
              "backdrop_path":["http://x/y.jpg"],"youtube_trailer":"","category_id":"20"}]
            """)
        case "get_vod_info":
            return (200, """
            {"info":{"plot":"Movie plot.","genre":"Action","cast":"X","director":"Y",
             "duration":"01:30:00","releasedate":"2021-05-05","rating":7.5,"movie_image":""},
             "movie_data":{"stream_id":501,"container_extension":"mkv"}}
            """)
        case "get_series_info":
            func ep(_ id: Int, _ s: Int, _ n: Int) -> String {
                #"{"id":"\#(id)","episode_num":\#(n),"title":"Ep \#(n)","container_extension":"mp4","season":\#(s),"info":{"plot":"p","duration":"00:45:00","movie_image":""}}"#
            }
            let s1 = "[\(ep(9002, 1, 2)),\(ep(9001, 1, 1))]"
            let s2 = "[\(ep(9003, 2, 1))]"
            let eps = quirks ? "[\(s1),\(s2)]" : #"{"1":\#(s1),"2":\#(s2)}"#
            return (200, #"{"seasons":[],"info":{"plot":"Show plot.","genre":"Drama","cast":"A","cover":""},"episodes":\#(eps)}"#)
        case "get_short_epg":
            if longGuide {
                // A full evening, with one listing sent twice as some panels do. Only as many as were asked for.
                let titles = ["Evening News", "Weather", "Weather", "Quiz Hour", "Documentary", "Football", "Late Film", "Night Music", "Sign-off"]
                var from = now - 600
                var last = ""
                var rows: [String] = []
                for (n, title) in titles.enumerated() {
                    if title == last { from -= 1200 }
                    last = title
                    rows.append(#"{"id":"\#(n)","title":"\#(b64(title))","description":"","start_timestamp":"\#(from)","stop_timestamp":"\#(from + 1200)"}"#)
                    from += 1200
                }
                return (200, #"{"epg_listings":[\#(rows.prefix(Int(query["limit"] ?? "") ?? 4).joined(separator: ","))]}"#)
            }
            return (200, """
            {"epg_listings":[
             {"id":"1","title":"\(b64("Evening News"))","description":"\(b64("Headlines"))",
              "start":"2026-01-01 10:00:00","end":"2026-01-01 11:00:00",
              "start_timestamp":"\(now - 600)","stop_timestamp":"\(now + 600)"},
             {"id":"2","title":"\(b64("Weather"))","description":"",
              "start_timestamp":"\(now + 600)","stop_timestamp":"\(now + 1800)"}]}
            """)
        case "get_simple_data_table":
            return (200, """
            {"epg_listings":[
             {"id":"2","title":"\(b64("Evening News"))","description":"\(b64("Headlines"))","has_archive":0,"now_playing":1,
              "start":"2026-01-01 10:00:00","end":"2026-01-01 11:00:00",
              "start_timestamp":"\(now - 600)","stop_timestamp":"\(now + 600)"},
             {"id":"1","title":"\(b64("Morning Show"))","description":"\(b64("Earlier today"))","has_archive":1,"now_playing":0,
              "start":"2026-01-01 08:30:00","end":"2026-01-01 10:00:00",
              "start_timestamp":"\(now - 6000)","stop_timestamp":"\(now - 600)"},
             {"id":"3","title":"\(b64("Weather"))","description":"","has_archive":0,"now_playing":0,
              "start":"2026-01-01 11:00:00","end":"2026-01-01 11:30:00",
              "start_timestamp":"\(now + 600)","stop_timestamp":"\(now + 2400)"}]}
            """)
        default:
            return (200, "[]")
        }
    }
}

/// A repo on a fake panel with its own empty folder, signed in as demo unless told otherwise.
final class Bench {
    let panel: FakePanel
    let store = MemoryStore()
    let folder: URL
    let repo: Repo

    init(channels: Int = 50, quirks: Bool = false) {
        panel = FakePanel(channels: channels, quirks: quirks)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("tempo-tests-\(UUID().uuidString)")
        repo = Repo(store: store, http: panel, directory: folder)
        repo.retryPauses = [0.01, 0.01]
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A second repo on the same settings and files, as after closing and opening the app.
    func reopened() -> Repo {
        Repo(store: store, http: panel, directory: folder)
    }

    func signIn() async throws {
        try await repo.login(panel.url, "demo", "demo")
    }
}
