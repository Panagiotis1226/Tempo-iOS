import Foundation

/// Notices a channel that has stopped sending.
///
/// It is shown, twice a second, how much has been received and where the playback clock
/// stands. Nothing arriving is not enough to call a channel lost: an HLS channel is fetched a
/// piece at a time, and between pieces nothing is received for as long as a piece lasts
/// while the picture carries on. A lost channel is one where nothing arrives and nothing
/// plays either.
public struct QuietWatch {
    private let limit: TimeInterval
    private var bytes: Int64 = -1
    private var position: Int64 = -1
    private var since = Date()

    public init(limit: TimeInterval = 15) {
        self.limit = limit
    }

    /// Start counting afresh: a stream was opened, or playback was paused, when standing
    /// still is what was asked for.
    public mutating func reset(now: Date = Date()) {
        bytes = -1
        position = -1
        since = now
    }

    /// True when nothing has arrived and the clock has not moved for longer than the limit.
    public mutating func check(bytes: Int64, positionMs: Int64, now: Date = Date()) -> Bool {
        if bytes != self.bytes || positionMs != position {
            self.bytes = bytes
            position = positionMs
            since = now
            return false
        }
        return now.timeIntervalSince(since) > limit
    }
}
