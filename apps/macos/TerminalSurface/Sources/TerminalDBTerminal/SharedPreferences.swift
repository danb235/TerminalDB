import Foundation

// Where this module keeps user preferences. The installed app and its session
// host share one domain. A QA, fixture or self-test run gets a domain of its
// own, so it can never write into the installed app's preferences. The app
// hands over its own preferences object at launch. The rule below matches the
// app's, and covers code that runs before that or outside the app.
@objc(TDBSharedPreferences)
public final class TDBSharedPreferences: NSObject {
    static let productionDomain = "com.terminaldb.app"
    static let testingFlags = ["--self-test", "--peer-self-test", "--terminal-qa", "--visual-qa", "--background-tab-qa"]

    private static let lock = NSLock()
    private static var injected: UserDefaults?
    private static var resolved: UserDefaults?

    /// The app's own preferences object, already chosen for production or QA.
    @objc(use:) public static func use(_ defaults: UserDefaults?) {
        guard let defaults else { return }
        lock.lock(); injected = defaults; lock.unlock()
    }

    /// The domain a process with these arguments and environment must use.
    /// Anything that is not the installed app counts as a test run.
    static func domain(arguments: [String], environment: [String: String], bundleIdentifier: String?, processIdentifier: Int32) -> String {
        let testing = isTesting(arguments: arguments, environment: environment) || !(bundleIdentifier ?? "").hasPrefix("com.terminaldb.")
        return testing ? qaDirectory(processIdentifier: processIdentifier) + "/com.terminaldb.qa" : productionDomain
    }

    // A QA or self-test run keeps its preferences in a file of its own under
    // the temporary directory, named by an absolute path, so nothing is ever
    // written under the home folder's Preferences. The folder is removed
    // when the run ends.
    static let qaDirectoryPrefix = "terminaldb-qa-preferences-"
    static func qaDirectory(processIdentifier: Int32, temporary: String = NSTemporaryDirectory()) -> String {
        (temporary as NSString).appendingPathComponent(qaDirectoryPrefix + String(processIdentifier))
    }

    /// Preferences for one test, in a folder of their own under the
    /// temporary directory. Call `remove` when the test is over.
    static func throwaway(_ label: String) -> (defaults: UserDefaults, name: String, remove: () -> Void)? {
        let folder = (NSTemporaryDirectory() as NSString).appendingPathComponent("terminaldb-test-preferences-" + UUID().uuidString)
        guard (try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        let name = (folder as NSString).appendingPathComponent(label)
        guard let defaults = UserDefaults(suiteName: name) else { try? FileManager.default.removeItem(atPath: folder); return nil }
        return (defaults, name, { defaults.synchronize(); try? FileManager.default.removeItem(atPath: folder) })
    }

    // What earlier QA and test runs left behind: empty files in the home
    // folder's Preferences, and folders of runs that did not end cleanly.
    // Only names of exactly these shapes are removed, and a QA file or
    // folder only when the process that made it is gone.
    static let staleHomePatterns = [
        "^com\\.terminaldb\\.qa\\.([0-9]+)\\.plist$",
        "^TDBAWSSignInRemindersTests\\.[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\\.plist$",
        "^TDBSharedPreferencesTests\\.(qa|standard)\\.[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\\.plist$"
    ]

    /// Returns the names it removed. `alive` says whether a process exists.
    @discardableResult
    static func removeStaleFiles(preferences: String, temporary: String, alive: (Int32) -> Bool) -> [String] {
        var removed: [String] = []
        let files = FileManager.default
        func process(_ text: String) -> Int32? { Int32(text).flatMap { $0 > 0 ? $0 : nil } }
        for name in (try? files.contentsOfDirectory(atPath: preferences)) ?? [] {
            for (index, pattern) in staleHomePatterns.enumerated() {
                guard let expression = try? NSRegularExpression(pattern: pattern),
                      let match = expression.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { continue }
                if index == 0 {
                    guard let range = Range(match.range(at: 1), in: name), let pid = process(String(name[range])), !alive(pid) else { continue }
                }
                let path = (preferences as NSString).appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                guard files.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
                      (try? files.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeRegular else { continue }
                if (try? files.removeItem(atPath: path)) != nil { removed.append(name) }
            }
        }
        for name in (try? files.contentsOfDirectory(atPath: temporary)) ?? [] where name.hasPrefix(qaDirectoryPrefix) {
            guard let pid = process(String(name.dropFirst(qaDirectoryPrefix.count))), String(pid) == name.dropFirst(qaDirectoryPrefix.count), !alive(pid) else { continue }
            if (try? files.removeItem(atPath: (temporary as NSString).appendingPathComponent(name))) != nil { removed.append(name) }
        }
        return removed
    }

    private static func processExists(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno != ESRCH }

    /// Called by a QA or self-test run as it starts. The installed app never
    /// calls this, and the app's own preferences file matches no pattern.
    @objc public static func removeStaleTestFiles() {
        let process = ProcessInfo.processInfo
        guard domain(arguments: process.arguments, environment: process.environment, bundleIdentifier: Bundle.main.bundleIdentifier, processIdentifier: process.processIdentifier) != productionDomain else { return }
        removeStaleFiles(preferences: (NSHomeDirectory() as NSString).appendingPathComponent("Library/Preferences"), temporary: NSTemporaryDirectory(), alive: processExists)
    }

    /// The app's own test of a QA run: a QA flag or the fixture variable.
    static func isTesting(arguments: [String], environment: [String: String]) -> Bool {
        environment["TERMINALDB_PEER_QA"] == "1" || arguments.contains(where: testingFlags.contains)
    }

    static var currentDomain: String {
        let process = ProcessInfo.processInfo
        return domain(arguments: process.arguments, environment: process.environment, bundleIdentifier: Bundle.main.bundleIdentifier, processIdentifier: process.processIdentifier)
    }

    @objc public static var defaults: UserDefaults {
        lock.lock(); defer { lock.unlock() }
        if let injected { return injected }
        if let resolved { return resolved }
        let name = currentDomain
        // A suite cannot be opened under the process's own bundle identifier.
        // That process's standard domain is the same one.
        if name == productionDomain {
            let value = name == Bundle.main.bundleIdentifier ? UserDefaults.standard : (UserDefaults(suiteName: name) ?? .standard)
            resolved = value
            return value
        }
        // A QA run: a file under the temporary directory, gone at exit.
        let folder = (name as NSString).deletingLastPathComponent
        try? FileManager.default.removeItem(atPath: folder)
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        atexit_b { try? FileManager.default.removeItem(atPath: folder) }
        let value = UserDefaults(suiteName: name) ?? UserDefaults()
        resolved = value
        return value
    }

    /// Checked with throwaway domains only. Nothing here reads or writes the
    /// installed app's preferences.
    @objc public static func runSelfTests() -> Bool {
        var failures: [String] = []
        func check(_ condition: Bool, _ detail: String) { if !condition { failures.append(detail) } }
        let app = "com.terminaldb.app"
        check(domain(arguments: ["TerminalDB"], environment: [:], bundleIdentifier: app, processIdentifier: 7) == productionDomain, "the installed app uses the shared domain")
        check(domain(arguments: ["TerminalDB"], environment: [:], bundleIdentifier: "com.terminaldb.session-host", processIdentifier: 7) == productionDomain, "the session host shares it")
        for flag in testingFlags {
            check(domain(arguments: ["TerminalDB", flag], environment: [:], bundleIdentifier: app, processIdentifier: 7) == qaDirectory(processIdentifier: 7) + "/com.terminaldb.qa", "a QA run has its own domain: " + flag)
        }
        check(domain(arguments: ["TerminalDB"], environment: ["TERMINALDB_PEER_QA": "1"], bundleIdentifier: app, processIdentifier: 9) == qaDirectory(processIdentifier: 9) + "/com.terminaldb.qa", "a fixture run has its own domain")
        check(domain(arguments: ["TerminalDB"], environment: ["TERMINALDB_PEER_QA": "0"], bundleIdentifier: app, processIdentifier: 9) == productionDomain, "only an enabled fixture flag isolates")
        check(domain(arguments: ["tests"], environment: [:], bundleIdentifier: nil, processIdentifier: 3) != productionDomain
              && domain(arguments: ["tests"], environment: [:], bundleIdentifier: "com.example.runner", processIdentifier: 3) != productionDomain, "a process that is not the app never uses the shared domain")
        // This very process is a test run, so what it resolves is isolated.
        let live = currentDomain
        check(live != productionDomain && live.hasPrefix(NSTemporaryDirectory()) && live.hasSuffix("/com.terminaldb.qa") && (live as NSString).isAbsolutePath, "this run resolves to a QA domain under the temporary directory")
        check(defaults !== UserDefaults.standard, "a QA run does not use the standard domain object")

        // A write made the way a QA run makes it lands in the QA domain and
        // nowhere else. Two throwaway suites stand in for the two domains.
        guard let qaSuite = throwaway("qa"), let standardSuite = throwaway("standard") else { return false }
        defer { qaSuite.remove(); standardSuite.remove() }
        let qa = qaSuite.defaults, standard = standardSuite.defaults, qaName = qaSuite.name, standardName = standardSuite.name
        let key = "TDBAWSExpandedSignIns", remindersKey = TDBAWSSignInReminders.enabledKey
        let store = AWSSignInDisclosureStore.defaults(qa)
        store.setExpanded("fixture-sign-in", true)
        let reminders = TDBAWSSignInReminders()
        reminders.activateForTesting(defaults: qa, clock: { Date(timeIntervalSince1970: 1_800_000_000) }) { _, _ in }
        reminders.enabled = false
        qa.synchronize(); standard.synchronize()
        check(store.isExpanded("fixture-sign-in") && qa.stringArray(forKey: key) == ["fixture-sign-in"] && qa.object(forKey: remindersKey) as? Bool == false, "QA writes land in the QA domain")
        check(standard.persistentDomain(forName: standardName)?[key] == nil && standard.persistentDomain(forName: standardName)?[remindersKey] == nil
              && (qa.persistentDomain(forName: qaName)?.keys.sorted() ?? []) == [key, remindersKey].sorted(), "a QA write does not reach the standard domain")
        // The defaults every caller gets without naming one are the QA ones.
        let marker = "TDBSharedPreferencesProbe"
        let before = defaults.object(forKey: key)
        AWSSignInDisclosureStore.defaults().setExpanded(marker, true)
        check(defaults.stringArray(forKey: key)?.contains(marker) == true && TDBAWSSignInReminders().defaults === defaults, "callers that name no domain get the QA one")
        AWSSignInDisclosureStore.defaults().setExpanded(marker, false)
        if before == nil { defaults.removeObject(forKey: key) }
        // Nothing of a QA or test run lands under the home folder. The
        // check looks only for this run's own names.
        defaults.synchronize(); qa.synchronize()
        let homePreferences = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Preferences")
        let pid = ProcessInfo.processInfo.processIdentifier
        let own = ["com.terminaldb.qa.\(pid).plist", "com.terminaldb.qa.plist", (qaName as NSString).lastPathComponent + ".plist"]
        check(own.allSatisfy { !FileManager.default.fileExists(atPath: (homePreferences as NSString).appendingPathComponent($0)) }, "a QA run writes no preferences file under the home folder")
        check(FileManager.default.fileExists(atPath: qaName + ".plist") && qaName.hasPrefix(NSTemporaryDirectory()), "a test suite keeps its file under the temporary directory")
        let gone = throwaway("gone")
        gone?.defaults.set(true, forKey: "x"); gone?.remove()
        check(gone.map { !FileManager.default.fileExists(atPath: ($0.name as NSString).deletingLastPathComponent) } ?? false, "a test suite removes its files")

        // Clearing what earlier runs left: exact names only, and a QA file
        // only when its process is gone. Exercised in a stand-in folder.
        let scratch = (NSTemporaryDirectory() as NSString).appendingPathComponent("terminaldb-stale-test-" + UUID().uuidString)
        let fakeHome = scratch + "/Preferences", fakeTemp = scratch + "/tmp"
        try? FileManager.default.createDirectory(atPath: fakeHome, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: fakeTemp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let id = "0A1B2C3D-0000-4000-8000-0123456789AB"
        let stale = ["com.terminaldb.qa.4242.plist", "TDBAWSSignInRemindersTests.\(id).plist", "TDBSharedPreferencesTests.qa.\(id).plist", "TDBSharedPreferencesTests.standard.\(id).plist"]
        let kept = ["com.terminaldb.app.plist", "com.terminaldb.qa.777.plist", "com.terminaldb.qa.scrollback.plist", "com.terminaldb.qa.4242.plist.bak", "com.terminaldb.qa..plist",
                    "xcom.terminaldb.qa.4242.plist", "com.terminaldb.session-host.plist", "TDBAWSSignInRemindersTests.plist", "TDBAWSSignInRemindersTests.ffffffff-0000-4000-8000-0123456789ab.plist",
                    "TDBSharedPreferencesTests.other.\(id).plist", "com.example.other.plist"]
        for name in stale + kept { FileManager.default.createFile(atPath: fakeHome + "/" + name, contents: Data("x".utf8)) }
        try? FileManager.default.createDirectory(atPath: fakeHome + "/com.terminaldb.qa.5151.plist", withIntermediateDirectories: true)
        for name in [qaDirectoryPrefix + "4242", qaDirectoryPrefix + "777", qaDirectoryPrefix + "abc", "other-" + qaDirectoryPrefix + "4242"] {
            try? FileManager.default.createDirectory(atPath: fakeTemp + "/" + name, withIntermediateDirectories: true)
        }
        let removed = removeStaleFiles(preferences: fakeHome, temporary: fakeTemp, alive: { $0 == 777 })
        let leftHome = Set((try? FileManager.default.contentsOfDirectory(atPath: fakeHome)) ?? []), leftTemp = Set((try? FileManager.default.contentsOfDirectory(atPath: fakeTemp)) ?? [])
        check(Set(removed) == Set(stale + [qaDirectoryPrefix + "4242"]), "exactly the stale QA and test files are removed: \(removed.sorted())")
        check(leftHome == Set(kept + ["com.terminaldb.qa.5151.plist"]) && leftTemp == [qaDirectoryPrefix + "777", qaDirectoryPrefix + "abc", "other-" + qaDirectoryPrefix + "4242"], "the app's file, a live run's file and every other name are kept")
        for failure in failures { FileHandle.standardError.write(Data(("FAIL shared preferences: " + failure + "\n").utf8)) }
        if failures.isEmpty { print("Shared preferences checks passed") }
        return failures.isEmpty
    }
}
