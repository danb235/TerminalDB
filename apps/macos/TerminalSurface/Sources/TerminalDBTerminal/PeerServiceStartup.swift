import Foundation

// macOS can report a login item as enabled while every launch of it is refused,
// for example with a stale launch constraint after a system update. Only an
// answering socket proves that a registration worked.
struct PeerServiceStartup {
    enum Step: Equatable { case running, wait, refresh, failed }
    // Login can defer a newly submitted job well past ten seconds.
    static let grace: TimeInterval = 30
    // A person asking to try again should not sit through the full grace period,
    // but a launch that is already under way still deserves a moment.
    static let retryGrace: TimeInterval = 3
    static let maximumRefreshes = 2

    private var since: TimeInterval
    private var refreshes = 0
    private var retryRequested = false

    init(now: TimeInterval) { since = now }

    mutating func requestRetry() { retryRequested = true }

    mutating func next(reachable: Bool, now: TimeInterval) -> Step {
        if reachable { return .running }
        guard now - since >= (retryRequested ? Self.retryGrace : Self.grace) else { return .wait }
        return refreshes < Self.maximumRefreshes ? .refresh : .failed
    }

    mutating func refreshed(now: TimeInterval) {
        refreshes += 1; since = now; retryRequested = false
    }

    // Limits how often a failing connection may refresh registrations on its
    // own. A person choosing Try Now is never limited.
    struct AutomaticLimit {
        static let cooldown: TimeInterval = 60
        static let maximum = 2
        private var runs = 0
        private var finished = -TimeInterval.infinity

        mutating func admit(now: TimeInterval) -> Bool {
            guard runs < Self.maximum, now - finished >= Self.cooldown else { return false }
            runs += 1
            return true
        }
        mutating func finish(now: TimeInterval, healthy: Bool) {
            finished = now
            if healthy { runs = 0 }
        }
    }

    static let unavailable = "TerminalDB’s background service on this Mac isn’t responding. Choose Try Now to restart it."
    static let failed = "TerminalDB’s background service on this Mac could not start. Turn TerminalDB off and on in System Settings → General → Login Items & Extensions, or restart this Mac, then choose Try Now."
}

enum PeerServiceStartupTests {
    static func run() throws -> Int {
        var checks = 0
        func check(_ condition: Bool) throws {
            guard condition else { throw PeerFailure("A background service startup regression check failed.") }
            checks += 1
        }
        var startup = PeerServiceStartup(now: 100)
        try check(startup.next(reachable: true, now: 100) == .running)
        try check(startup.next(reachable: false, now: 100) == .wait)
        try check(startup.next(reachable: false, now: 129.9) == .wait)
        try check(startup.next(reachable: false, now: 130) == .refresh)
        startup.refreshed(now: 130)
        try check(startup.next(reachable: false, now: 131) == .wait)
        try check(startup.next(reachable: true, now: 131) == .running)
        startup.requestRetry()
        try check(startup.next(reachable: false, now: 132) == .wait)
        try check(startup.next(reachable: false, now: 133) == .refresh)
        startup.refreshed(now: 133)
        // One retry request buys one early refresh, not a loop.
        try check(startup.next(reachable: false, now: 140) == .wait)
        try check(startup.next(reachable: false, now: 163) == .failed)
        try check(startup.next(reachable: true, now: 164) == .running)

        var limit = PeerServiceStartup.AutomaticLimit()
        try check(limit.admit(now: 0))
        limit.finish(now: 10, healthy: false)
        try check(!limit.admit(now: 69))
        try check(limit.admit(now: 70))
        limit.finish(now: 80, healthy: false)
        try check(!limit.admit(now: 10_000))
        limit.finish(now: 10_000, healthy: true)
        try check(!limit.admit(now: 10_001))
        try check(limit.admit(now: 10_060))
        return checks
    }
}
