import ImageIO
import SwiftUI
import UIKit

/// Channel logos and posters: fetched once, scaled down to the size they are shown at, and
/// kept in the caches folder. Providers send posters of several megapixels; holding a grid
/// of those at full size is what makes a list stutter or the app run out of memory.
final class ImageStore: @unchecked Sendable {
    private let folder: URL
    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession
    private let lock = NSLock()
    private var missing: [String: Date] = [:]

    init(folder: URL) {
        self.folder = folder
        memory.totalCostLimit = 48 * 1024 * 1024
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: config)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func file(_ key: String) -> URL {
        // A stable name that is safe as a file name, whatever the address looks like.
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return folder.appendingPathComponent(String(hash, radix: 16) + "-" + String(key.utf8.count, radix: 16))
    }

    func cached(_ address: String, side: Int) -> UIImage? {
        memory.object(forKey: "\(side)|\(address)" as NSString)
    }

    /// - Parameter side: the longest edge wanted, in pixels
    func image(_ address: String, side: Int) async -> UIImage? {
        let key = "\(side)|\(address)"
        if let hit = memory.object(forKey: key as NSString) { return hit }
        // An address that just failed is left alone for a while, so a list of broken logos
        // does not ask for each of them again on every scroll.
        if let failed = lock.withLock({ missing[address] }), Date().timeIntervalSince(failed) < 10 * 60 { return nil }
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        let path = file(key)
        if let image = Self.decode(path, side: side) {
            remember(image, key)
            return image
        }
        do {
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
                  let image = Self.scaled(data, side: side) else {
                lock.withLock { missing[address] = Date() }
                return nil
            }
            if let small = image.jpegOrPng() { try? small.write(to: path, options: .atomic) }
            remember(image, key)
            return image
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                lock.withLock { missing[address] = Date() }
            }
            return nil
        }
    }

    private func remember(_ image: UIImage, _ key: String) {
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        memory.setObject(image, forKey: key as NSString, cost: cost)
    }

    private static func decode(_ path: URL, side: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(path as CFURL, nil) else { return nil }
        return thumbnail(source, side: side)
    }

    private static func scaled(_ data: Data, side: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(source, side: side)
    }

    private static func thumbnail(_ source: CGImageSource, side: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    func sizeOnDisk() -> Int64 {
        let keys: [URLResourceKey] = [.fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: Set(keys)).fileSize) ?? 0) }
    }

    func clear() {
        memory.removeAllObjects()
        lock.withLock { missing.removeAll() }
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
}

private extension UIImage {
    /// Logos keep their transparency; posters are stored smaller as JPEG.
    func jpegOrPng() -> Data? {
        guard let alpha = cgImage?.alphaInfo else { return nil }
        let opaque = alpha == .none || alpha == .noneSkipFirst || alpha == .noneSkipLast
        return opaque ? jpegData(compressionQuality: 0.85) : pngData()
    }
}

/// A picture from the provider, with something to show while it loads or when there is none.
struct RemoteImage<Placeholder: View>: View {
    @EnvironmentObject private var app: AppModel
    let address: String
    /// Longest edge in points; the stored copy is made for this size.
    let side: CGFloat
    var fill = true
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var image: UIImage?

    private var pixels: Int { Int(side * min(UIScreen.main.scale, 3)) }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                placeholder()
            }
        }
        .task(id: address) {
            if address.isEmpty {
                image = nil
                return
            }
            if let hit = app.images.cached(address, side: pixels) {
                image = hit
                return
            }
            image = nil
            image = await app.images.image(address, side: pixels)
        }
    }
}
