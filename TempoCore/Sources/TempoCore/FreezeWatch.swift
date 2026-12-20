import Foundation

/// Notices a picture that has stopped while the sound carries on.
///
/// It is shown the playback clock and the number of pictures drawn so far, every couple of
/// seconds while something is playing. A freeze is the clock moving on, several checks in a
/// row, with no new picture, on a stream that either was moving before or has never shown a
/// picture at all. A radio channel with a still image does neither, so it is left alone.
public struct FreezeWatch {
    /// Pictures in one interval that make it a moving picture, not a slide show.
    private static let moving: Int64 = 10

    private let checksNeeded: Int
    private var lastPosition: Int64 = -1
    private var lastFrames: Int64 = -1
    private var wasMoving = false
    private var stuck = 0

    public init(checksNeeded: Int = 3) {
        self.checksNeeded = checksNeeded
    }

    /// Forget everything: playback was paused, stopped, or started again.
    public mutating func reset() {
        lastPosition = -1
        lastFrames = -1
        wasMoving = false
        stuck = 0
    }

    /// True once, when the picture has been still for `checksNeeded` checks while the clock ran.
    public mutating func check(positionMs: Int64, frames: Int64) -> Bool {
        // A lower count is a new decoder starting from zero.
        let known = lastPosition >= 0 && frames >= lastFrames
        let ran = known && positionMs - lastPosition >= 1000
        let drawn = known ? frames - lastFrames : 0
        if drawn >= Self.moving { wasMoving = true }
        stuck = (ran && drawn == 0 && (wasMoving || frames == 0)) ? stuck + 1 : 0
        lastPosition = positionMs
        lastFrames = frames
        if stuck < checksNeeded { return false }
        stuck = 0
        return true
    }
}
