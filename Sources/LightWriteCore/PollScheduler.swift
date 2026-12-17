import Foundation

/// When to read Pages next, on top of the interval timer: `debounce` seconds after the last key, at least every
/// `maxLatency` seconds while typing goes on, and at once for a Command chord or a Pages state change.
/// Only one read runs at a time; a request made during a read waits for the read after it.
/// Times are plain seconds (system uptime in the app), so it runs in tests without a clock.
public struct PollScheduler {
    public let debounce: TimeInterval
    public let maxLatency: TimeInterval
    public private(set) var running = false
    private var firstKey: TimeInterval?
    private var lastKey: TimeInterval?
    private var immediate = false

    public init(debounce: TimeInterval = 1.5, maxLatency: TimeInterval = 5) {
        self.debounce = debounce
        self.maxLatency = maxLatency
    }

    public mutating func key(at time: TimeInterval, command: Bool) {
        if firstKey == nil { firstKey = time }
        lastKey = time
        if command { immediate = true }
    }

    public mutating func request() { immediate = true }

    /// Seconds from `now` until a read is due (0 means now), or nil when nothing is waiting or a read is running.
    public func delay(now: TimeInterval) -> TimeInterval? {
        guard !running else { return nil }
        if immediate { return 0 }
        guard let firstKey, let lastKey else { return nil }
        return max(0, min(lastKey + debounce, firstKey + maxLatency) - now)
    }

    /// Starts a read unless one is running (then the request is kept for the next). Keys before this point are
    /// covered by this read.
    public mutating func begin() -> Bool {
        if running {
            immediate = true
            return false
        }
        running = true
        immediate = false
        firstKey = nil
        lastKey = nil
        return true
    }

    public mutating func finish() { running = false }
}
