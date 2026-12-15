import Foundation
import UserNotifications

// A macOS notification shortly before an AWS sign-in on this Mac ends, with a
// button that renews exactly that sign-in.
//
// The decision of what to schedule and what to cancel is a pure function of
// the status snapshot, the clock, and what was already scheduled or shown, so
// it can be tested without the notification system. One shared instance does
// the posting for the whole app, however many windows read the same status.
@objc(TDBAWSSignInReminders)
public final class TDBAWSSignInReminders: NSObject {
    /// How long before a sign-in's expected end the reminder appears.
    @objc public static let leadTime: Double = 15 * 60
    /// With less than this left, a first reminder would arrive too late to act on.
    static let shortestNotice: Double = 2 * 60
    /// Two expected ends closer together than this are the same session end.
    /// An estimate that is refined by a few minutes does not remind twice.
    static let sameEnd: Double = 10 * 60
    @objc public static let enabledKey = "TDBAWSSignInRemindersEnabled"
    static let notifiedKey = "TDBAWSSignInRemindersShown"
    static let requestPrefix = "aws-sign-in-end."
    static let renewAction = "aws-sign-in-renew"
    static let reauthenticateCategory = "aws-sign-in-end.reauthenticate"
    static let signInCategory = "aws-sign-in-end.sign-in"

    // MARK: The plan

    struct Reminder: Equatable {
        var signIn: String
        var end: Double
        var fireAt: Double      // at or before now means post at once
        var title: String
        var body: String
        var action: String      // "Reauthenticate" or "Sign In"
    }

    struct Plan: Equatable {
        var schedule: [Reminder] = []
        var cancel: [String] = []           // sign-in ids whose pending reminder goes away
        var scheduled: [String: Double] = [:]   // sign-in id to the end its pending reminder is for
        var notified: [String: Double] = [:]    // sign-in id to the end it was last reminded about
        var wording: [String: String] = [:]     // sign-in id to the title and button of its pending reminder
    }

    /// What to schedule and cancel for a status snapshot of this Mac.
    /// `scheduled` and `notified` are the maps the previous plan returned.
    static func plan(snapshot: [String: Any], now: Double, enabled: Bool, scheduled: [String: Double], notified: [String: Double],
                     wording: [String: String] = [:]) -> Plan {
        var plan = Plan(scheduled: scheduled, notified: notified, wording: wording)
        guard now.isFinite, now > 0 else { return plan }
        guard enabled else {
            plan.cancel = scheduled.keys.sorted(); plan.scheduled = [:]; plan.wording = [:]
            return plan
        }
        // A status that is loading or unavailable says nothing about sign-ins.
        let state = snapshot["state"] as? String
        guard state == "ready" || state == "stale" else { return plan }
        // A reminder whose time has come was delivered by the system.
        for (id, end) in scheduled where end - leadTime <= now {
            plan.notified[id] = end; plan.scheduled[id] = nil; plan.wording[id] = nil
        }
        var live = Set<String>()
        for signIn in TDBAWSFooterPresentation.signIns(snapshot) {
            // Only a sign-in that is signed in and does not need a sign-in has an end to warn about.
            guard signIn.state == "signedIn", !AWSSignInNeed.needsSignIn(signIn, now: now), let end = signIn.expectedEnd, end.isFinite else { continue }
            // A custom or learned end that has already passed gets no reminder.
            guard end - now >= shortestNotice else { continue }
            live.insert(signIn.id)
            if let shown = plan.notified[signIn.id], abs(shown - end) < sameEnd { continue }
            let fireAt = end - leadTime
            let minutes = fireAt > now ? Int(leadTime / 60) : max(1, Int((end - now) / 60))
            let about = signIn.endIsEstimate ? "about " : ""
            // The reminder arrives while the sign-in is still signed in, so its
            // button reads as the popover's does at that moment.
            let action = TDBAWSFooterPresentation.actionTitle(TDBAWSFooterPresentation.phase(signIn, now: max(now, fireAt)))
            let restart = action == "Reauthenticate"
            let title = "\(signIn.title) ends in \(about)\(minutes) \(minutes == 1 ? "minute" : "minutes")"
            // Unchanged end and wording: the pending reminder stands. A new
            // name, estimate or button wording replaces it.
            let wording = title + "\n" + action
            if let pending = plan.scheduled[signIn.id], abs(pending - end) < 1, fireAt > now, plan.wording[signIn.id] ?? wording == wording {
                plan.wording[signIn.id] = wording
                continue
            }
            plan.wording[signIn.id] = fireAt > now ? wording : nil
            plan.schedule.append(Reminder(
                signIn: signIn.id, end: end, fireAt: fireAt,
                title: title,
                body: restart ? "Reauthenticate now to keep your AWS sign-in." : "Sign in again to keep your AWS sign-in.",
                action: action))
            if fireAt > now { plan.scheduled[signIn.id] = end } else { plan.scheduled[signIn.id] = nil; plan.notified[signIn.id] = end }
        }
        // Signed out, removed, or ended: nothing is left to remind about.
        for id in plan.scheduled.keys.sorted() where !live.contains(id) {
            plan.cancel.append(id); plan.scheduled[id] = nil; plan.wording[id] = nil
        }
        // A reminder that is replaced is cancelled by scheduling it again
        // under the same identifier, so it is not listed twice.
        plan.notified = plan.notified.filter { now - $0.value < 7 * 86400 }
        return plan
    }

    // MARK: Posting

    @objc public static let shared = TDBAWSSignInReminders()

    private var scheduled: [String: Double] = [:]
    private var wording: [String: String] = [:]
    private var handler: ((String, Bool) -> Void)?
    private var recording = false
    private var active = false
    private var reconciled = false
    private var lastSnapshot: [String: Any]?
    private lazy var receiver = Receiver(owner: self)
    // The installed app's shared domain, or a QA run's own.
    private var chosenDefaults: UserDefaults?
    var defaults: UserDefaults {
        get { chosenDefaults ?? TDBSharedPreferences.defaults }
        set { chosenDefaults = newValue }
    }
    var clock: () -> Date = { Date() }

    /// In QA fixture mode and in the self-tests nothing reaches the system.
    /// What would have been posted or cancelled is kept here instead, oldest
    /// first: `{event: "schedule" | "cancel", signIn, title, body, action, fireAt, end}`.
    /// With TERMINALDB_AWS_REMINDER_LOG set to a file path, a fixture run also
    /// appends each entry there as a line of JSON.
    @objc public private(set) var recorded: [[String: Any]] = []

    @objc public var enabled: Bool {
        get { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: Self.enabledKey)
            if let lastSnapshot { apply(lastSnapshot) } else if !newValue { apply(["state": "ready"]) }
        }
    }

    /// Call once at launch. `handler` runs on the main queue with a sign-in id
    /// and whether the user chose the renew button (true) or clicked the
    /// notification itself (false). Asks for no permission.
    @objc(activateRecordingOnly:handler:)
    public func activate(recordingOnly: Bool, handler: @escaping (String, Bool) -> Void) {
        self.handler = handler
        recording = recordingOnly || Bundle.main.bundleIdentifier == nil
        active = true
        // The delegate must be in place before launch finishes, or a click on
        // a notification that started the app is lost.
        if !recording { UNUserNotificationCenter.current().delegate = receiver }
    }

    /// For tests: record instead of posting, with separate storage.
    func activateForTesting(defaults: UserDefaults, clock: @escaping () -> Date, handler: @escaping (String, Bool) -> Void) {
        self.defaults = defaults; self.clock = clock; self.handler = handler
        recording = true; active = true; scheduled = [:]; recorded = []; lastSnapshot = nil
    }

    /// Feed every status snapshot of this Mac. Snapshots of another Mac must
    /// not be passed: its sign-ins are renewed there.
    @objc(updateWithSnapshot:) public func update(snapshot: NSDictionary) {
        guard active, let snapshot = snapshot as? [String: Any] else { return }
        lastSnapshot = snapshot
        apply(snapshot)
    }

    private func apply(_ snapshot: [String: Any]) {
        let now = clock().timeIntervalSince1970
        let notified = defaults.dictionary(forKey: Self.notifiedKey) as? [String: Double] ?? [:]
        let plan = Self.plan(snapshot: snapshot, now: now, enabled: enabled, scheduled: scheduled, notified: notified, wording: wording)
        scheduled = plan.scheduled
        wording = plan.wording
        if plan.notified != notified { defaults.set(plan.notified, forKey: Self.notifiedKey) }
        let state = snapshot["state"] as? String
        if !recording, !reconciled, !enabled || state == "ready" || state == "stale" {
            reconciled = true
            reconcile(keeping: Set(plan.scheduled.keys))
        }
        guard !plan.schedule.isEmpty || !plan.cancel.isEmpty else { return }
        if recording {
            let events: [[String: Any]] = plan.cancel.map { ["event": "cancel", "signIn": $0] }
                + plan.schedule.map { ["event": "schedule", "signIn": $0.signIn, "title": $0.title, "body": $0.body, "action": $0.action,
                                       "fireAt": $0.fireAt, "end": $0.end] }
            recorded += events
            if recorded.count > 200 { recorded.removeFirst(recorded.count - 200) }
            log(events)
            return
        }
        let center = UNUserNotificationCenter.current()
        if !plan.cancel.isEmpty { center.removePendingNotificationRequests(withIdentifiers: plan.cancel.map { Self.requestPrefix + $0 }) }
        guard !plan.schedule.isEmpty else { return }
        // Ask only now that there is something to schedule. A later request
        // does not prompt again, and a refusal is respected without comment.
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional: self.post(plan.schedule, now: now)
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in if granted { self.post(plan.schedule, now: now) } }
            default: break
            }
        }
    }

    // A reminder scheduled by an earlier run of the app outlives it. One for a
    // sign-in that has since been signed out or removed, or left over from
    // before reminders were turned off, is withdrawn once the status is known.
    private func reconcile(keeping live: Set<String>) {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let stale = requests.map(\.identifier).filter { $0.hasPrefix(Self.requestPrefix) && !live.contains(String($0.dropFirst(Self.requestPrefix.count))) }
            if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
        }
    }

    // A fixture run can name a file to receive what would have been posted,
    // one JSON object per line, so a QA script can read it.
    private func log(_ events: [[String: Any]]) {
        guard let path = ProcessInfo.processInfo.environment["TERMINALDB_AWS_REMINDER_LOG"], !path.isEmpty else { return }
        var text = ""
        for event in events {
            guard let data = try? JSONSerialization.data(withJSONObject: event, options: [.sortedKeys]), let line = String(data: data, encoding: .utf8) else { continue }
            text += line + "\n"
        }
        guard let data = text.data(using: .utf8), !data.isEmpty else { return }
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile(); handle.write(data); handle.closeFile()
        } else {
            FileManager.default.createFile(atPath: path, contents: data)
        }
    }

    private func post(_ reminders: [Reminder], now: Double) {
        let center = UNUserNotificationCenter.current()
        // The button's wording comes from the category, so the categories
        // are in place before any request that names one.
        let reauthenticate = UNNotificationAction(identifier: Self.renewAction, title: "Reauthenticate", options: [.foreground])
        let signIn = UNNotificationAction(identifier: Self.renewAction, title: "Sign In", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.reauthenticateCategory, actions: [reauthenticate], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.signInCategory, actions: [signIn], intentIdentifiers: [])])
        for reminder in reminders {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default
            content.categoryIdentifier = reminder.action == "Reauthenticate" ? Self.reauthenticateCategory : Self.signInCategory
            content.userInfo = ["signIn": reminder.signIn]
            let wait = reminder.fireAt - now
            let trigger = wait >= 1 ? UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false) : nil
            // The same identifier replaces a reminder that is still pending.
            center.add(UNNotificationRequest(identifier: Self.requestPrefix + reminder.signIn, content: content, trigger: trigger), withCompletionHandler: nil)
        }
    }

    /// What a click would do, without the notification system.
    func respondForTesting(signIn: String, renew: Bool) { handler?(signIn, renew) }

    fileprivate func respond(signIn: String, renew: Bool) { handler?(signIn, renew) }
}

// Receives clicks on reminders. Kept out of the Objective-C interface of the
// class above, which the app's Objective-C sources import.
private final class Receiver: NSObject, UNUserNotificationCenterDelegate {
    weak var owner: TDBAWSSignInReminders?
    init(owner: TDBAWSSignInReminders) { self.owner = owner }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // The reminder is worth showing even while TerminalDB is in front.
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let signIn = response.notification.request.content.userInfo["signIn"] as? String ?? ""
        let renew = response.actionIdentifier == TDBAWSSignInReminders.renewAction
        let open = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        DispatchQueue.main.async {
            if !signIn.isEmpty, renew || open { self.owner?.respond(signIn: signIn, renew: renew) }
            completionHandler()
        }
    }
}

@objc(TDBAWSSignInRemindersTests)
public final class TDBAWSSignInRemindersTests: NSObject {
    private struct Failure: Error { let message: String }

    @objc public static func run() -> Bool {
        do {
            let count = try checks()
            print("AWS sign-in reminder checks: \(count) passed")
            return true
        } catch let failure as Failure {
            print("AWS sign-in reminder check failed: \(failure.message)")
        } catch {
            print("AWS sign-in reminder check failed: \(error)")
        }
        return false
    }

    private static func checks() throws -> Int {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            guard condition() else { throw Failure(message: message) }
            count += 1
        }
        let now = 1_800_000_000.0
        func signIn(_ name: String, left: Double? = 8 * 3600, state: String = "signedIn", estimate: Bool = true, restart: Bool = true) -> [String: Any] {
            var value: [String: Any] = ["id": "id-" + name, "kind": "sso", "name": name, "state": state, "signedInAt": now - 3600,
                                        "endIsEstimate": estimate, "canRestart": restart, "start": ["ssoSession": name]]
            if let left { value["expectedEnd"] = now + left }
            return value
        }
        func snapshot(_ signIns: [[String: Any]], state: String = "ready") -> [String: Any] {
            ["state": state, "summary": ["title": "AWS · 1 ready", "state": "ready"], "catalog": ["signIns": signIns]]
        }
        typealias Reminders = TDBAWSSignInReminders
        func plan(_ signIns: [[String: Any]], at offset: Double = 0, enabled: Bool = true, state: String = "ready",
                  scheduled: [String: Double] = [:], notified: [String: Double] = [:]) -> Reminders.Plan {
            Reminders.plan(snapshot: snapshot(signIns, state: state), now: now + offset, enabled: enabled, scheduled: scheduled, notified: notified)
        }

        // One signed-in sign-in: a reminder fifteen minutes before its end.
        var result = plan([signIn("company-sso")])
        try check(result.schedule.count == 1 && result.cancel.isEmpty, "one reminder for one sign-in")
        var reminder = result.schedule[0]
        try check(reminder.signIn == "id-company-sso" && reminder.fireAt == now + 8 * 3600 - 900 && reminder.end == now + 8 * 3600, "the reminder is due fifteen minutes before the end")
        try check(reminder.title == "company-sso ends in about 15 minutes" && reminder.body == "Reauthenticate now to keep your AWS sign-in." && reminder.action == "Reauthenticate", "wording for an estimated end")
        try check(result.scheduled == ["id-company-sso": now + 8 * 3600] && result.notified.isEmpty, "the plan remembers what is pending")
        try check(Reminders.leadTime == 900, "the lead time is fifteen minutes")
        result = plan([signIn("console-admin", estimate: false, restart: false)])
        reminder = result.schedule[0]
        try check(reminder.title == "console-admin ends in 15 minutes" && reminder.body == "Reauthenticate now to keep your AWS sign-in." && reminder.action == "Reauthenticate", "a real end time is not called an estimate, and a console sign-in says Reauthenticate as the app does")

        // The button reads as the popover's does for a signed-in sign-in, and
        // a pending reminder is replaced when its wording would change.
        let consoleRow = TDBAWSFooterPresentation.footer(for: snapshot([signIn("console-admin", left: 20 * 60, estimate: false, restart: false)]) as NSDictionary, local: true,
                                                         now: Date(timeIntervalSince1970: now)) as? [String: Any]
        let rowAction = ((consoleRow?["rows"] as? [[String: Any]])?.first?["action"] as? [String: Any])?["title"] as? String
        try check(rowAction == "Reauthenticate" && rowAction == reminder.action, "the reminder button and the popover row agree")
        let company = ["id-company-sso": now + 8 * 3600]
        result = plan([signIn("company-sso")], scheduled: company)
        try check(result.schedule.isEmpty && result.wording["id-company-sso"] == "company-sso ends in about 15 minutes\nReauthenticate", "an unchanged reminder keeps its wording on record")
        result = Reminders.plan(snapshot: snapshot([signIn("company-sso")]), now: now, enabled: true, scheduled: company, notified: [:],
                                wording: ["id-company-sso": "company-sso ends in about 15 minutes\nSign In"])
        try check(result.schedule.count == 1 && result.schedule[0].action == "Reauthenticate" && result.cancel.isEmpty &&
                  result.scheduled == company, "a reminder whose button would read differently is scheduled again")
        result = Reminders.plan(snapshot: snapshot([signIn("company-sso", estimate: false)]), now: now, enabled: true, scheduled: company, notified: [:], wording: result.wording)
        try check(result.schedule.count == 1 && result.schedule[0].title == "company-sso ends in 15 minutes", "a reminder whose title would read differently is scheduled again")
        result = Reminders.plan(snapshot: snapshot([signIn("company-sso", estimate: false)]), now: now, enabled: true, scheduled: result.scheduled, notified: [:], wording: result.wording)
        try check(result.schedule.isEmpty, "and then it stands")
        // A sign-in that needs a sign-in has no end to warn about, however long ago it ended.
        var old = signIn("old-sso", left: nil, state: "signedOut"); old["endedAt"] = now - 2 * 86400
        result = plan([old, signIn("company-sso")], scheduled: ["id-old-sso": now + 3600])
        try check(result.schedule.map(\.signIn) == ["id-company-sso"] && result.cancel == ["id-old-sso"], "a sign-in that ended two days ago gets no reminder")

        // Nothing changes: nothing to do.
        let pending = ["id-company-sso": now + 8 * 3600]
        result = plan([signIn("company-sso")], at: 60, scheduled: pending)
        try check(result.schedule.isEmpty && result.cancel.isEmpty && result.scheduled == pending, "an unchanged end is not scheduled again")

        // The expected end changes: the reminder moves with it.
        result = plan([signIn("company-sso", left: 4 * 3600)], scheduled: pending)
        try check(result.schedule.count == 1 && result.schedule[0].fireAt == now + 4 * 3600 - 900 && result.cancel.isEmpty &&
                  result.scheduled == ["id-company-sso": now + 4 * 3600], "a shorter session length moves the reminder")
        result = plan([signIn("company-sso", left: 12 * 3600)], at: 3600, scheduled: pending)
        try check(result.schedule.count == 1 && result.schedule[0].end == now + 12 * 3600, "reauthentication moves the reminder")
        result = plan([signIn("company-sso", left: 8 * 3600 + 120)], scheduled: pending)
        try check(result.schedule.count == 1 && result.schedule[0].end == now + 8 * 3600 + 120, "a learned end moves a pending reminder")

        // Once delivered, the same session end never reminds again.
        result = plan([signIn("company-sso")], at: 8 * 3600 - 800, scheduled: pending)
        try check(result.schedule.isEmpty && result.cancel.isEmpty && result.scheduled.isEmpty && result.notified == pending, "a delivered reminder is remembered")
        result = plan([signIn("company-sso")], at: 8 * 3600 - 700, notified: pending)
        try check(result.schedule.isEmpty && result.cancel.isEmpty, "at most one reminder for one session end")
        result = plan([signIn("company-sso", left: 8 * 3600 + 180)], at: 8 * 3600 - 700, notified: pending)
        try check(result.schedule.isEmpty, "an estimate refined by a few minutes does not remind twice")
        result = plan([signIn("company-sso", left: 16 * 3600)], at: 8 * 3600 - 700, notified: pending)
        try check(result.schedule.count == 1 && result.schedule[0].end == now + 16 * 3600, "a new session after a reminder is reminded about again")

        // Inside the lead time on first sight: remind at once, with the real time left.
        result = plan([signIn("company-sso", left: 9 * 60 + 30)])
        try check(result.schedule.count == 1 && result.schedule[0].fireAt <= now && result.schedule[0].title == "company-sso ends in about 9 minutes" &&
                  result.scheduled.isEmpty && result.notified == ["id-company-sso": now + 9 * 60 + 30], "a late start reminds at once")
        result = plan([signIn("company-sso", left: 119)])
        try check(result.schedule.isEmpty && result.notified.isEmpty, "no reminder when it is too late to act")
        result = plan([signIn("company-sso", left: 120, estimate: false)])
        try check(result.schedule.first?.title == "company-sso ends in 2 minutes", "two minutes is the shortest notice")

        // An end already in the past, or unknown: no reminder.
        result = plan([signIn("company-sso", left: -30), signIn("other-sso", left: nil)])
        try check(result.schedule.isEmpty && result.cancel.isEmpty, "no reminder for a past or unknown end")
        result = plan([signIn("company-sso", left: -30)], scheduled: ["id-company-sso": now + 3600])
        try check(result.schedule.isEmpty && result.cancel == ["id-company-sso"] && result.scheduled.isEmpty, "an end moved into the past cancels the reminder")

        // Sign-out, removal and other states cancel.
        for state in ["signedOut", "signingIn", "unknown"] {
            result = plan([signIn("company-sso", state: state)], scheduled: pending)
            try check(result.schedule.isEmpty && result.cancel == ["id-company-sso"] && result.scheduled.isEmpty, state + " cancels the reminder")
        }
        result = plan([], scheduled: pending)
        try check(result.cancel == ["id-company-sso"] && result.scheduled.isEmpty, "a removed sign-in cancels its reminder")
        result = plan([signIn("other-sso")], scheduled: pending)
        try check(result.cancel == ["id-company-sso"] && result.schedule.map(\.signIn) == ["id-other-sso"], "one removed, one added")

        // A status gap is not a sign-out.
        for state in ["loading", "unavailable", "surprising"] {
            result = plan([], state: state, scheduled: pending)
            try check(result.schedule.isEmpty && result.cancel.isEmpty && result.scheduled == pending, state + " status leaves reminders alone")
        }
        result = plan([signIn("company-sso")], state: "stale", scheduled: pending)
        try check(result.schedule.isEmpty && result.cancel.isEmpty, "a refreshing status still counts")
        result = Reminders.plan(snapshot: [:], now: now, enabled: true, scheduled: pending, notified: [:])
        try check(result.cancel.isEmpty && result.scheduled == pending, "an empty snapshot leaves reminders alone")
        result = Reminders.plan(snapshot: snapshot([signIn("company-sso")]), now: .nan, enabled: true, scheduled: pending, notified: [:])
        try check(result.schedule.isEmpty && result.cancel.isEmpty, "an invalid clock does nothing")

        // Turned off: everything pending is cancelled and nothing is added.
        result = plan([signIn("company-sso"), signIn("other-sso")], enabled: false, scheduled: pending)
        try check(result.schedule.isEmpty && result.cancel == ["id-company-sso"] && result.scheduled.isEmpty, "turning reminders off cancels them")

        // Several sign-ins are independent. Duplicates and malformed entries are ignored.
        result = plan([signIn("company-sso"), signIn("other-sso", left: 3600), signIn("company-sso"), ["id": 7], ["id": "x", "state": "signedIn", "expectedEnd": "soon"]])
        try check(result.schedule.map(\.signIn) == ["id-company-sso", "id-other-sso"], "one reminder for each sign-in")
        result = plan([signIn("company-sso")], notified: ["id-old": now - 8 * 86400, "id-recent": now - 3600])
        try check(result.notified == ["id-recent": now - 3600], "old delivery records are dropped")

        // The shared object in recording mode: what QA fixture mode does.
        // Kept under the temporary directory and removed afterwards, so the
        // test leaves no file in the home folder's Preferences.
        guard let suite = TDBSharedPreferences.throwaway("reminders") else { throw Failure(message: "test defaults") }
        let defaults = suite.defaults
        defer { suite.remove() }
        let reminders = TDBAWSSignInReminders()
        var time = now
        var clicks: [(String, Bool)] = []
        reminders.update(snapshot: snapshot([signIn("company-sso")]) as NSDictionary)
        try check(reminders.recorded.isEmpty, "nothing happens before activation")
        reminders.activateForTesting(defaults: defaults, clock: { Date(timeIntervalSince1970: time) }) { clicks.append(($0, $1)) }
        try check(reminders.enabled, "reminders are on by default")
        reminders.update(snapshot: snapshot([signIn("company-sso")]) as NSDictionary)
        reminders.update(snapshot: snapshot([signIn("company-sso")]) as NSDictionary)
        try check(reminders.recorded.count == 1 && reminders.recorded[0]["event"] as? String == "schedule" &&
                  reminders.recorded[0]["title"] as? String == "company-sso ends in about 15 minutes" &&
                  reminders.recorded[0]["action"] as? String == "Reauthenticate" && reminders.recorded[0]["fireAt"] as? Double == now + 8 * 3600 - 900, "several windows schedule one reminder")
        reminders.enabled = false
        try check(defaults.object(forKey: Reminders.enabledKey) as? Bool == false && reminders.recorded.count == 2 &&
                  reminders.recorded[1]["event"] as? String == "cancel" && reminders.recorded[1]["signIn"] as? String == "id-company-sso", "turning the setting off cancels at once")
        reminders.update(snapshot: snapshot([signIn("company-sso")]) as NSDictionary)
        try check(reminders.recorded.count == 2, "nothing is scheduled while off")
        reminders.enabled = true
        try check(reminders.recorded.count == 3 && reminders.recorded[2]["event"] as? String == "schedule", "turning the setting on schedules again")
        time = now + 8 * 3600 - 600
        reminders.update(snapshot: snapshot([signIn("company-sso")]) as NSDictionary)
        try check(reminders.recorded.count == 3 && (defaults.dictionary(forKey: Reminders.notifiedKey) as? [String: Double])?["id-company-sso"] == now + 8 * 3600, "a delivered reminder is stored")
        reminders.update(snapshot: snapshot([signIn("company-sso", state: "signedOut")]) as NSDictionary)
        try check(reminders.recorded.count == 3, "nothing to cancel after delivery")
        reminders.respondForTesting(signIn: "id-company-sso", renew: true)
        reminders.respondForTesting(signIn: "id-company-sso", renew: false)
        try check(clicks.count == 2 && clicks[0] == ("id-company-sso", true) && clicks[1] == ("id-company-sso", false), "clicks reach the handler with the sign-in")

        // A fixture run can ask for a file of what would have been posted.
        let path = NSTemporaryDirectory() + "aws-reminders-\(UUID().uuidString).jsonl"
        setenv("TERMINALDB_AWS_REMINDER_LOG", path, 1)
        defer { unsetenv("TERMINALDB_AWS_REMINDER_LOG"); try? FileManager.default.removeItem(atPath: path) }
        time = now
        reminders.update(snapshot: snapshot([signIn("other-sso", left: 3600, estimate: false, restart: false)]) as NSDictionary)
        reminders.update(snapshot: snapshot([]) as NSDictionary)
        let lines = (try? String(contentsOfFile: path, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        try check(lines.count == 2 && lines[0].contains("\"event\":\"schedule\"") && lines[0].contains("\"title\":\"other-sso ends in 15 minutes\"") &&
                  lines[0].contains("\"action\":\"Reauthenticate\"") && lines[1] == "{\"event\":\"cancel\",\"signIn\":\"id-other-sso\"}", "the fixture log lists what would be posted and cancelled")
        return count
    }
}
