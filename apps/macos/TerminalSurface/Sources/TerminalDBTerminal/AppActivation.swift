import AppKit

// The one place the app comes forward. Every activation and every window
// that is brought to the front goes through here.
//
// A QA instance started with TERMINALDB_QA_BACKGROUND=1 never activates
// itself and never puts a window above another app's: its windows are ordered
// in at the back, below the normal window level, where a screen capture by
// window id and Accessibility still reach them. The self-test runs show
// nothing at all. Outside QA the variable is ignored, so the installed app
// always comes forward when asked.
@objc(TDBActivation)
public final class TDBActivation: NSObject {
    enum Mode: Equatable { case normal, background, headless }

    static let headlessFlags = ["--self-test", "--peer-self-test"]

    /// QA is decided exactly as the preferences domain is: a QA flag or the
    /// fixture variable. The background variable counts only on top of that.
    static func mode(arguments: [String], environment: [String: String]) -> Mode {
        if arguments.contains(where: headlessFlags.contains) { return .headless }
        guard TDBSharedPreferences.isTesting(arguments: arguments, environment: environment) else { return .normal }
        return environment["TERMINALDB_QA_BACKGROUND"] == "1" ? .background : .normal
    }

    static let current: Mode = mode(arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment)
    // Tests replace these to see what would have happened on screen.
    static var modeForTesting: Mode?
    static var activateForTesting: (() -> Void)?
    private static var active: Mode { modeForTesting ?? current }

    /// True when this run must stay behind every other app.
    @objc public static var staysInBackground: Bool { active != .normal }
    /// True when this run must not put anything on screen.
    @objc public static var isHeadless: Bool { active == .headless }

    /// Brings the app forward. Does nothing in a background or headless run.
    @objc public static func activate() {
        guard active == .normal else { return }
        if let activateForTesting { activateForTesting(); return }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Shows a window and makes it the key window. A background run orders it
    /// in at the back without activating. A headless run shows nothing.
    @objc(present:) public static func present(_ window: NSWindow?) {
        guard let window else { return }
        switch active {
        case .normal: window.makeKeyAndOrderFront(nil)
        case .headless: return
        case .background:
            demote(window)
            if !window.isVisible { window.orderBack(nil) }
            // Key within the app only: nothing comes forward for it.
            if window.canBecomeKey { window.makeKey() }
        }
    }

    /// Shows a window and brings the app forward with it.
    @objc(presentAndActivate:) public static func presentAndActivate(_ window: NSWindow?) {
        present(window); activate()
    }

    static let backgroundLevel = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)

    private static func demote(_ window: NSWindow) {
        if window.level != backgroundLevel { window.level = backgroundLevel }
    }

    private static var observers: [NSObjectProtocol] = []

    /// Call once before the app runs. In a background run this also keeps
    /// windows the app did not present through `present` (alerts, standard
    /// panels, popovers) below every other app's windows. A headless run
    /// refuses activation outright.
    @objc public static func install() {
        switch current {
        case .normal: return
        case .headless:
            NSApplication.shared.setActivationPolicy(.prohibited)
            // Remember any window that reaches the screen, even briefly, so
            // the run can fail for it.
            guard observers.isEmpty else { return }
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didChangeOcclusionStateNotification, NSWindow.didExposeNotification, NSWindow.willBeginSheetNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
                    guard let window = note.object as? NSWindow, window.isVisible || window.occlusionState.contains(.visible) else { return }
                    shown.append(window.title.isEmpty ? String(describing: type(of: window)) : window.title)
                })
            }
        case .background:
            guard observers.isEmpty else { return }
            let center = NotificationCenter.default
            let sweep: (Notification) -> Void = { _ in for window in NSApp.windows where window.isVisible { demote(window) } }
            for name in [NSApplication.didUpdateNotification, NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didExposeNotification] {
                observers.append(center.addObserver(forName: name, object: nil, queue: .main, using: sweep))
            }
        }
    }

    private static var shown: [String] = []

    /// Windows on screen right now, plus any a headless run was seen to show
    /// along the way. The self-test runs must report none.
    @objc public static var visibleWindowCount: Int { (NSApp?.windows.filter(\.isVisible).count ?? 0) + shown.count }
    @objc public static var shownWindowNames: String { shown.joined(separator: ", ") }

    @objc public static func runSelfTests() -> Bool {
        var failures: [String] = []
        func check(_ condition: Bool, _ detail: String) { if !condition { failures.append(detail) } }
        let flag = ["TERMINALDB_QA_BACKGROUND": "1"], fixture = ["TERMINALDB_PEER_QA": "1"]
        // The rule.
        check(mode(arguments: ["TerminalDB"], environment: fixture.merging(flag) { $1 }) == .background, "QA with the flag stays in the background")
        check(mode(arguments: ["TerminalDB"], environment: fixture) == .normal, "QA without the flag activates")
        check(mode(arguments: ["TerminalDB"], environment: flag) == .normal, "production with the flag activates")
        check(mode(arguments: ["TerminalDB"], environment: [:]) == .normal, "production activates")
        check(mode(arguments: ["TerminalDB"], environment: fixture.merging(["TERMINALDB_QA_BACKGROUND": "0"]) { $1 }) == .normal
              && mode(arguments: ["TerminalDB"], environment: fixture.merging(["TERMINALDB_QA_BACKGROUND": "true"]) { $1 }) == .normal, "only the value 1 turns the background mode on")
        for qa in ["--terminal-qa", "--visual-qa", "--background-tab-qa"] {
            check(mode(arguments: ["TerminalDB", qa], environment: flag) == .background && mode(arguments: ["TerminalDB", qa], environment: [:]) == .normal, "a QA flag with the variable stays in the background: " + qa)
        }
        for headless in headlessFlags {
            check(mode(arguments: ["TerminalDB", headless], environment: [:]) == .headless && mode(arguments: ["TerminalDB", headless], environment: flag) == .headless, "a self-test run is headless: " + headless)
        }
        check(current == .headless && isHeadless && staysInBackground, "this run is headless")

        // What each mode does with an activation and with a window.
        var activations = 0
        activateForTesting = { activations += 1 }
        defer { activateForTesting = nil; modeForTesting = nil }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        for (mode, expected) in [(Mode.background, 0), (.headless, 0), (.normal, 1)] {
            modeForTesting = mode; activations = 0
            activate()
            check(activations == expected, "activation in \(mode) mode: \(activations)")
        }
        // Presenting is exercised only where nothing reaches the screen.
        modeForTesting = .headless; activations = 0
        presentAndActivate(window)
        check(!window.isVisible && activations == 0 && window.level == .normal, "a headless run shows and activates nothing")
        check(backgroundLevel.rawValue < NSWindow.Level.normal.rawValue, "background windows sit below every normal window")
        modeForTesting = nil
        present(window); activate()
        check(!window.isVisible && visibleWindowCount == 0, "this run has put nothing on screen")
        window.close()
        for failure in failures { FileHandle.standardError.write(Data(("FAIL app activation: " + failure + "\n").utf8)) }
        if failures.isEmpty { print("App activation checks passed") }
        return failures.isEmpty
    }
}
