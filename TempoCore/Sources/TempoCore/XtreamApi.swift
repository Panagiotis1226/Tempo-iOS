import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct XtreamError: Error, LocalizedError, Equatable {
    public let message: String
    public let badCredentials: Bool

    public init(_ message: String, badCredentials: Bool = false) {
        self.message = message
        self.badCredentials = badCredentials
    }

    public var errorDescription: String? { message }
}

/// Xtream Codes player API. Every call is a GET to player_api.php with username, password and
/// an optional action.
public final class XtreamApi: @unchecked Sendable {
    /// What is sent unless the user picks another. Some panels reject agents they do not know.
    public static let defaultUserAgent = "IPTVSmartersPlayer"

    /// Listings asked for per channel: the one on now, the five after it, and a spare for one
    /// that has just ended.
    public static let shortEpg = 8

    private static let notAPanel = "That address did not answer like an Xtream Codes server"

    private let http: HTTPTransport
    private let lock = NSLock()
    private var agent = XtreamApi.defaultUserAgent

    /// The name given to the provider's server on every API call. The player sends the same one.
    public var userAgent: String {
        get { lock.withLock { agent } }
        set { lock.withLock { agent = newValue } }
    }

    public init(http: HTTPTransport) {
        self.http = http
    }

    // MARK: - Login

    public func login(_ rawUrl: String, _ username: String, _ password: String) async throws -> Account {
        guard let base = Self.normalizeBaseUrl(rawUrl) else { throw XtreamError("That server address is not valid") }
        let url = try Self.apiUrl(base, username, password, nil, [:])
        var body = Data()
        let reply = try await open(url) { body.append($0) }
        if reply.status == 404 { throw XtreamError("Server not found at that address (404)") }
        if !reply.ok { throw XtreamError("Server answered with HTTP \(reply.status)") }
        // If the panel redirected us, keep the address it sent us to.
        var rebased = base
        let final = reply.url.absoluteString
        if let r = final.range(of: "/player_api.php") { rebased = String(final[..<r.lowerBound]) + "/" }

        guard let root = JSON.parse(body), let user = root.obj("user_info") else { throw XtreamError(Self.notAPanel) }
        if Int(user.str("auth")) != 1 { throw XtreamError("Wrong username or password", badCredentials: true) }
        let status = user.str("status")
        if status.lowercased() != "active" {
            throw XtreamError("This account is \(status.isEmpty ? "not active" : status.lowercased())", badCredentials: true)
        }
        return Account(
            baseUrl: rebased,
            username: username,
            password: password,
            origin: Self.streamOrigin(root.obj("server_info"), rebased),
            status: status,
            expDate: Int64(user.str("exp_date")) ?? 0,
            maxConnections: Int(user.str("max_connections")) ?? 0
        )
    }

    // MARK: - Catalogue

    /// Reads a list action as it downloads and hands each row to `onRow` as a map of its plain
    /// fields. Nothing is held back, so the size of the list does not matter.
    public func eachRow(
        _ account: Account, _ action: String, only: Set<String>? = nil,
        onRow: @escaping ([String: String]) throws -> Void
    ) async throws {
        let url = try Self.apiUrl(account.baseUrl, account.username, account.password, action, [:])
        let rows = RowStream(only: only, onRow: onRow)
        do {
            let reply = try await open(url) { try rows.feed($0) }
            if !reply.ok { throw XtreamError("HTTP \(reply.status) for \(action)") }
            try rows.finish()
        } catch is RowStream.Unreadable {
            throw XtreamError("Unreadable reply for \(action)")
        }
    }

    // MARK: - Details

    /// What is on now and next. One small request per channel; nothing is stored.
    public func shortEpg(_ account: Account, _ streamId: Int, limit: Int = XtreamApi.shortEpg) async throws -> [Epg] {
        Self.parseEpg(try await getJson(account, "get_short_epg", ["stream_id": String(streamId), "limit": String(limit)]))
    }

    /// Everything the panel knows for one channel: past programmes (for catch-up) and what is coming.
    public func epgTable(_ account: Account, _ streamId: Int) async throws -> [Epg] {
        Self.parseEpg(try await getJson(account, "get_simple_data_table", ["stream_id": String(streamId)]))
            .sorted { $0.start < $1.start }
    }

    static func parseEpg(_ root: JSON?) -> [Epg] {
        guard let rows = root?["epg_listings"]?.items else { return [] }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        func seconds(_ text: String) -> Int64? {
            format.date(from: text).map { Int64($0.timeIntervalSince1970) }
        }
        return rows.compactMap { o in
            guard case .object = o else { return nil }
            guard let start = Int64(o.str("start_timestamp")) ?? seconds(o.str("start")) else { return nil }
            let end = Int64(o.str("stop_timestamp")) ?? seconds(o.str("end")) ?? start
            return Epg(
                title: decodeText(o.str("title")), description: decodeText(o.str("description")),
                start: start, end: end, startRaw: o.str("start"), archived: o.str("has_archive") == "1"
            )
        }
    }

    public func movieDetail(_ account: Account, _ vodId: Int) async throws -> MovieDetail {
        let root = try await getJson(account, "get_vod_info", ["vod_id": String(vodId)])
        var d = MovieDetail()
        guard let info = root?.obj("info") else { return d }
        func first(_ a: String, _ b: String) -> String {
            let v = info.str(a)
            return v.isEmpty ? info.str(b) : v
        }
        d.plot = first("plot", "description")
        d.genre = info.str("genre")
        d.cast = first("cast", "actors")
        d.director = info.str("director")
        d.duration = info.str("duration")
        d.releaseDate = first("releasedate", "release_date")
        d.rating = info.str("rating")
        d.image = first("movie_image", "cover_big")
        return d
    }

    public func seriesDetail(_ account: Account, _ seriesId: Int) async throws -> SeriesDetail {
        var d = SeriesDetail()
        guard let root = try await getJson(account, "get_series_info", ["series_id": String(seriesId)]),
              case .object = root else { return d }
        var seasons: [Int: [Episode]] = [:]
        // "episodes" is {"<season>": [..]} on most panels and [[..], [..]] on some.
        var groups: [(Int?, JSON)] = []
        if let eps = root["episodes"] {
            if let fields = eps.fields {
                for (key, value) in fields { groups.append((Int(key), value)) }
            } else if let items = eps.items {
                for value in items { groups.append((nil, value)) }
            }
        }
        for (key, list) in groups {
            for e in list.items ?? [] {
                guard case .object = e else { continue }
                let id = e.str("id")
                if id.isEmpty { continue }
                let season = Int(e.str("season")) ?? key ?? 0
                let info = e.obj("info")
                let ext = e.str("container_extension")
                seasons[season, default: []].append(Episode(
                    id: id,
                    title: e.str("title"),
                    season: season,
                    num: Int(e.str("episode_num")) ?? 0,
                    ext: ext.isEmpty ? "mp4" : ext,
                    plot: info?.str("plot") ?? "",
                    image: info?.str("movie_image") ?? "",
                    duration: info?.str("duration") ?? ""
                ))
            }
        }
        let info = root.obj("info")
        d.plot = info?.str("plot") ?? ""
        d.genre = info?.str("genre") ?? ""
        d.cast = info?.str("cast") ?? ""
        d.cover = info?.str("cover") ?? ""
        d.seasons = seasons.keys.sorted().map { number in
            // A stable sort: episodes a panel numbers alike stay in the order it sent them.
            let list = seasons[number]!.enumerated().sorted { a, b in
                a.element.num != b.element.num ? a.element.num < b.element.num : a.offset < b.offset
            }
            return (number, list.map { $0.element })
        }
        return d
    }

    // MARK: - Transport

    private func getJson(_ account: Account, _ action: String, _ extra: [String: String]) async throws -> JSON? {
        let url = try Self.apiUrl(account.baseUrl, account.username, account.password, action, extra)
        var body = Data()
        let reply = try await open(url) { body.append($0) }
        if !reply.ok { throw XtreamError("HTTP \(reply.status) for \(action)") }
        return JSON.parse(body)
    }

    private func open(_ url: URL, body: @escaping (Data) throws -> Void) async throws -> HTTPReply {
        do {
            return try await http.get(url, userAgent: userAgent, body: body)
        } catch let e as XtreamError {
            throw e
        } catch let e as RowStream.Unreadable {
            throw e
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw XtreamError(Self.reason(for: error))
        }
    }

    /// Why a request did not get through, in words a viewer can act on.
    static func reason(for error: Error) -> String {
        if let e = error as? URLError {
            switch e.code {
            case .timedOut: return "the provider took too long to answer"
            case .cannotFindHost, .dnsLookupFailed: return "the provider's address could not be found"
            case .cannotConnectToHost: return "could not connect to the provider"
            case .notConnectedToInternet, .dataNotAllowed: return "this device is offline"
            case .networkConnectionLost: return "the connection was lost"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                return "the provider's secure connection could not be trusted; try http:// instead of https://"
            default: break
            }
        }
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return "Cannot reach the server (\(text))"
    }

    // MARK: - Addresses

    private static let apiTails = ["player_api.php", "get.php", "xmltv.php", "panel_api.php"]

    /// Adds http:// when missing, strips a pasted player_api.php/get.php tail, ends with "/".
    public static func normalizeBaseUrl(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        let lower = s.lowercased()
        if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") { s = "http://" + s }
        guard let parts = URLComponents(string: s), let scheme = parts.scheme?.lowercased(),
              var host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        if host.contains(":") && !host.hasPrefix("[") { host = "[" + host + "]" }
        var path = parts.percentEncodedPath
        for tail in apiTails where path.hasSuffix(tail) { path.removeLast(tail.count) }
        if !path.hasSuffix("/") { path += "/" }
        var port = ""
        if let p = parts.port, p != (scheme == "https" ? 443 : 80) { port = ":\(p)" }
        return "\(scheme)://\(host)\(port)\(path)"
    }

    // Letters, digits and -._~ are the only characters every panel reads back unchanged.
    private static let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    private static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: plain) ?? s
    }

    static func apiUrl(_ base: String, _ user: String, _ pass: String, _ action: String?, _ extra: [String: String]) throws -> URL {
        var query = "username=\(encode(user))&password=\(encode(pass))"
        if let action { query += "&action=\(encode(action))" }
        for key in extra.keys.sorted() { query += "&\(encode(key))=\(encode(extra[key]!))" }
        guard let url = URL(string: base + "player_api.php?" + query) else {
            throw XtreamError("That server address is not valid")
        }
        return url
    }

    /// Streams are served from server_info, which can differ from the login address.
    static func streamOrigin(_ server: JSON?, _ base: String) -> String {
        var fallback = base
        while fallback.hasSuffix("/") { fallback.removeLast() }
        guard let server else { return fallback }
        var host = server.str("url")
        for prefix in ["http://", "https://"] where host.hasPrefix(prefix) { host.removeFirst(prefix.count) }
        while host.hasSuffix("/") { host.removeLast() }
        if host.isEmpty { return fallback }
        let https = server.str("server_protocol").lowercased() == "https"
        let port = https ? server.str("https_port") : server.str("port")
        if host.contains(":") && !host.hasPrefix("["), let colon = host.firstIndex(of: ":") {
            host = String(host[..<colon])
        }
        return (https ? "https://" : "http://") + host + (port.isEmpty ? "" : ":\(port)")
    }

    private static func spaced(_ url: String) -> String {
        url.replacingOccurrences(of: " ", with: "%20")
    }

    public static func liveUrl(_ a: Account, _ streamId: Int, _ format: String) -> String {
        spaced("\(a.origin)/live/\(a.username)/\(a.password)/\(streamId).\(format == "m3u8" ? "m3u8" : "ts")")
    }

    /// Splits a live channel address around its "ts" or "m3u8"; nil for any other address.
    private static func liveParts(_ url: String) -> (head: Substring, ext: Substring, tail: Substring)? {
        let cut = url.firstIndex { $0 == "?" || $0 == "#" } ?? url.endIndex
        let main = url[..<cut]
        guard let live = main.range(of: "/live/"), let dot = main.lastIndex(of: "."), dot >= live.upperBound else { return nil }
        let ext = main[main.index(after: dot)...]
        guard ext == "ts" || ext == "m3u8" else { return nil }
        return (main[...dot], ext, url[cut...])
    }

    /// "ts" or "m3u8" for a live channel address, nil for anything else.
    public static func liveFormatOf(_ url: String) -> String? {
        liveParts(url).map { String($0.ext) }
    }

    /// The same channel in the other container; any other address comes back unchanged.
    public static func withLiveFormat(_ url: String, _ format: String) -> String {
        guard let p = liveParts(url) else { return url }
        return String(p.head) + (format == "m3u8" ? "m3u8" : "ts") + String(p.tail)
    }

    public static func movieUrl(_ a: Account, _ streamId: Int, _ ext: String) -> String {
        spaced("\(a.origin)/movie/\(a.username)/\(a.password)/\(streamId).\(ext.isEmpty ? "mp4" : ext)")
    }

    public static func episodeUrl(_ a: Account, _ episodeId: String, _ ext: String) -> String {
        spaced("\(a.origin)/series/\(a.username)/\(a.password)/\(episodeId).\(ext.isEmpty ? "mp4" : ext)")
    }

    private static func groups(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }

    /// Replay of a past programme. The panel wants the start in its own time zone, so the text
    /// it sent in the guide is reused when there is one.
    public static func timeshiftUrl(_ a: Account, _ streamId: Int, startRaw: String, startUnix: Int64, minutes: Int) -> String {
        let start: String
        if let g = groups(#"(\d{4}-\d{2}-\d{2})[ T](\d{2}):(\d{2})"#, in: startRaw) {
            start = "\(g[1]):\(g[2])-\(g[3])"
        } else {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy-MM-dd:HH-mm"
            start = format.string(from: Date(timeIntervalSince1970: TimeInterval(startUnix)))
        }
        return spaced("\(a.origin)/timeshift/\(a.username)/\(a.password)/\(max(minutes, 1))/\(start)/\(streamId).ts")
    }

    /// Panels do not agree on how a recording is served. Some send a plain MPEG-TS file, some
    /// only answer under .m3u8, and older ones want the timeshift.php form. The player tries
    /// these in turn when one does not play. Empty when `url` is not a catch-up address.
    public static func catchupWays(_ url: String) -> [CatchupWay] {
        guard let g = groups(#"^(.*)/timeshift/([^/]+)/([^/]+)/(\d+)/([^/]+)/(\d+)\.(?:ts|m3u8)$"#, in: url) else { return [] }
        let (origin, user, pass, minutes, start, id) = (g[1], g[2], g[3], g[4], g[5], g[6])
        let base = "\(origin)/timeshift/\(user)/\(pass)/\(minutes)/\(start)/\(id)"
        return [
            CatchupWay(url: base + ".ts"),
            CatchupWay(url: base + ".m3u8"),
            CatchupWay(url: "\(origin)/streaming/timeshift.php?username=\(user)&password=\(pass)&stream=\(id)&start=\(start)&duration=\(minutes)"),
        ]
    }

    /// EPG titles and descriptions are base64. Falls back to the text as sent.
    public static func decodeText(_ s: String) -> String {
        if s.isEmpty { return "" }
        var packed = s.filter { !$0.isWhitespace }
        while packed.count % 4 != 0 { packed.append("=") }
        guard let data = Data(base64Encoded: packed), let out = String(data: data, encoding: .utf8) else { return s }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
