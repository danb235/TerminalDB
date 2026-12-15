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
        return testing ? "com.terminaldb.qa.\(processIdentifier)" : productionDomain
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
        let value = name == Bundle.main.bundleIdentifier ? UserDefaults.standard : (UserDefaults(suiteName: name) ?? .standard)
        if name != productionDomain {
            value.removePersistentDomain(forName: name)
            atexit_b { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        }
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
            check(domain(arguments: ["TerminalDB", flag], environment: [:], bundleIdentifier: app, processIdentifier: 7) == "com.terminaldb.qa.7", "a QA run has its own domain: " + flag)
        }
        check(domain(arguments: ["TerminalDB"], environment: ["TERMINALDB_PEER_QA": "1"], bundleIdentifier: app, processIdentifier: 9) == "com.terminaldb.qa.9", "a fixture run has its own domain")
        check(domain(arguments: ["TerminalDB"], environment: ["TERMINALDB_PEER_QA": "0"], bundleIdentifier: app, processIdentifier: 9) == productionDomain, "only an enabled fixture flag isolates")
        check(domain(arguments: ["tests"], environment: [:], bundleIdentifier: nil, processIdentifier: 3) != productionDomain
              && domain(arguments: ["tests"], environment: [:], bundleIdentifier: "com.example.runner", processIdentifier: 3) != productionDomain, "a process that is not the app never uses the shared domain")
        // This very process is a test run, so what it resolves is isolated.
        let live = currentDomain
        check(live != productionDomain && live.hasPrefix("com.terminaldb.qa."), "this run resolves to a QA domain")
        check(defaults !== UserDefaults.standard, "a QA run does not use the standard domain object")

        // A write made the way a QA run makes it lands in the QA domain and
        // nowhere else. Two throwaway suites stand in for the two domains.
        let qaName = "TDBSharedPreferencesTests.qa.\(UUID().uuidString)", standardName = "TDBSharedPreferencesTests.standard.\(UUID().uuidString)"
        guard let qa = UserDefaults(suiteName: qaName), let standard = UserDefaults(suiteName: standardName) else { return false }
        defer { qa.removePersistentDomain(forName: qaName); standard.removePersistentDomain(forName: standardName) }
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
        for failure in failures { FileHandle.standardError.write(Data(("FAIL shared preferences: " + failure + "\n").utf8)) }
        if failures.isEmpty { print("Shared preferences checks passed") }
        return failures.isEmpty
    }
}
