import Foundation

// The terminal footer shows when AWS sign-in ends and offers one-click renewal.
// This is a pure function of the status snapshot and the clock, so the status
// bar can redraw from a single timer and the wording can be tested directly.
// It reads only the snapshot state, its summary, and catalog.signIns.
@objc(TDBAWSFooterPresentation)
public final class TDBAWSFooterPresentation: NSObject {
    static let estimateNote = "AWS does not report when a session ends. TerminalDB times it from your last sign-in."
    static let startOperation = "aws.signIn.start"
    static let cancelOperation = "aws.signIn.cancel"
    static let reminderWindow: Double = 24 * 3600
    private static let maximumSignIns = 32
    private static let attentionSeconds = 30 * 60
    private static let secondsModeLimit = 10 * 60
    // Above this much time left the footer is quiet: hours only, no names.
    static let quietSeconds = 60 * 60

    @objc(footerForSnapshot:local:now:)
    public static func footer(for snapshot: NSDictionary, local: Bool, now: Date) -> NSDictionary {
        footer(snapshot as? [String: Any] ?? [:], local: local, now: now) as NSDictionary
    }

    struct SignIn {
        var id: String
        var title: String
        var state: String
        var signedInAt: Double?
        var expectedEnd: Double?
        var endedAt: Double?
        var endIsEstimate: Bool
        var canRestart: Bool
        var start: [String: Any]
    }

    enum Phase: Equatable {
        case signingIn
        case active(Int)        // whole seconds left, rounded up, at least 1
        case signedIn           // signed in, end unknown
        case lapsed             // an estimated end has passed
        case ended              // known to have ended after a sign-in
        case never              // signed out and never signed in here
        case unknown
    }

    static func footer(_ snapshot: [String: Any], local: Bool, now: Date) -> [String: Any] {
        let base = fallback(snapshot)
        let clock = now.timeIntervalSince1970
        let signIns = signIns(snapshot)
        // Every service change marks the status stale for a moment. The
        // sign-in times are still the best known, so the countdown stays put.
        let refreshing = snapshot["state"] as? String == "stale"
        guard base.ready || refreshing, !signIns.isEmpty, clock.isFinite, clock > 0 else { return base.result }
        let attempt = ((snapshot["catalog"] as? [String: Any])?["signInAttempt"] as? String).flatMap { UUID(uuidString: $0) == nil ? nil : $0 }

        let phases = signIns.map { phase($0, now: clock) }
        let several = signIns.count > 1
        let signingIn = phases.contains(.signingIn)
        func indices(_ wanted: Phase) -> [Int] { phases.indices.filter { phases[$0] == wanted } }
        func seconds(_ index: Int) -> Int? { if case .active(let left) = phases[index] { return left } else { return nil } }
        // Sign-ins still counting down, soonest first.
        let active = phases.indices.filter { seconds($0) != nil }.sorted { (seconds($0) ?? 0, $0) < (seconds($1) ?? 0, $1) }
        let ended = indices(.ended), lapsed = indices(.lapsed), open = indices(.signedIn)
        // What the footer has something to say about, most pressing first. A
        // sign-in that was never used, or whose state is unknown, stays out.
        let shown = ended + lapsed + active + open
        // Which sign-ins need a sign-in is one rule, shared with the Accounts
        // page. Which of them the title asks about is the footer's own, quieter
        // question: one that ended more than a day ago no longer raises it.
        let needs: [Bool] = signIns.map { AWSSignInNeed.needsSignIn($0, now: clock) }
        let nagging: [Int] = (ended + lapsed).filter { nags(signIns[$0], phases[$0], now: clock) }
        let quietNeeds: [Int] = phases.indices.filter { needs[$0] && !nagging.contains($0) }
        // The service summary also covers profile checks. A problem there that
        // signing in cannot fix must stay visible.
        let lowered = base.title.lowercased()
        let problem = base.ready && base.attention && !lowered.contains("sign-in") && !lowered.contains("sign in")

        // The footer is quiet while nothing is wrong: the soonest end, in
        // hours, with no names. It names a sign-in only when that one needs
        // the user: in its last hour, or after it ended. Those attention forms
        // come at several widths, richest first, and the status bar draws the
        // first that fits. A sign-in they leave out is counted with "+N".
        var title = base.title, attention = base.attention
        var titles: [String] = []
        var precise: [Int] = []     // sign-ins whose countdown the title shows in seconds
        // Once the title asks at all, its number is the full count, the same
        // number Sign In to All and the Accounts page show.
        let needing: [Int] = nagging.isEmpty ? [] : nagging + quietNeeds
        // A sign-in in its last ten minutes outranks a profile problem.
        let urgent = active.first.map { (seconds($0) ?? Int.max) <= secondsModeLimit } ?? false
        var quietShown = false
        let ending = active.filter { (seconds($0) ?? Int.max) <= quietSeconds }
        func forms(_ named: (Int) -> String, _ bare: String, _ more: String) -> [String] {
            var result: [String] = []
            let named: [String] = nameLimits.map { named($0) + more }
            let candidates: [String] = named + [bare + more, bare]
            for form in candidates where !result.contains(form) { result.append(form) }
            return result
        }
        if signingIn {
            title = "AWS · Signing in…"; attention = problem
        } else if needing.count > 1 {
            titles = ["AWS · Sign in · \(needing.count)", "AWS · Sign in"]; attention = true
        } else if let first = needing.first {
            let name = signIns[first].title
            let more = ending.isEmpty ? "" : " · +\(ending.count)"
            titles = phases[first] == .ended
                ? forms({ "AWS · Sign in to " + middle(name, $0) }, "AWS · Sign in", more)
                : forms({ "AWS · " + middle(name, $0) + " may have ended" }, "AWS · Session may have ended", more)
            attention = true
        } else if problem, !urgent {
            // A problem with a profile, which signing in cannot fix. A sign-in
            // in its last hour keeps its time beside it when there is room.
            attention = true
            if let first = ending.first, let left = seconds(first) {
                titles = [base.title + " · " + countdown(left), base.title]
                precise = [first]
            }
        } else if let first = ending.first, let left = seconds(first) {
            let name = signIns[first].title
            let more = ending.count > 1 ? " · +\(ending.count - 1)" : ""
            titles = forms({ "AWS · " + middle(name, $0) + " " + countdown(left) }, "AWS · " + countdown(left), more)
            attention = attention || left <= attentionSeconds
            precise = [first]
        } else if let first = active.first, let left = seconds(first) {
            title = "AWS · " + quiet(left); quietShown = true
        } else if !open.isEmpty {
            title = "AWS · Signed in"
        } else {
            // Nothing is signed in and nothing ended recently. An invitation,
            // not an alarm.
            title = "AWS · Sign in"; attention = false
        }
        if let first = titles.first { title = first } else { titles = [title] }

        // The tooltip and the spoken value describe every sign-in, in the
        // same order. Seconds are spoken only when the footer shows them.
        let order = indices(.signingIn) + shown + indices(.never) + indices(.unknown)
        var sentences: [String] = [], phrases: [String] = []
        var estimated = false
        for index in order {
            if sentences.count < 8 { sentences.append(sentence(signIns[index], phases[index], now: now)) }
            if phases[index] == .lapsed || (seconds(index) != nil && signIns[index].endIsEstimate) { estimated = true }
            guard phrases.count < 8 else { continue }
            let state: String
            switch phases[index] {
            case .signingIn: state = "signing in"
            case .ended: state = "sign-in needed"
            case .lapsed: state = "session may have ended"
            case .active(let left): state = spokenDuration(precise.contains(index) ? left : ((left + 59) / 60) * 60) + " left"
            case .signedIn: state = "signed in"
            case .never: state = "not signed in"
            case .unknown: state = "status unknown"
            }
            phrases.append(several ? signIns[index].title + ", " + state : state.prefix(1).uppercased() + state.dropFirst())
        }
        if order.count > 8 { sentences.append("\(order.count - 8) more. Click to see them all.") }
        if estimated { sentences.append(estimateNote) }
        if !base.detail.isEmpty { sentences.append(base.detail) }
        var spoken = phrases.joined(separator: ". ")
        if problem || shown.isEmpty && !signingIn { spoken = spokenTitle(base.title) + ". " + spoken }

        // The next moment at which the title changes by time alone: a shown
        // countdown ticking, a sign-in entering its last hour, or one ending.
        // The tooltip and spoken value are redrawn with every status update.
        var refresh = 0.0, rowsRefresh = 0.0
        func sooner(_ wait: Double, _ current: inout Double) { if wait > 0, current == 0 || wait < current { current = wait } }
        for index in active {
            guard let left = seconds(index), let end = signIns[index].expectedEnd else { continue }
            let remaining = end - clock
            // A popover row shows every countdown, in minutes or in seconds.
            sooner(remaining - Double(nextChange(left)), &rowsRefresh)
            sooner(remaining, &refresh)
            guard !signingIn else { continue }
            // Entering the last hour or the last ten minutes can change the title's form.
            if left > quietSeconds { sooner(remaining - Double(quietSeconds), &refresh) }
            if left > secondsModeLimit { sooner(remaining - Double(secondsModeLimit), &refresh) }
            if quietShown, index == active.first { sooner(remaining - Double(nextQuietChange(left)), &refresh) }
            if precise.contains(index) { sooner(remaining - Double(nextChange(left)), &refresh) }
        }
        // A reminder for an ended sign-in lapses a day after it ended.
        for index in nagging {
            let signIn = signIns[index]
            guard signIn.state == "signedOut", let last = signIn.endedAt ?? [signIn.expectedEnd, signIn.signedInAt].compactMap({ $0 }).max() else { continue }
            sooner(last + reminderWindow - clock + 1, &refresh)
        }

        // One popover row per sign-in, the ones that need the person first:
        // signed out or ended, then a sign-in in progress, then those in their
        // last hour, soonest first. Healthy sign-ins follow by time left, and
        // sign-ins never used on this Mac come last as a quiet group, unless
        // there are no others. Equal rows are ordered by name.
        let grouped = phases.contains { $0 != .never }
        func rank(_ index: Int) -> (Int, Int) {
            switch phases[index] {
            case .ended, .lapsed: return (0, 0)
            case .unknown: return needs[index] ? (0, 0) : (3, Int.max)
            case .never: return (4, 0)
            case .signingIn: return (1, 0)
            case .active(let left): return (left <= quietSeconds ? 2 : 3, left)
            case .signedIn: return (3, Int.max)
            }
        }
        var rows: [[String: Any]] = []
        var places: [(tier: Int, left: Int, name: String, index: Int)] = []
        var needsSignIn = 0
        for (index, signIn) in signIns.enumerated() {
            let phase = phases[index]
            var row: [String: Any] = ["id": signIn.id, "title": signIn.title, "state": rowLine(signIn, phase, now: now),
                                      "phase": phaseName(phase), "group": grouped && phase == .never ? "unused" : "main"]
            var alert = nagging.contains(index)
            if case .active(let left) = phase { alert = left <= attentionSeconds }
            row["attention"] = alert
            let wants = needs[index]
            if local {
                if phase == .signingIn {
                    row["action"] = ["title": "Cancel", "operation": cancelOperation, "enabled": true,
                                     "payload": attempt.map { ["signInAttempt": $0] } ?? [String: Any](), "hint": "Cancel the sign-in for " + signIn.title]
                } else if !signIn.start.isEmpty {
                    let reauthenticate = actionTitle(phase) == "Reauthenticate"
                    var payload = signIn.start
                    if reauthenticate && signIn.canRestart { payload["restart"] = true }
                    row["action"] = ["title": actionTitle(phase), "operation": startOperation, "enabled": !signingIn,
                                     "payload": payload, "hint": (reauthenticate ? "Reauthenticate " : "Sign in to ") + signIn.title]
                    // What Sign In to All sends: the catalog's payload, unchanged.
                    if wants { row["start"] = signIn.start; needsSignIn += 1 }
                }
            }
            row["needsSignIn"] = wants && row["start"] != nil
            rows.append(row)
            let place = rank(index)
            places.append((place.0, place.1, signIn.title.lowercased(), index))
        }
        places.sort { ($0.tier, $0.left, $0.name, $0.index) < ($1.tier, $1.left, $1.name, $1.index) }
        rows = places.map { rows[$0.index] }

        return ["title": title, "titles": titles, "attention": attention,
                "detail": sentences.joined(separator: " "), "spoken": spoken,
                "refreshAfter": refresh, "rowsRefreshAfter": rowsRefresh, "rows": rows, "problems": problem ? profileProblems(snapshot, title: base.title, now: now) : [[String: String]](),
                "signInAllCount": needsSignIn, "hasSignIns": true]
    }

    // MARK: Fitting the title

    // Name lengths to try, in characters, before giving up a sign-in.
    static let nameLimits = [Int.max, 24, 16, 12]

    // Keeps both ends of a long name, which is where similar names differ.
    // A name only a character or two over the limit is left whole.
    static func middle(_ name: String, _ limit: Int) -> String {
        guard limit >= 3, limit < Int.max - 2, name.count > limit + 2 else { return name }
        let tail = (limit - 1) / 2, head = limit - 1 - tail
        return String(name.prefix(head)) + "…" + String(name.suffix(tail))
    }

    // Which title to draw: the first, richest one whose measured width fits
    // the room the status bar has, or the last and shortest when none does.
    @objc(indexOfTitleWithWidths:fitting:)
    public static func indexOfTitle(widths: [NSNumber], fitting available: Double) -> Int {
        guard !widths.isEmpty else { return 0 }
        for (index, width) in widths.enumerated() where width.doubleValue.isFinite && width.doubleValue <= available { return index }
        return widths.count - 1
    }

    // MARK: Snapshot fallback

    // Exactly the titles and tooltips the footer showed before sign-ins
    // existed. A cache or connection override may provide its own honest
    // status. An old Ready summary paired with a non-current envelope must
    // not survive.
    private static func fallback(_ snapshot: [String: Any]) -> (ready: Bool, title: String, detail: String, attention: Bool, result: [String: Any]) {
        let summary = snapshot["summary"] as? [String: Any] ?? [:]
        let state = snapshot["state"] as? String ?? "loading"
        let summaryState = summary["state"] as? String ?? ""
        var title = summary["title"] as? String ?? ""
        var detail = summary["detail"] as? String ?? ""
        let current = !title.isEmpty && (summaryState == state || summaryState == "disconnected")
        if !current && state == "loading" {
            title = "AWS · Checking…"; detail = "Waiting for AWS profile status."
        } else if !current && state == "stale" {
            title = "AWS · Updating…"; detail = "The previous AWS status is out of date. Waiting for a current update."
        } else if !current && state != "ready" {
            title = "AWS · Unavailable"
            if detail.isEmpty { detail = "AWS profile status is unavailable." }
        }
        if title.isEmpty { title = "AWS" }
        if !title.hasPrefix("AWS") { title = "AWS · " + title }
        let count = (summary["attentionCount"] as? NSNumber).flatMap { isBoolean($0) ? nil : $0.doubleValue } ?? 0
        let attention = count > 0 && state == "ready"
        let result: [String: Any] = ["title": title, "titles": [title], "attention": attention, "detail": detail,
                                     "spoken": spokenTitle(title), "refreshAfter": 0.0, "rowsRefreshAfter": 0.0,
                                     "rows": [[String: Any]](), "problems": [[String: String]](), "signInAllCount": 0, "hasSignIns": false]
        return (state == "ready", title, detail, attention, result)
    }

    private static func spokenTitle(_ title: String) -> String {
        var text = title
        if text.hasPrefix("AWS · ") { text.removeFirst(6) }
        if text.hasSuffix("…") { text.removeLast() }
        return text.isEmpty ? "AWS" : text
    }

    // MARK: Sign-ins

    private static func isBoolean(_ number: NSNumber) -> Bool { CFGetTypeID(number) == CFBooleanGetTypeID() }

    static func signIns(_ snapshot: [String: Any]) -> [SignIn] {
        guard let catalog = snapshot["catalog"] as? [String: Any], let raw = catalog["signIns"] as? [Any] else { return [] }
        var seen = Set<String>(), result: [SignIn] = []
        for case let value as [String: Any] in raw {
            guard result.count < maximumSignIns, let id = value["id"] as? String, !id.isEmpty, id.utf8.count <= 256,
                  seen.insert(id).inserted else { continue }
            func text(_ key: String) -> String { clean(value[key] as? String ?? "") }
            func time(_ key: String) -> Double? {
                guard let number = value[key] as? NSNumber, !isBoolean(number) else { return nil }
                let seconds = number.doubleValue
                return seconds.isFinite && seconds > 0 ? seconds : nil
            }
            let state = value["state"] as? String ?? "unknown"
            var title = text("name")
            if title.isEmpty { title = URL(string: text("startURL"))?.host ?? "" }
            if title.isEmpty { title = text("detail") }
            if title.isEmpty { title = "AWS sign-in" }
            var start: [String: Any] = [:]
            if let payload = value["start"] as? [String: Any] {
                // Only the two documented targets are ever sent back.
                for key in ["profileId", "ssoSession"] {
                    if let target = payload[key] as? String, !target.isEmpty, target.utf8.count <= 256 { start[key] = target }
                }
                // Without this flag the service would start sharing the profile.
                if start["profileId"] != nil, payload["enroll"] as? Bool == false { start["enroll"] = false }
            }
            result.append(SignIn(id: id, title: title,
                                 state: ["signingIn", "signedOut", "signedIn", "unknown"].contains(state) ? state : "unknown",
                                 signedInAt: time("signedInAt"), expectedEnd: time("expectedEnd"), endedAt: time("endedAt"),
                                 endIsEstimate: value["endIsEstimate"] as? Bool == true,
                                 canRestart: value["canRestart"] as? Bool == true, start: start))
        }
        return result
    }

    // Names come from ~/.aws/config. Keep them to one short printable line.
    private static func clean(_ text: String) -> String {
        let scalars = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
        let trimmed = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return trimmed.count > 64 ? String(trimmed.prefix(63)) + "…" : trimmed
    }

    static func phase(_ signIn: SignIn, now: Double) -> Phase {
        switch signIn.state {
        case "signingIn": return .signingIn
        case "signedIn":
            guard let end = signIn.expectedEnd else { return .signedIn }
            let remaining = end - now
            if remaining > 0 { return .active(max(1, Int(min(remaining, 4_000_000_000).rounded(.up)))) }
            return signIn.endIsEstimate ? .lapsed : .ended
        case "signedOut":
            // A sign-in the user had here has ended, however long ago. One
            // never used on this Mac is only an offer.
            return AWSSignInNeed.needsSignIn(signIn, now: now) ? .ended : .never
        default: return .unknown
        }
    }

    // Whether the footer title asks about a sign-in that needs a sign-in. A
    // session left signed out for more than a day is one the user is not
    // using now, and it must not displace a live countdown. It still counts.
    static func nags(_ signIn: SignIn, _ phase: Phase, now: Double) -> Bool {
        guard phase == .ended || phase == .lapsed else { return false }
        guard signIn.state == "signedOut" else { return true }
        let last = signIn.endedAt ?? [signIn.expectedEnd, signIn.signedInAt].compactMap({ $0 }).max() ?? now
        return now - last <= reminderWindow
    }

    // The wording of a sign-in's one button. The popover row and the reminder
    // notification both use it, so they cannot disagree.
    static func actionTitle(_ phase: Phase) -> String {
        switch phase {
        case .signingIn: return "Cancel"
        case .active, .signedIn: return "Reauthenticate"
        default: return "Sign In"
        }
    }

    // The profiles behind a problem title, for the popover: name and what is
    // wrong. Sign-in needs are left out, since the rows above already say them.
    static func profileProblems(_ snapshot: [String: Any], title: String, now: Date) -> [[String: String]] {
        let catalog = snapshot["catalog"] as? [String: Any] ?? [:]
        let sources = Set(catalog["sources"] as? [String] ?? [])
        var problems: [[String: String]] = []
        for row in AWSProfilePresentation.rows(catalog: catalog) {
            guard row.hasLocalProfile || row.isInstalled, row.sourceCheck.state != "signInRequired" else { continue }
            let state = row.rowState(isSource: sources.contains(row.id), sourceStatus: nil, isSigningIn: false, now: now)
            let blocked = row.sourceCheck.state == "accessDenied" || row.sourceCheck.state == "checkFailed" || row.sourceCheck.state == "networkUnavailable"
            guard state.needsAttention || blocked else { continue }
            let text = state.needsAttention ? state.availabilityText : row.sourceCheck.guidance
            guard !text.lowercased().contains("sign") else { continue }
            problems.append(["name": clean(row.name), "detail": text])
        }
        if problems.isEmpty {
            // The catalog did not say which. Say what the footer says.
            let text = title.hasPrefix("AWS · ") ? String(title.dropFirst(6)) : title
            problems.append(["name": "", "detail": text])
        }
        return problems
    }

    // MARK: Wording

    // Minutes above ten minutes, minutes and seconds below.
    static func countdown(_ seconds: Int) -> String {
        if seconds <= secondsModeLimit { return "\(seconds / 60):" + String(format: "%02d", seconds % 60) }
        return compact(minutes: (seconds + 59) / 60)
    }

    static func compact(minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        if hours >= 48 { return "\(hours / 24)d" }
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    // The quiet form: whole hours, to the nearest, or whole days.
    static func quiet(_ seconds: Int) -> String {
        let hours = (seconds + 1800) / 3600
        return hours >= 48 ? "\(hours / 24)d" : "\(max(1, hours))h"
    }

    // Whole seconds remaining at which the quiet form next differs. It never
    // waits past the start of the last hour, where the title changes form.
    static func nextQuietChange(_ seconds: Int) -> Int {
        let hours = (seconds + 1800) / 3600
        let boundary = hours >= 48 ? (hours / 24) * 86400 - 1801 : hours * 3600 - 1801
        return max(quietSeconds, boundary)
    }

    static func phaseName(_ phase: Phase) -> String {
        switch phase {
        case .signingIn: return "signingIn"
        case .active: return "active"
        case .signedIn: return "signedIn"
        case .lapsed: return "lapsed"
        case .ended: return "ended"
        case .never: return "never"
        case .unknown: return "unknown"
        }
    }

    // The one state line of a popover row. The popover redraws while it is
    // open, so the last ten minutes count in seconds.
    static func rowLine(_ signIn: SignIn, _ phase: Phase, now: Date) -> String {
        switch phase {
        case .signingIn: return "Signing in…"
        case .active(let seconds):
            guard let end = signIn.expectedEnd else { return "Signed in" }
            let left = seconds <= secondsModeLimit ? countdown(seconds) : AWSSessionPresentation.remaining(Double(seconds))
            return left + " left · " + until(signIn, end, now: now)
        case .signedIn: return "Signed in"
        case .lapsed:
            return signIn.expectedEnd.map { "May have ended · about " + AWSSessionPresentation.moment($0, now: now) } ?? "May have ended"
        case .ended:
            if let end = signIn.endedAt ?? (signIn.state == "signedIn" ? signIn.expectedEnd : nil) {
                return "Signed out · ended " + AWSSessionPresentation.moment(end, now: now)
            }
            return "Signed out"
        case .never: return "Not signed in"
        case .unknown: return "Status unknown"
        }
    }

    // Whole seconds remaining at which the countdown text next differs.
    static func nextChange(_ seconds: Int) -> Int {
        if seconds <= secondsModeLimit { return seconds - 1 }
        let minutes = (seconds + 59) / 60
        if minutes / 60 >= 48 { return ((minutes / 1440) * 1440 - 1) * 60 }
        return (minutes - 1) * 60
    }

    static func spokenDuration(_ seconds: Int) -> String {
        func unit(_ count: Int, _ name: String) -> String { count == 1 ? "1 " + name : "\(count) " + name + "s" }
        if seconds <= secondsModeLimit {
            let minutes = seconds / 60, rest = seconds % 60
            if minutes == 0 { return unit(rest, "second") }
            return rest == 0 ? unit(minutes, "minute") : unit(minutes, "minute") + " " + unit(rest, "second")
        }
        let minutes = (seconds + 59) / 60, hours = minutes / 60, rest = minutes % 60
        if hours >= 48 { return unit(hours / 24, "day") }
        if hours == 0 { return unit(rest, "minute") }
        return rest == 0 ? unit(hours, "hour") : unit(hours, "hour") + " " + unit(rest, "minute")
    }

    private static func until(_ signIn: SignIn, _ end: Double, now: Date) -> String {
        (signIn.endIsEstimate ? "until about " : "until ") + AWSSessionPresentation.moment(end, now: now)
    }

    // One tooltip sentence about the sign-in the footer is showing.
    static func sentence(_ signIn: SignIn, _ phase: Phase, now: Date) -> String {
        let name = signIn.title
        switch phase {
        case .signingIn: return name + ": finish signing in in your browser."
        case .active(let seconds):
            guard let end = signIn.expectedEnd else { return name + ": signed in." }
            return name + ": signed in, " + AWSSessionPresentation.remaining(Double(seconds)) + " left, " + until(signIn, end, now: now) + "."
        case .signedIn: return name + ": signed in. The end time is shown after your next sign-in."
        case .lapsed:
            let expected = signIn.expectedEnd.map { " It was expected to end about " + AWSSessionPresentation.moment($0, now: now) + "." } ?? ""
            return name + ": the session may have ended." + expected + " Sign in to keep working."
        case .ended:
            if let end = signIn.endedAt ?? (signIn.state == "signedIn" ? signIn.expectedEnd : nil) {
                return name + ": signed out. The session ended " + AWSSessionPresentation.moment(end, now: now) + ". Sign in to renew it."
            }
            return name + ": signed out. Sign in to renew it."
        case .never: return name + ": not signed in."
        case .unknown: return name + ": sign-in status unknown."
        }
    }
}

// Sign In to All: the service runs one browser sign-in at a time, so this
// starts each sign-in that needs it in turn. It is driven only by footer
// presentations and the clock, which keeps it testable without a service.
//
// There is one run for this Mac (`shared`), whoever starts it: the footer
// popover, the app menu or the Accounts page. Each of them shows the same
// run, in the same order, and any of them may move it on.
@objc(TDBAWSSignInChain)
public final class TDBAWSSignInChain: NSObject {
    @objc public static let shared = TDBAWSSignInChain()
    /// Posted, with the chain as its object, whenever the run starts, moves
    /// to another sign-in or ends.
    @objc public static let didChangeNotification = Notification.Name("TDBAWSSignInChainDidChange")
    /// Who started the run. Only the owner ends it for its own reasons, such
    /// as its tab no longer being on this Mac.
    @objc public weak var owner: AnyObject?
    /// How many sign-ins the run began with, and which one it is on (from 1).
    @objc public private(set) var total = 0
    @objc public var position: Int { current == nil ? 0 : max(1, total - queue.count) }
    private func changed() { NotificationCenter.default.post(name: Self.didChangeNotification, object: self) }

    // How long a started sign-in may go unseen before the chain moves on.
    static let startTimeout: Double = 20

    private var queue: [String] = []
    private var current: String?
    private var startedAt = 0.0
    private var seen = false

    @objc public var isRunning: Bool { current != nil || !queue.isEmpty }
    /// Sign-ins that are still waiting for their turn, in order.
    @objc public var waitingIDs: [String] { queue }
    /// The sign-in the chain started last and is waiting on, or "".
    @objc public var currentID: String { current ?? "" }

    private static func rows(_ footer: NSDictionary) -> [[String: Any]] { (footer as? [String: Any])?["rows"] as? [[String: Any]] ?? [] }

    /// Queues every sign-in that needs a sign-in, in the order shown.
    @objc(beginWithFooter:) public func begin(_ footer: NSDictionary) {
        reset()
        queue = Self.rows(footer).filter { $0["needsSignIn"] as? Bool == true }.compactMap { $0["id"] as? String }
        total = queue.count
        changed()
    }

    /// The sign-in the run is on was refused: the next advance moves on.
    @objc public func skipCurrent() {
        guard current != nil else { return }
        current = nil; seen = false
        if queue.isEmpty { total = 0; owner = nil }
        changed()
    }

    /// Stops the chain. A sign-in already open in the browser is not touched.
    @objc public func cancel() {
        let ran = isRunning
        reset()
        if ran { changed() }
    }

    private func reset() { queue = []; current = nil; seen = false; startedAt = 0; total = 0; owner = nil }

    /// Call with every new presentation. Returns the next request to send,
    /// `{operation, payload, signIn}`, or nil when there is nothing to do yet.
    @objc(advanceWithFooter:now:) public func advance(_ footer: NSDictionary, now: Date) -> NSDictionary? {
        guard isRunning else { return nil }
        let rows = Self.rows(footer)
        // A footer without rows is a status gap, not an answer. Wait.
        guard !rows.isEmpty else { return nil }
        func row(_ id: String) -> [String: Any]? { rows.first { $0["id"] as? String == id } }
        let clock = now.timeIntervalSince1970
        if let id = current {
            let phase = row(id)?["phase"] as? String
            if phase == "signingIn" { seen = true; return nil }
            // Not seen signing in yet: give the service a moment, unless the
            // sign-in is already done or gone.
            let pending = phase != nil && row(id)?["needsSignIn"] as? Bool == true
            if !seen && pending && clock - startedAt < Self.startTimeout && clock >= startedAt { return nil }
            current = nil; seen = false
            if queue.isEmpty { total = 0; owner = nil }
            changed()
        }
        // Another sign-in is open in the browser. The service would refuse a second.
        guard !rows.contains(where: { $0["phase"] as? String == "signingIn" }) else { return nil }
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard let next = row(id), next["needsSignIn"] as? Bool == true, let payload = next["start"] as? [String: Any], !payload.isEmpty else { continue }
            current = id; startedAt = clock; seen = false
            changed()
            return ["operation": TDBAWSFooterPresentation.startOperation, "payload": payload, "signIn": id] as NSDictionary
        }
        // Nothing left that still needs a sign-in.
        total = 0; owner = nil; changed()
        return nil
    }
}

// The one rule for "this sign-in needs a sign-in". The footer title, the
// popover's rows, order and Sign In to All, the menu command and the reminders
// all ask here. The Accounts page's Sign In to All bar takes its count from
// the same footer presentation, so the numbers they show agree.
//
// A sign-in needs a sign-in when it was signed in on this Mac before and is
// not signed in now: signed out, of unknown state, or past its expected end,
// however long ago. Profiles on this Mac still depend on it. A sign-in never
// used on this Mac is only an offer, and one in progress is being dealt with.
enum AWSSignInNeed {
    static func needsSignIn(state: String, signedInAt: Double?, expectedEnd: Double?, endedAt: Double?, now: Double) -> Bool {
        switch state {
        case "signingIn": return false
        case "signedIn": return expectedEnd.map { $0 <= now } ?? false
        default: return signedInAt != nil || endedAt != nil
        }
    }

    static func needsSignIn(_ signIn: TDBAWSFooterPresentation.SignIn, now: Double) -> Bool {
        needsSignIn(state: signIn.state, signedInAt: signIn.signedInAt, expectedEnd: signIn.expectedEnd, endedAt: signIn.endedAt, now: now)
    }
}
