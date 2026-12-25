import AppKit
import CryptoKit
import SwiftUI
import TempoCore

/// Finds newer builds of the Mac app and, where one has been published as a release, puts
/// it in this one's place.
///
/// There is no developer account behind this app, so there is no signature to say who made
/// a download. What stands in for it: the release is read from GitHub over https, the file
/// is fetched from github.com alone, it has to match the checksum GitHub gives for it, hold
/// this app under the build number the release names, and be intact.
///
/// A file this app downloads itself is not marked as coming from the internet, so the new
/// version opens without the question macOS asks about one fetched with a browser.
@MainActor
final class Updater: ObservableObject {
    enum Phase: Equatable {
        case idle
        case checking
        /// Asked, and there is nothing newer.
        case newest
        /// A build made on someone's own Mac has no number to compare.
        case handBuilt
        case offer(Updates.Offer)
        case downloading(Updates.Release)
        case installing
        case failed(String, page: String)
    }

    static let shared = Updater()

    @Published private(set) var phase = Phase.idle
    /// Whether the sheet is up.
    @Published var showing = false
    @Published private(set) var progress: Progress?

    /// The number CI gave this build, which is the number of the run that made it.
    let build: Int?

    private static let repository = "https://api.github.com/repos/Panagiotis1226/Tempo-iOS"
    private static let releases = "https://github.com/Panagiotis1226/Tempo-iOS/releases"

    private var download: URLSessionDownloadTask?
    private var checkedAtLaunch = false

    private init() {
        build = (Bundle.main.object(forInfoDictionaryKey: "TempoBuild") as? String).flatMap { Int($0) }
    }

    var busy: Bool {
        switch phase {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    /// Where the questions go. The UI tests point a debug build at a folder of their own
    /// with "-updateFeed"; a build for people asks GitHub and nothing else.
    private static var feed: String {
        #if DEBUG
        if let other = testFeed { return other }
        #endif
        return repository
    }

    #if DEBUG
    private static var testFeed: String? {
        UserDefaults.standard.string(forKey: "updateFeed").flatMap { $0.isEmpty ? nil : $0 }
    }
    #endif

    // MARK: - Looking

    func checkAtLaunch() async {
        guard !checkedAtLaunch else { return }
        checkedAtLaunch = true
        await check(asked: false)
    }

    /// - Parameter asked: a person pressed the button, so they are told the outcome
    ///   whatever it is. The check at launch speaks up only when there is something newer.
    func check(asked: Bool) async {
        guard !busy else {
            if asked { showing = true }
            return
        }
        guard let build else {
            if asked {
                phase = .handBuilt
                showing = true
            }
            return
        }
        if asked {
            phase = .checking
            showing = true
        }
        let feed = Self.feed
        async let latest = Self.ask("\(feed)/releases/latest")
        async let runs = Self.ask("\(feed)/actions/workflows/ci.yml/runs?branch=main&status=success&event=push&per_page=1")
        let (release, run) = await (latest, runs)
        // Downloading may have begun from an offer made before this one came back.
        if phase != .checking && busy { return }

        // 404 is GitHub saying there has never been a release. Any other failure leaves
        // that unknown, and then the builds in between are not pressed on anyone.
        let released = release?.status != 404
        let found = release.flatMap { $0.status == 200 ? Updates.release(from: $0.body) : nil }
        let newest = run.flatMap { $0.status == 200 ? Updates.build(from: $0.body) : nil }
        let offer = Updates.offer(current: build, release: found, released: released, build: newest, asked: asked)
        if offer != .none {
            phase = .offer(offer)
            showing = true
        } else if !asked {
            phase = .idle
        } else if release?.status == 200 || release?.status == 404 || run?.status == 200 {
            phase = .newest
        } else {
            phase = .failed("GitHub did not answer. Check the connection and try again in a while.", page: Self.releases)
        }
    }

    nonisolated private static func ask(_ address: String) async -> (status: Int, body: Data)? {
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Tempo", forHTTPHeaderField: "User-Agent")
        guard let (body, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        return (http.statusCode, body)
    }

    // MARK: - What the sheet's buttons do

    func close() {
        showing = false
        if !busy { phase = .idle }
    }

    func open(_ page: String) {
        if let url = URL(string: page.isEmpty ? Self.releases : page), Self.trusted(url) {
            NSWorkspace.shared.open(url)
        }
        close()
    }

    func cancel() {
        download?.cancel()
        download = nil
        progress = nil
        phase = .idle
        showing = false
    }

    func install(_ release: Updates.Release) {
        guard !busy else { return }
        let app = Bundle.main.bundleURL
        let files = FileManager.default
        // An app opened straight from a download is run by macOS from a copy it cannot
        // change, and an app in a folder that is not ours to write cannot be replaced.
        guard !app.path.contains("/AppTranslocation/"), files.isWritableFile(atPath: app.path),
              files.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            phase = .failed("Tempo cannot replace itself where it is now. Move it to the Applications folder, open it from there and update again, or download the new version from its page.", page: release.page)
            return
        }
        // A folder on the same disk as the app, so that the last step is a rename.
        guard let from = URL(string: release.download), Self.trusted(from),
              let work = try? files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true) else {
            phase = .failed("The new version could not be fetched from where the release says it is.", page: release.page)
            return
        }
        var request = URLRequest(url: from)
        request.setValue("Tempo", forHTTPHeaderField: "User-Agent")
        let zip = work.appendingPathComponent("update.zip")
        let task = URLSession.shared.downloadTask(with: request) { [weak self] file, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let cancelled = (error as? URLError)?.code == .cancelled
            let problem: String?
            if let file, status == 200 {
                // The file is gone when this returns, so it is moved before anything else.
                do {
                    try FileManager.default.moveItem(at: file, to: zip)
                    problem = nil
                } catch {
                    problem = error.localizedDescription
                }
            } else {
                problem = error?.localizedDescription ?? "GitHub answered with \(status)."
            }
            Task { @MainActor in
                self?.downloaded(release, zip: zip, work: work, problem: problem, cancelled: cancelled)
            }
        }
        download = task
        progress = task.progress
        phase = .downloading(release)
        task.resume()
    }

    // MARK: - Installing

    private func downloaded(_ release: Updates.Release, zip: URL, work: URL, problem: String?, cancelled: Bool) {
        download = nil
        progress = nil
        if cancelled {
            try? FileManager.default.removeItem(at: work)
            return
        }
        if let problem {
            fail("The download stopped. \(problem)", release, clearing: work)
            return
        }
        phase = .installing
        let app = Bundle.main.bundleURL
        let identifier = Bundle.main.bundleIdentifier ?? ""
        Task {
            do {
                let fresh = try await Task.detached(priority: .userInitiated) {
                    try Self.unpack(zip, in: work, as: release, identifier: identifier)
                }.value
                try Self.swap(app, for: fresh, keepingOldIn: work)
            } catch {
                fail((error as? Problem)?.text ?? error.localizedDescription, release, clearing: work)
                return
            }
            do {
                try Self.openAgain(app, clearing: work)
            } catch {
                phase = .failed("The new version is in place. Quit Tempo and open it again to use it.", page: release.page)
                return
            }
            // An app does not quit while one of its windows has a sheet up, so this one
            // goes first and is given the time to be gone.
            showing = false
            try? await Task.sleep(nanoseconds: 800_000_000)
            NSApp.terminate(nil)
            // Still here, so something else is holding the app open: another sheet, most
            // likely. The new version opens only once this one has ended, and end it must.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            exit(0)
        }
    }

    private func fail(_ text: String, _ release: Updates.Release, clearing work: URL) {
        try? FileManager.default.removeItem(at: work)
        phase = .failed(text, page: release.page)
        showing = true
    }

    private struct Problem: Error {
        let text: String
    }

    /// Checks the download and unpacks it. Returns where the new app is.
    nonisolated private static func unpack(_ zip: URL, in work: URL, as release: Updates.Release, identifier: String) throws -> URL {
        let files = FileManager.default
        let size = (try? files.attributesOfItem(atPath: zip.path)[.size] as? NSNumber)?.intValue ?? 0
        if release.size > 0, size != release.size {
            throw Problem(text: "The download did not arrive whole. Try again.")
        }
        if let expected = release.sha256, try sha256(of: zip) != expected {
            throw Problem(text: "The download is not the file GitHub has. Try again.")
        }
        let folder = work.appendingPathComponent("new", isDirectory: true)
        guard run("/usr/bin/ditto", "-x", "-k", zip.path, folder.path) else {
            throw Problem(text: "The download could not be unpacked.")
        }
        let found = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "app" }
        guard let fresh = found,
              let info = NSDictionary(contentsOf: fresh.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == identifier,
              Int(info["TempoBuild"] as? String ?? "") == release.build else {
            throw Problem(text: "The download is not the version the release says it is.")
        }
        guard run("/usr/bin/codesign", "--verify", "--deep", "--strict", fresh.path) else {
            throw Problem(text: "The download is damaged.")
        }
        return fresh
    }

    nonisolated private static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func run(_ tool: String, _ arguments: String...) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// The app that is running moves aside and the new one takes its name. A running app
    /// keeps working from wherever its files have gone, for the moment it still has to.
    nonisolated private static func swap(_ app: URL, for fresh: URL, keepingOldIn work: URL) throws {
        let files = FileManager.default
        let old = work.appendingPathComponent("old.app")
        try files.moveItem(at: app, to: old)
        do {
            try files.moveItem(at: fresh, to: app)
        } catch {
            try? files.moveItem(at: old, to: app)
            throw error
        }
    }

    /// Leaves something behind that waits for this app to be gone, clears up and opens the
    /// new one. An app cannot open its replacement while it is itself still the one open.
    private static func openAgain(_ app: URL, clearing work: URL) throws {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The paths are handed over as arguments and never become part of the script.
        waiter.arguments = [
            "-c", #"while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done; /bin/rm -rf "$3"; /usr/bin/open "$2""#,
            "sh", "\(ProcessInfo.processInfo.processIdentifier)", app.path, work.path,
        ]
        waiter.standardOutput = FileHandle.nullDevice
        waiter.standardError = FileHandle.nullDevice
        try waiter.run()
    }

    private static func trusted(_ url: URL) -> Bool {
        #if DEBUG
        if testFeed != nil { return true }
        #endif
        return url.scheme == "https" && url.host == "github.com"
    }
}
