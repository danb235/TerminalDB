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
        // The service summary also covers profile checks. A problem there that
        // signing in cannot fix must stay visible.
        let lowered = base.title.lowercased()
        let problem = base.ready && base.attention && !lowered.contains("sign-in") && !lowered.contains("sign in")

        // The same statement at several widths, richest first. The status bar
        // draws the first that fits. A form that leaves a sign-in out says how
        // many with "+N", a name always keeps its time, and a long name is
        // shortened in the middle before a sign-in is dropped.
        var title = base.title, compact = base.title, short = base.title, attention = base.attention
        var titles: [String] = []
        var precise: [Int] = []     // sign-ins whose countdown the title shows
        func state(_ index: Int) -> String {
            switch phases[index] {
            case .ended: return "Sign in"
            case .lapsed: return "may have ended"
            case .active(let left): return countdown(left)
            default: return "signed in"
            }
        }
        func segment(_ index: Int, _ limit: Int) -> String { middle(signIns[index].title, limit) + " " + state(index) }
        if signingIn {
            title = "AWS · Signing in…"; compact = title; short = title; attention = problem
        } else if let first = shown.first {
            let rest = shown.count - 1
            let more = rest > 0 ? " · +\(rest)" : ""
            // The most pressing sign-in alone, without its name.
            let bare: String
            switch phases[first] {
            case .ended: bare = "AWS · Sign in"; attention = true
            case .lapsed: bare = "AWS · Session may have ended"; attention = true
            case .active(let left): bare = "AWS · " + countdown(left); attention = attention || left <= attentionSeconds
            default: bare = "AWS · Signed in"
            }
            func named(_ limit: Int) -> String {
                if rest == 0 {
                    // The only sign-in with something to say. Its name matters
                    // when other sign-ins exist.
                    guard several else { return bare }
                    switch phases[first] {
                    case .ended: return "AWS · Sign in to " + middle(signIns[first].title, limit)
                    case .lapsed: return "AWS · " + middle(signIns[first].title, limit) + " may have ended"
                    case .active: return "AWS · " + segment(first, limit)
                    default: return bare
                    }
                }
                return "AWS · " + segment(first, limit) + more
            }
            func full(_ limit: Int) -> String {
                rest == 1 ? "AWS · " + segment(first, limit) + " · " + segment(shown[1], limit) : named(limit)
            }
            title = full(Int.max); compact = named(Int.max); short = bare + more
            for form in nameLimits.map(full) + nameLimits.map(named) + [short, bare] where !titles.contains(form) { titles.append(form) }
            precise = rest == 1 ? shown : [first]
            if problem {
                // Keep the problem in the footer. The sign-in state moves to
                // the tooltip, the spoken value and the menu.
                title = base.title; compact = base.title; short = base.title; attention = true
                titles = []; precise = []
            }
        }
        if titles.isEmpty { titles = [title] }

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
        if order.count > 8 { sentences.append("\(order.count - 8) more in the menu.") }
        if estimated { sentences.append(estimateNote) }
        if !base.detail.isEmpty { sentences.append(base.detail) }
        var spoken = phrases.joined(separator: ". ")
        if problem || shown.isEmpty && !signingIn { spoken = spokenTitle(base.title) + ". " + spoken }

        // The next moment at which anything described here changes by time
        // alone: a sign-in reaching its end, a minute passing for the tooltip,
        // or a second passing for a countdown the title shows in seconds.
        var refresh = 0.0
        func consider(_ wait: Double) { if wait > 0, refresh == 0 || wait < refresh { refresh = wait } }
        for index in active {
            guard let left = seconds(index), let end = signIns[index].expectedEnd else { continue }
            let remaining = end - clock
            consider(remaining)
            consider(remaining - Double(left <= secondsModeLimit ? ((left + 59) / 60 - 1) * 60 : nextChange(left)))
            if precise.contains(index) { consider(remaining - Double(nextChange(left))) }
        }

        var items: [[String: Any]] = []
        for (index, signIn) in signIns.enumerated() {
            if index > 0 { items.append(["kind": "separator", "title": "", "enabled": false, "operation": "", "payload": [String: Any]()]) }
            items.append(["kind": "info", "title": signIn.title + " · " + rowState(signIn, phases[index], now: now),
                          "enabled": false, "operation": "", "payload": [String: Any](), "signIn": signIn.id])
            guard local else { continue }
            if phases[index] == .signingIn {
                // Naming the attempt keeps a late click from cancelling a newer sign-in.
                items.append(["kind": "action", "title": "Cancel Sign-In", "enabled": true, "operation": cancelOperation,
                              "payload": attempt.map { ["signInAttempt": $0] } ?? [String: Any](), "signIn": signIn.id, "hint": "Cancel the sign-in for " + signIn.title])
                continue
            }
            guard !signIn.start.isEmpty else { continue }
            var reauthenticate = false
            switch phases[index] {
            case .active, .signedIn: reauthenticate = true
            default: break
            }
            var payload = signIn.start
            if reauthenticate && signIn.canRestart { payload["restart"] = true }
            items.append(["kind": "action", "title": reauthenticate ? "Reauthenticate" : "Sign In", "enabled": !signingIn,
                          "operation": startOperation, "payload": payload, "signIn": signIn.id,
                          "hint": (reauthenticate ? "Reauthenticate " : "Sign in to ") + signIn.title])
        }
        return ["title": title, "compactTitle": compact, "shortTitle": short, "titles": titles, "attention": attention,
                "detail": sentences.joined(separator: " "), "spoken": spoken,
                "refreshAfter": refresh, "items": items, "hasSignIns": true]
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
        let result: [String: Any] = ["title": title, "compactTitle": title, "shortTitle": title, "titles": [title], "attention": attention, "detail": detail,
                                     "spoken": spokenTitle(title), "refreshAfter": 0.0,
                                     "items": [[String: Any]](), "hasSignIns": false]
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
            // Only a session the user had here is worth a reminder, and only
            // for a day. A sign-in left signed out for longer is one the user
            // is not using, and it must not displace a live countdown.
            guard signIn.endedAt != nil || signIn.signedInAt != nil else { return .never }
            let last = signIn.endedAt ?? [signIn.expectedEnd, signIn.signedInAt].compactMap({ $0 }).max() ?? now
            return now - last <= reminderWindow ? .ended : .never
        default: return .unknown
        }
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

    // The state half of a menu row. A menu does not redraw while it is open,
    // so it never shows seconds.
    static func rowState(_ signIn: SignIn, _ phase: Phase, now: Date) -> String {
        switch phase {
        case .signingIn: return "Signing in, finish in your browser"
        case .active(let seconds):
            guard let end = signIn.expectedEnd else { return "Signed in" }
            return compact(minutes: (seconds + 59) / 60) + " left, " + until(signIn, end, now: now)
        case .signedIn: return "Signed in"
        case .lapsed:
            return signIn.expectedEnd.map { "May have ended, expected about " + AWSSessionPresentation.moment($0, now: now) } ?? "May have ended"
        case .ended:
            if let end = signIn.endedAt ?? (signIn.state == "signedIn" ? signIn.expectedEnd : nil) {
                return "Signed out, ended " + AWSSessionPresentation.moment(end, now: now)
            }
            return "Signed out"
        case .never: return "Not signed in"
        case .unknown: return "Status unknown"
        }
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
