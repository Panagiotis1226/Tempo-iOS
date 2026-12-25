import Foundation

/// Whether there is a newer build of the app than the one running, worked out from what
/// GitHub says about the repository: its latest release, and the last run of CI that
/// passed on the main branch. The app does the asking, the downloading and the replacing;
/// what the answers mean is decided here.
///
/// Builds are told apart by one number, the number of the CI run that made them. A release
/// says which build it holds in the name of its file, `Tempo-mac-<build>.zip`, so that the
/// file CI made can be published as it is under any tag.
public enum Updates {
    /// A published release that holds the Mac app.
    public struct Release: Equatable, Sendable {
        public let build: Int
        public let title: String
        public let notes: String
        /// The release's page, for when the app cannot install it by itself.
        public let page: String
        public let download: String
        public let size: Int
        /// SHA-256 of the download in lowercase hex, when GitHub states one.
        public let sha256: String?

        public init(build: Int, title: String, notes: String, page: String, download: String, size: Int, sha256: String?) {
            self.build = build
            self.title = title
            self.notes = notes
            self.page = page
            self.download = download
            self.size = size
            self.sha256 = sha256
        }
    }

    /// A build that passed CI and can be fetched from the run's page by hand.
    public struct Build: Equatable, Sendable {
        public let number: Int
        public let page: String

        public init(number: Int, page: String) {
            self.number = number
            self.page = page
        }
    }

    public enum Offer: Equatable, Sendable {
        case none
        /// A release the app can download and put in its own place.
        case install(Release)
        /// A newer build that only a person signed in to GitHub can download.
        case fetch(Build)
    }

    public static func assetName(build: Int) -> String {
        "Tempo-mac-\(build).zip"
    }

    /// The build a release file holds, going by its name; nil for any other file.
    public static func build(inAsset name: String) -> Int? {
        let prefix = "Tempo-mac-", suffix = ".zip"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix), name.count > prefix.count + suffix.count else { return nil }
        let digits = name.dropFirst(prefix.count).dropLast(suffix.count)
        guard digits.count <= 9, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(digits), n > 0 else { return nil }
        return n
    }

    /// Reads GitHub's answer about the latest release. Nil when it holds no Mac app, which
    /// is the case for a release made for the phone alone. Of several Mac files, the newest.
    public static func release(from data: Data) -> Release? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let assets = root["assets"] as? [[String: Any]] else { return nil }
        var best: Release?
        for asset in assets {
            guard let name = asset["name"] as? String, let build = build(inAsset: name),
                  let download = asset["browser_download_url"] as? String, !download.isEmpty else { continue }
            if let found = best, found.build >= build { continue }
            let tag = root["tag_name"] as? String ?? ""
            let title = (root["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tag
            best = Release(
                build: build, title: title,
                notes: (root["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                page: root["html_url"] as? String ?? "", download: download,
                size: (asset["size"] as? NSNumber)?.intValue ?? 0, sha256: sha256(asset["digest"] as? String)
            )
        }
        return best
    }

    /// Reads GitHub's list of CI runs, asked for the newest that passed.
    public static func build(from data: Data) -> Build? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let runs = root["workflow_runs"] as? [[String: Any]] else { return nil }
        var best: Build?
        for run in runs {
            guard let number = (run["run_number"] as? NSNumber)?.intValue, number > 0,
                  let page = run["html_url"] as? String, !page.isEmpty else { continue }
            if let found = best, found.number >= number { continue }
            best = Build(number: number, page: page)
        }
        return best
    }

    /// What to offer someone running build `current`.
    ///
    /// A newer release always wins: it is the one the app can install. A newer build from
    /// CI is offered unasked only while nothing has ever been released; once there are
    /// releases, the builds in between are test builds, and they are mentioned only to
    /// someone who asked.
    ///
    /// - Parameters:
    ///   - released: whether the repository has a release at all, with or without a Mac app
    ///   - asked: whether a person asked for this check, as opposed to the one at launch
    public static func offer(current: Int, release: Release?, released: Bool, build: Build?, asked: Bool) -> Offer {
        if let release, release.build > current { return .install(release) }
        if let build, build.number > current, asked || !released { return .fetch(build) }
        return .none
    }

    private static func sha256(_ digest: String?) -> String? {
        guard let digest, digest.hasPrefix("sha256:") else { return nil }
        let hex = digest.dropFirst("sha256:".count).lowercased()
        guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        return hex
    }
}
