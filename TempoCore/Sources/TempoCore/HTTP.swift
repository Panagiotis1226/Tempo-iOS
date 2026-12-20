import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPReply: Sendable {
    public let status: Int
    /// The address that answered, after any redirects.
    public let url: URL

    public init(status: Int, url: URL) {
        self.status = status
        self.url = url
    }

    public var ok: Bool { (200..<300).contains(status) }
}

/// How the package talks to a provider. The app uses `URLSessionTransport`; tests put a
/// panel that lives in memory behind the same protocol.
public protocol HTTPTransport: AnyObject, Sendable {
    /// Sends a GET. The body of a 2xx reply is handed to `body` piece by piece as it arrives;
    /// the body of any other reply is dropped. An error thrown by `body` ends the download
    /// and is thrown from here.
    func get(_ url: URL, userAgent: String, body: @escaping (Data) throws -> Void) async throws -> HTTPReply
}

public final class URLSessionTransport: NSObject, HTTPTransport, URLSessionDataDelegate, @unchecked Sendable {
    private final class Job {
        let body: (Data) throws -> Void
        var status = 0
        var url: URL
        var failure: Error?
        var continuation: CheckedContinuation<HTTPReply, Error>?

        init(url: URL, body: @escaping (Data) throws -> Void) {
            self.url = url
            self.body = body
        }
    }

    private var session: URLSession!
    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]

    /// - Parameter idleTimeout: seconds without a single byte before a request is given up
    public init(idleTimeout: TimeInterval = 30) {
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = idleTimeout
        config.timeoutIntervalForResource = 15 * 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }

    public func get(_ url: URL, userAgent: String, body: @escaping (Data) throws -> Void) async throws -> HTTPReply {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        let task = session.dataTask(with: request)
        let job = Job(url: url, body: body)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                job.continuation = continuation
                lock.lock()
                jobs[task.taskIdentifier] = job
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func job(_ task: URLSessionTask, remove: Bool = false) -> Job? {
        lock.lock()
        defer { lock.unlock() }
        return remove ? jobs.removeValue(forKey: task.taskIdentifier) : jobs[task.taskIdentifier]
    }

    public func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let job = job(dataTask) {
            job.status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let url = response.url { job.url = url }
        }
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let job = job(dataTask), job.failure == nil, (200..<300).contains(job.status) else { return }
        do {
            try job.body(data)
        } catch {
            job.failure = error
            dataTask.cancel()
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let job = job(task, remove: true) else { return }
        if let failure = job.failure {
            job.continuation?.resume(throwing: failure)
        } else if let error {
            job.continuation?.resume(throwing: error)
        } else {
            job.continuation?.resume(returning: HTTPReply(status: job.status, url: job.url))
        }
        job.continuation = nil
    }
}
