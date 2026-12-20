import Foundation
import VLCKit

/// VLC's own account of what it is doing, written to a file in the app's temporary folder.
///
/// It is off unless the app is started with "-vlcLog YES", as the UI tests do: the log is
/// long, it is only of use to someone working out why a stream misbehaves, and it holds
/// stream addresses, which carry the viewer's sign-in.
final class VLCLog: NSObject, VLCLogging {
    var level = VLCLogLevel(rawValue: 3) ?? VLCLogLevel(rawValue: 0)!      // 3 is everything

    private let file: FileHandle
    private let queue = DispatchQueue(label: "app.tempo.player.vlclog")
    private let clock: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "HH:mm:ss.SSS"
        return format
    }()

    private static var current: VLCLog?

    /// Call once, before the first player is made.
    static func startIfAsked() {
        guard current == nil, UserDefaults.standard.bool(forKey: "vlcLog") else { return }
        let name = "vlc-\(Int(Date().timeIntervalSince1970)).log"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let file = try? FileHandle(forWritingTo: url) else { return }
        let log = VLCLog(file: file)
        current = log
        VLCLibrary.shared().loggers = [log]
    }

    private init(file: FileHandle) {
        self.file = file
    }

    // VLC calls this from its own threads.
    func handleMessage(_ message: String, logLevel level: VLCLogLevel, context: VLCLogContext?) {
        let now = Date()
        let module = context?.module ?? ""
        queue.async {
            let line = "\(self.clock.string(from: now)) \(level.rawValue) \(module): \(message)\n"
            self.file.write(Data(line.utf8))
        }
    }
}
