import Foundation

// Fixtures are shaped exactly as the aws.status reply: a state, a summary and
// catalog.signIns. Nothing here reads AWS configuration or a real session.
@objc(TDBAWSFooterPresentationTests)
public final class TDBAWSFooterPresentationTests: NSObject {
    @objc public static func run() -> Bool {
        do {
            let checks = try checks()
            print("AWS footer presentation checks: \(checks) passed")
            return true
        } catch {
            FileHandle.standardError.write(Data(("FAIL AWS footer presentation: " + error.localizedDescription + "\n").utf8))
            return false
        }
    }

    static func checks() throws -> Int {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ name: String) throws {
            guard value() else { throw PeerFailure(name + " (after \(checks) checks)") }
            checks += 1
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = now.timeIntervalSince1970
        let readySummary: [String: Any] = ["title": "AWS · 6 ready", "state": "ready", "readyCount": 6, "attentionCount": 0,
                                           "configuredCount": 6, "detail": "6 of 6 configured profiles ready."]
        func summary(_ title: String, attention: Int = 1) -> [String: Any] {
            ["title": title, "state": attention > 0 ? "attention" : "ready", "readyCount": 5, "attentionCount": attention,
             "configuredCount": 6, "detail": "5 of 6 configured profiles ready. 1 need attention. Open AWS for details."]
        }
        func sso(_ name: String = "company-sso", state: String = "signedIn", left: Double? = nil, signedIn: Bool = true,
                 ended: Double? = nil, estimate: Bool = true, restart: Bool = true) -> [String: Any] {
            var value: [String: Any] = ["id": String(repeating: "a", count: 56) + name.prefix(8), "kind": "sso", "name": name,
                "detail": "example.awsapps.com", "startURL": "https://example.awsapps.com/start", "region": "us-east-1",
                "profileIds": ["one", "two"], "state": state, "endIsEstimate": estimate, "duration": 28800.0,
                "durationSource": "default", "canRestart": restart, "canConfigure": true, "editable": true,
                "start": ["ssoSession": name]]
            if signedIn { value["signedInAt"] = clock - 3600 }
            if let left { value["expectedEnd"] = clock + left }
            if let ended { value["endedAt"] = clock + ended }
            return value
        }
        func console(state: String = "signedIn", left: Double? = nil, signedIn: Bool = true) -> [String: Any] {
            var value: [String: Any] = ["id": "console-profile-id", "kind": "console", "name": "console-admin", "detail": "admin",
                "startURL": "", "region": "", "profileIds": ["console-profile-id"], "state": state, "endIsEstimate": false,
                "canRestart": false, "canConfigure": false, "editable": true, "start": ["profileId": "console-profile-id"]]
            if signedIn { value["signedInAt"] = clock - 600 }
            if let left { value["expectedEnd"] = clock + left }
            return value
        }
        func footer(_ signIns: Any?, state: String = "ready", summary: [String: Any]? = nil, local: Bool = true,
                    at time: Date? = nil) -> [String: Any] {
            var snapshot: [String: Any] = ["state": state, "stale": state != "ready", "summary": summary ?? readySummary]
            if let signIns { snapshot["catalog"] = ["signIns": signIns, "profiles": [[String: Any]]()] }
            return TDBAWSFooterPresentation.footer(for: snapshot as NSDictionary, local: local, now: time ?? now) as? [String: Any] ?? [:]
        }
        func title(_ value: [String: Any]) -> String { value["title"] as? String ?? "" }
        func detail(_ value: [String: Any]) -> String { value["detail"] as? String ?? "" }
        func attention(_ value: [String: Any]) -> Bool { value["attention"] as? Bool == true }
        func refresh(_ value: [String: Any]) -> Double { value["refreshAfter"] as? Double ?? -1 }
        // The popover's rows: one per sign-in, with a state line and at most one button.
        func rows(_ value: [String: Any]) -> [[String: Any]] { value["rows"] as? [[String: Any]] ?? [] }
        func actions(_ value: [String: Any]) -> [[String: Any]] {
            rows(value).compactMap { row in
                guard var action = row["action"] as? [String: Any] else { return nil }
                action["signIn"] = row["id"]
                return action
            }
        }
        func infos(_ value: [String: Any]) -> [String] { rows(value).map { ($0["title"] as? String ?? "") + " · " + ($0["state"] as? String ?? "") } }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }

        // Without sign-ins, or with a non-current envelope, nothing changes.
        var value = footer(nil)
        try check(title(value) == "AWS · 6 ready" && detail(value) == "6 of 6 configured profiles ready." && !attention(value), "summary title without a catalog")
        try check(rows(value).isEmpty && refresh(value) == 0 && value["hasSignIns"] as? Bool == false, "no rows without sign-ins")
        value = footer([[String: Any]]())
        try check(title(value) == "AWS · 6 ready" && rows(value).isEmpty, "empty sign-in list keeps the summary")
        value = footer(nil, summary: summary("AWS · Sign-in needed"))
        try check(title(value) == "AWS · Sign-in needed" && attention(value), "summary attention is kept")
        let live = [sso(left: 3 * 3600 + 12 * 60)]
        value = footer(live, state: "loading")
        try check(title(value) == "AWS · Checking…" && detail(value) == "Waiting for AWS profile status." && rows(value).isEmpty && refresh(value) == 0, "loading hides sign-ins")
        value = footer(live, state: "stale")
        // Each service change marks status stale briefly. The countdown stays.
        try check(title(value) == "AWS · 3h" && !attention(value) && !rows(value).isEmpty, "a refreshing status keeps the countdown")
        value = footer(live, state: "stale", summary: summary("AWS · Access denied"))
        try check(title(value) == "AWS · 3h", "a summary that is not current is not shown as a problem")
        value = footer([[String: Any]](), state: "stale")
        try check(title(value) == "AWS · Updating…" && detail(value).contains("out of date") && rows(value).isEmpty, "stale without sign-ins is unchanged")
        value = footer(live, state: "unavailable")
        try check(title(value) == "AWS · Unavailable" && !attention(value) && rows(value).isEmpty, "unavailable hides sign-ins")
        value = footer(live, state: "unavailable", summary: ["title": "AWS · Reconnecting", "state": "disconnected", "detail": "Waiting for the execution Mac."])
        try check(title(value) == "AWS · Reconnecting" && detail(value) == "Waiting for the execution Mac." && rows(value).isEmpty, "connection override survives")
        value = footer(live, state: "unavailable", summary: ["title": "Update needed", "state": "unavailable"])
        try check(title(value) == "AWS · Update needed" && detail(value).isEmpty, "summary titles gain the AWS prefix")
        value = TDBAWSFooterPresentation.footer(for: [:], local: true, now: now) as? [String: Any] ?? [:]
        try check(title(value) == "AWS · Checking…" && value["spoken"] as? String == "Checking", "an empty snapshot is loading")

        // The quiet footer: healthy sign-ins show the soonest end in whole
        // hours, with no name, and change only when that number does.
        func titles(_ value: [String: Any]) -> [String] { value["titles"] as? [String] ?? [] }
        func rowsRefresh(_ value: [String: Any]) -> Double { value["rowsRefreshAfter"] as? Double ?? -1 }
        value = footer(live)
        try check(title(value) == "AWS · 3h" && titles(value) == ["AWS · 3h"] && !attention(value), "a healthy sign-in is quiet")
        try check(value["spoken"] as? String == "3 hours 12 minutes left", "the spoken value keeps the detail")
        try check(detail(value).hasPrefix("company-sso: signed in, 3 h 12 min left, until about ") &&
                  detail(value).contains(TDBAWSFooterPresentation.estimateNote) && detail(value).hasSuffix("6 of 6 configured profiles ready."), "the tooltip keeps the detail and names the estimate")
        try check(near(refresh(value), 2521) && near(rowsRefresh(value), 60), "the quiet title waits for its hour to change")
        try check(infos(value).count == 1 && infos(value)[0].hasPrefix("company-sso · 3 h 12 min left · until about "), "row wording")
        value = footer([sso(left: 3 * 3600 + 30 * 60)])
        try check(title(value) == "AWS · 4h" && near(refresh(value), 1), "hours round to the nearest")
        value = footer([sso(left: 3 * 3600 + 30 * 60 - 1)])
        try check(title(value) == "AWS · 3h", "just under the half hour rounds down")
        value = footer([sso(left: 8 * 3600 - 60)])
        try check(title(value) == "AWS · 8h" && near(refresh(value), 1741), "7 h 59 min reads as 8h")
        value = footer([sso(left: 5 * 86400 + 3600)])
        try check(title(value) == "AWS · 5d" && near(refresh(value), 5401) && value["spoken"] as? String == "5 days left", "long sessions count days")
        value = footer([sso(left: 48 * 3600)])
        try check(title(value) == "AWS · 2d" && near(refresh(value), 1801), "two days is the smallest day count")
        value = footer([sso(left: 48 * 3600 - 1801)])
        try check(title(value) == "AWS · 47h", "below two days counts hours")
        value = footer([sso(left: 3660)])
        try check(title(value) == "AWS · 1h" && !attention(value) && near(refresh(value), 60), "61 minutes is still quiet, until the last hour starts")
        value = footer([sso()])
        try check(title(value) == "AWS · Signed in" && !attention(value) && refresh(value) == 0 && infos(value) == ["company-sso · Signed in"], "signed in without an end")
        try check(actions(value)[0]["title"] as? String == "Reauthenticate", "signed in offers Reauthenticate")

        // The last hour: the sign-in is named and counts down.
        value = footer([sso(left: 3600)])
        try check(title(value) == "AWS · company-sso 1h" && titles(value) == ["AWS · company-sso 1h", "AWS · 1h"] && !attention(value) && near(refresh(value), 60), "the last hour names the sign-in")
        value = footer([sso(left: 42 * 60)])
        try check(title(value) == "AWS · company-sso 42m" && !attention(value) && value["spoken"] as? String == "42 minutes left", "42 minutes left")
        value = footer([sso(left: 42 * 60 - 47.5)])
        try check(title(value) == "AWS · company-sso 42m" && near(refresh(value), 12.5), "minutes round up and refresh at the boundary")
        value = footer([sso(left: 1800.5)])
        try check(title(value) == "AWS · company-sso 31m" && !attention(value) && near(refresh(value), 0.5), "just above thirty minutes")
        value = footer([sso(left: 1800)])
        try check(title(value) == "AWS · company-sso 30m" && attention(value) && near(refresh(value), 60), "thirty minutes needs attention")
        value = footer([sso(left: 1799)])
        try check(title(value) == "AWS · company-sso 30m" && attention(value) && near(refresh(value), 59), "inside thirty minutes")
        value = footer([sso(left: 600.25)])
        try check(title(value) == "AWS · company-sso 11m" && near(refresh(value), 0.25), "just above ten minutes")
        value = footer([sso(left: 600)])
        try check(title(value) == "AWS · company-sso 10:00" && near(refresh(value), 1) && value["spoken"] as? String == "10 minutes left", "ten minutes shows seconds")
        value = footer([sso(left: 581)])
        try check(title(value) == "AWS · company-sso 9:41" && attention(value) && near(refresh(value), 1) && value["spoken"] as? String == "9 minutes 41 seconds left", "minutes and seconds")
        try check(titles(value) == ["AWS · company-sso 9:41", "AWS · 9:41"], "the countdown survives a narrow bar")
        value = footer([sso(left: 580.4)])
        try check(title(value) == "AWS · company-sso 9:41" && near(refresh(value), 0.4), "seconds round up")
        try check(infos(value)[0].hasPrefix("company-sso · 9:41 left · until about "), "the open row counts seconds too")
        value = footer([sso(left: 59)])
        try check(title(value) == "AWS · company-sso 0:59" && value["spoken"] as? String == "59 seconds left", "the last minute")
        value = footer([sso(left: 0.5)])
        try check(title(value) == "AWS · company-sso 0:01" && near(refresh(value), 0.5) && value["spoken"] as? String == "1 second left", "the last second ends on time")
        value = footer([console(left: 3600)])
        try check(title(value) == "AWS · console-admin 1h" && !detail(value).contains(TDBAWSFooterPresentation.estimateNote) &&
                  detail(value).contains("until ") && !detail(value).contains("until about"), "a real end time is not called an estimate")
        try check(!infos(value)[0].contains("about"), "a real end time in its row is not called an estimate")

        // Ended: ask for the sign-in by name, in the attention color.
        value = footer([sso(left: 0)])
        try check(title(value) == "AWS · company-sso may have ended" && titles(value).last == "AWS · Session may have ended" && attention(value) && refresh(value) == 0, "passed estimate")
        try check(detail(value).contains("may have ended") && detail(value).contains(TDBAWSFooterPresentation.estimateNote), "passed estimate tooltip")
        try check(actions(value).count == 1 && actions(value)[0]["title"] as? String == "Sign In" &&
                  (actions(value)[0]["payload"] as? [String: Any])?["restart"] == nil, "passed estimate offers a plain sign-in")
        try check(infos(value)[0].hasPrefix("company-sso · May have ended · about "), "passed estimate row")
        value = footer([console(left: -5)])
        try check(title(value) == "AWS · Sign in to console-admin" && attention(value) && !detail(value).contains(TDBAWSFooterPresentation.estimateNote), "a real end that passed asks for sign-in")
        value = footer([sso(state: "signedOut", ended: -120)])
        try check(title(value) == "AWS · Sign in to company-sso" && titles(value) == ["AWS · Sign in to company-sso", "AWS · Sign in"] && attention(value) &&
                  value["spoken"] as? String == "Sign-in needed", "ended sign-in")
        try check(near(refresh(value), 86400 - 120 + 1), "the reminder for an ended sign-in lapses after a day")
        try check(infos(value)[0].hasPrefix("company-sso · Signed out · ended ") && actions(value)[0]["title"] as? String == "Sign In", "ended sign-in rows")
        value = footer([sso(state: "signedOut")])
        try check(title(value) == "AWS · Sign in to company-sso" && infos(value) == ["company-sso · Signed out"], "signed out after a sign-in without an end time")

        // Nothing signed in and nothing ended recently: an invitation.
        value = footer([sso(state: "signedOut", signedIn: false)])
        try check(title(value) == "AWS · Sign in" && titles(value) == ["AWS · Sign in"] && !attention(value) && infos(value) == ["company-sso · Not signed in"] &&
                  actions(value)[0]["title"] as? String == "Sign In" && refresh(value) == 0, "never signed in is a plain invitation")
        value = footer([sso(state: "signedOut", signedIn: false)], summary: ["title": "AWS · Sign in", "state": "ready", "attentionCount": 0,
                        "detail": "Not signed in to AWS on this workstation. Click to sign in."])
        try check(title(value) == "AWS · Sign in" && !attention(value) && detail(value).hasSuffix("Click to sign in."), "the service's own invitation reads the same")
        value = footer([sso(state: "signedOut", signedIn: false)], summary: summary("AWS · Sign-in needed"))
        try check(title(value) == "AWS · Sign in" && !attention(value), "an unused sign-in is never an alarm")
        value = footer([sso(state: "unknown", signedIn: false)])
        try check(title(value) == "AWS · Sign in" && infos(value) == ["company-sso · Status unknown"], "unknown does not nag")
        value = footer([sso(state: "surprising")])
        try check(title(value) == "AWS · Sign in" && infos(value) == ["company-sso · Status unknown"], "an unrecognised state is unknown")
        value = footer([sso("alpha-sso", state: "signedOut", signedIn: false, ended: -25 * 3600)])
        try check(title(value) == "AWS · Sign in" && !attention(value), "a sign-in that ended more than a day ago is an invitation again")

        // Several sign-ins. Healthy ones stay quiet and nameless.
        let pair = [sso("alpha-sso", left: 5 * 3600), console(left: 2 * 3600 + 60)]
        value = footer(pair)
        try check(title(value) == "AWS · 2h" && titles(value) == ["AWS · 2h"] && !attention(value), "two healthy sign-ins show the soonest only")
        try check(value["spoken"] as? String == "console-admin, 2 hours 1 minute left. alpha-sso, 5 hours left" && near(refresh(value), 1861), "every sign-in is spoken")
        try check(detail(value).hasPrefix("console-admin: signed in, 2 h 1 min left, until ") && detail(value).contains(" alpha-sso: signed in, 5 h left, until about ") &&
                  detail(value).contains(TDBAWSFooterPresentation.estimateNote), "the tooltip describes every sign-in")
        try check(rows(value).map { $0["title"] as? String ?? "" } == ["console-admin", "alpha-sso"], "healthy rows are ordered by time left")
        try check(actions(value).allSatisfy { $0["title"] as? String == "Reauthenticate" && $0["enabled"] as? Bool == true }, "both can reauthenticate")
        var third = sso("zeta-sso", left: 9 * 3600 + 30); third["id"] = "third"
        value = footer([sso("alpha-sso", left: 5 * 3600 + 10), console(left: 2 * 3600 + 40), third])
        try check(title(value) == "AWS · 2h" && titles(value).count == 1, "three healthy sign-ins need no count")
        try check(value["spoken"] as? String == "console-admin, 2 hours 1 minute left. alpha-sso, 5 hours 1 minute left. zeta-sso, 9 hours 1 minute left" &&
                  detail(value).contains("zeta-sso: signed in, 9 h 1 min left"), "three sign-ins are all described")
        value = footer([sso("alpha-sso"), console(left: 2 * 3600)])
        try check(title(value) == "AWS · 2h", "a countdown leads a sign-in with no known end")

        // One sign-in in its last hour is named. Others in theirs are counted.
        value = footer([sso("alpha-sso", left: 3600 + 20), console(left: 581.5)])
        try check(title(value) == "AWS · console-admin 9:42" && titles(value) == ["AWS · console-admin 9:42", "AWS · 9:42"] && near(refresh(value), 0.5) &&
                  value["spoken"] as? String == "console-admin, 9 minutes 42 seconds left. alpha-sso, 1 hour 1 minute left", "a healthy sign-in is not counted")
        value = footer([sso("alpha-sso", left: 3600 + 0.25), console(left: 2400)])
        try check(title(value) == "AWS · console-admin 40m" && near(refresh(value), 0.25), "the title changes when another sign-in enters its last hour")
        value = footer([sso("alpha-sso", left: 2400), console(left: 581.5)])
        try check(title(value) == "AWS · console-admin 9:42 · +1" && titles(value) == ["AWS · console-admin 9:42 · +1", "AWS · 9:42 · +1", "AWS · 9:42"] && attention(value) &&
                  value["spoken"] as? String == "console-admin, 9 minutes 42 seconds left. alpha-sso, 40 minutes left", "a second sign-in in its last hour is counted")
        value = footer([sso("alpha-sso", left: 590.75), console(left: 581.5), third])
        try check(title(value) == "AWS · console-admin 9:42 · +1" && near(refresh(value), 0.5), "only the countdown shown ticks in seconds")
        value = footer([sso("alpha-sso"), console(left: 900)])
        try check(title(value) == "AWS · console-admin 15m" && attention(value) &&
                  value["spoken"] as? String == "console-admin, 15 minutes left. alpha-sso, signed in", "a sign-in with no known end is not counted")
        value = footer([sso("alpha-sso", left: 3600), console(state: "signedOut", signedIn: false)])
        try check(title(value) == "AWS · alpha-sso 1h" && titles(value) == ["AWS · alpha-sso 1h", "AWS · 1h"] &&
                  value["spoken"] as? String == "alpha-sso, 1 hour left. console-admin, not signed in", "a never used sign-in does not displace the countdown")

        // Ended sign-ins outrank a countdown.
        value = footer([sso("alpha-sso", left: 5 * 3600), console(state: "signedOut")])
        try check(title(value) == "AWS · Sign in to console-admin" && titles(value) == ["AWS · Sign in to console-admin", "AWS · Sign in"] && attention(value), "an ended sign-in outranks a healthy one")
        try check(near(refresh(value), 4 * 3600) && value["spoken"] as? String == "console-admin, sign-in needed. alpha-sso, 5 hours left", "the title changes when the healthy sign-in enters its last hour")
        value = footer([sso("alpha-sso", state: "signedOut", signedIn: false, ended: -25 * 3600), console(left: 3600)])
        try check(title(value) == "AWS · console-admin 1h" && !attention(value) && infos(value).count == 2, "an old ended sign-in stops nagging but stays listed")
        value = footer([sso("alpha-sso", state: "signedOut", signedIn: false, ended: -23 * 3600), console(left: 3600)])
        try check(attention(value) && title(value) == "AWS · Sign in to alpha-sso · +1" &&
                  titles(value) == ["AWS · Sign in to alpha-sso · +1", "AWS · Sign in · +1", "AWS · Sign in"], "a sign-in that ended within a day still asks, and counts one ending soon")
        value = footer([sso("alpha-sso", state: "signedOut", ended: -60), console(state: "signedOut")])
        try check(title(value) == "AWS · Sign in · 2" && titles(value) == ["AWS · Sign in · 2", "AWS · Sign in"] && attention(value) &&
                  value["spoken"] as? String == "alpha-sso, sign-in needed. console-admin, sign-in needed", "several ended sign-ins are counted")
        value = footer([sso("alpha-sso", left: -30), console(left: 3600)])
        try check(title(value) == "AWS · alpha-sso may have ended · +1" && titles(value).last == "AWS · Session may have ended" && attention(value), "a passed estimate outranks a countdown")
        value = footer([sso("alpha-sso", left: -30), console(state: "signedOut")])
        try check(title(value) == "AWS · Sign in · 2", "an ended and a possibly ended sign-in are counted together")
        third["state"] = "signedOut"
        value = footer([sso("alpha-sso", left: 5 * 3600), console(left: 2 * 3600), third])
        try check(title(value) == "AWS · Sign in to zeta-sso" && attention(value), "healthy sign-ins are not counted beside an ended one")
        third["signedInAt"] = nil
        value = footer([sso("alpha-sso", left: 5 * 3600), console(left: 2 * 3600), third])
        try check(title(value) == "AWS · 2h" && !attention(value), "a never used third sign-in changes nothing")

        // Attention forms at every width. A name is shortened before the
        // sign-in is dropped, and what is left out is counted.
        try check(titles(footer(nil)) == ["AWS · 6 ready"], "one statement needs one title")
        var second = sso("fixture-console-2", left: 50 * 60); second["id"] = "second"
        value = footer([sso("fixture-console", left: 40 * 60), second])
        try check(titles(value) == ["AWS · fixture-console 40m · +1", "AWS · fixtur…nsole 40m · +1", "AWS · 40m · +1", "AWS · 40m"], "two sign-ins ending soon at every width")
        try check(titles(value).dropLast().allSatisfy { $0.hasSuffix(" · +1") }, "only the last resort drops the count")
        var legacyHost = sso("", state: "signedOut", ended: -60); legacyHost["id"] = "legacy-host"; legacyHost["startURL"] = "https://fixture-legacy.awsapps.com/start"
        value = footer([sso("company-sso", left: 20 * 60), sso("fixture-console", left: 8 * 3600), second, legacyHost])
        try check(titles(value) == ["AWS · Sign in to fixture-legacy.awsapps.com · +2", "AWS · Sign in to fixture-…pps.com · +2", "AWS · Sign in to fixtur…s.com · +2",
                                    "AWS · Sign in · +2", "AWS · Sign in"], "an ended sign-in with a long name at every width")
        try check(titles(footer(live, summary: summary("AWS · Access denied"))) == ["AWS · Access denied"], "a problem has one title")
        try check(titles(footer([sso(state: "signingIn"), console(left: 3600)])) == ["AWS · Signing in…"], "signing in has one title")
        for form in titles(footer([sso(String(repeating: "n", count: 40), left: 1800), console(left: 2400)])) {
            try check(form.hasSuffix(" 30m · +1") || form == "AWS · 30m", "a name never appears without its time")
        }
        try check(TDBAWSFooterPresentation.middle("fixture-console-2", 12) == "fixtur…ole-2" && TDBAWSFooterPresentation.middle("short", 12) == "short" &&
                  TDBAWSFooterPresentation.middle("abcdefghij", 5) == "ab…ij" && TDBAWSFooterPresentation.middle("abcdef", 2) == "abcdef" &&
                  TDBAWSFooterPresentation.middle("abcdefghijklmno", 12).count == 12 && TDBAWSFooterPresentation.middle("abcdefghijklmn", 12).count == 14, "names are shortened in the middle")

        // The width choice: the first title that fits, else the shortest.
        func pick(_ widths: [Double], _ room: Double) -> Int {
            TDBAWSFooterPresentation.indexOfTitle(widths: widths.map { NSNumber(value: $0) }, fitting: room)
        }
        try check(pick([350, 240, 120, 90], 754) == 0 && pick([350, 240, 120, 90], 350) == 0, "the richest title is used when it fits")
        try check(pick([350, 240, 120, 90], 349.5) == 1 && pick([350, 240, 120, 90], 226) == 2, "the next title that fits is used")
        try check(pick([350, 240, 120, 90], 100) == 3 && pick([350, 240, 120, 90], 10) == 3 && pick([350, 240, 120, 90], 0) == 3, "the shortest is the last resort")
        try check(pick([], 500) == 0 && pick([80], 10) == 0 && pick([.nan, .infinity, 80], 100) == 2 && pick([120, 90], .nan) == 1, "odd widths never pick out of range")
        try check(pick([300, 310, 200], 305) == 0, "order decides, not size")

        // Signing in.
        value = footer([sso("alpha-sso", state: "signingIn"), console(left: 3600)])
        try check(title(value) == "AWS · Signing in…" && titles(value) == [title(value)] && !attention(value) &&
                  value["spoken"] as? String == "alpha-sso, signing in. console-admin, 1 hour left", "signing in title")
        try check(infos(value)[0] == "alpha-sso · Signing in…", "signing in row")
        var actionRows = actions(value)
        try check(actionRows.count == 2 && actionRows[0]["title"] as? String == "Cancel" && actionRows[0]["operation"] as? String == "aws.signIn.cancel" &&
                  actionRows[0]["enabled"] as? Bool == true && (actionRows[0]["payload"] as? [String: Any])?.isEmpty == true, "cancel row")
        try check(actionRows[1]["title"] as? String == "Reauthenticate" && actionRows[1]["enabled"] as? Bool == false, "other sign-ins wait for the running one")
        let attempt = "00000000-0000-4000-8000-000000000001"
        for (sent, expected) in [(attempt, attempt as String?), ("not-a-uuid", nil)] {
            let fenced = TDBAWSFooterPresentation.footer(for: ["state": "ready", "summary": readySummary,
                "catalog": ["signIns": [sso("alpha-sso", state: "signingIn")], "signInAttempt": sent]] as NSDictionary, local: true, now: now) as? [String: Any] ?? [:]
            try check((actions(fenced).first?["payload"] as? [String: Any])?["signInAttempt"] as? String == expected, "cancel names the running attempt only")
            try check(((rows(fenced).first?["action"] as? [String: Any])?["payload"] as? [String: Any])?["signInAttempt"] as? String == expected, "the popover's Cancel names the running attempt only")
        }
        let unshared = footer([["id": "legacy", "kind": "sso", "name": "", "startURL": "https://example.awsapps.com/start", "profileIds": ["p"], "state": "signedOut",
                         "signedInAt": clock - 9000, "endedAt": clock - 60, "start": ["profileId": "p", "enroll": false]]])
        try check((actions(unshared).first?["payload"] as? [String: Any])?["enroll"] as? Bool == false, "a sign-in that must not start sharing keeps its flag")
        try check((rows(unshared).first?["start"] as? [String: Any])?["enroll"] as? Bool == false && (rows(unshared).first?["start"] as? [String: Any])?.count == 2, "Sign In to All sends the catalog payload unchanged")
        try check(near(refresh(value), 3600) && near(rowsRefresh(value), 60), "while signing in only a session ending changes the title")
        value = footer([sso("alpha-sso", state: "signingIn"), console(state: "signedOut")])
        try check(title(value) == "AWS · Signing in…", "signing in outranks an ended sign-in")

        // Payloads.
        value = footer(pair)
        actionRows = Array(actions(value).reversed())     // alpha-sso, then console-admin
        var payload = actionRows[0]["payload"] as? [String: Any] ?? [:]
        try check(actionRows[0]["operation"] as? String == "aws.signIn.start" && payload.count == 2 &&
                  payload["ssoSession"] as? String == "alpha-sso" && payload["restart"] as? Bool == true, "restart is sent when the session can restart")
        payload = actionRows[1]["payload"] as? [String: Any] ?? [:]
        try check(payload.count == 1 && payload["profileId"] as? String == "console-profile-id", "no restart flag when the sign-in cannot restart")
        try check(actionRows[0]["hint"] as? String == "Reauthenticate alpha-sso" && actionRows[0]["signIn"] as? String == pair[0]["id"] as? String, "action rows name their sign-in")
        value = footer([sso(state: "signedOut", restart: true)])
        payload = actions(value)[0]["payload"] as? [String: Any] ?? [:]
        try check(payload.count == 1 && payload["ssoSession"] as? String == "company-sso", "Sign In never restarts")
        var extra = sso(left: 3600)
        extra["start"] = ["profileId": "p", "ssoSession": "", "descriptor": ["secret": "x"], "restart": false] as [String: Any]
        payload = actions(footer([extra]))[0]["payload"] as? [String: Any] ?? [:]
        try check(payload.count == 2 && payload["profileId"] as? String == "p" && payload["restart"] as? Bool == true, "only documented start keys are sent")

        // A remote execution Mac shows state but no sign-in actions.
        value = footer(pair, local: false)
        try check(title(value) == "AWS · 2h" && actions(value).isEmpty && infos(value).count == 2, "remote has no actions")
        try check(rows(value).count == 2 && rows(value).allSatisfy { $0["action"] == nil && $0["start"] == nil && $0["needsSignIn"] as? Bool == false } &&
                  value["signInAllCount"] as? Int == 0, "remote rows have no buttons")
        value = footer([sso(state: "signingIn")], local: false)
        try check(title(value) == "AWS · Signing in…" && actions(value).isEmpty && rows(value)[0]["action"] == nil, "remote cannot cancel")

        // A problem that signing in cannot fix stays in the footer.
        for problem in ["AWS · Access denied", "AWS · Connection issue", "AWS · Needs attention"] {
            value = footer(live, summary: summary(problem))
            try check(title(value) == problem && titles(value) == [problem] && attention(value), problem + " stays visible")
            try check(detail(value).hasPrefix("company-sso: signed in, 3 h 12 min left") && detail(value).contains("1 need attention"), problem + " keeps the countdown in the tooltip")
            try check(infos(value)[0].hasPrefix("company-sso · 3 h 12 min left") && actions(value).count == 1 && near(refresh(value), 7920), problem + " keeps the rows and waits for the last hour")
            try check((value["spoken"] as? String)?.hasSuffix(". 3 hours 12 minutes left") == true, problem + " is spoken with the countdown")
        }
        value = footer([sso(left: 581)], summary: summary("AWS · Access denied"))
        try check(title(value) == "AWS · company-sso 9:41" && titles(value) == ["AWS · company-sso 9:41", "AWS · 9:41"] && attention(value) && near(refresh(value), 1) &&
                  detail(value).contains("1 need attention"), "a sign-in in its last ten minutes outranks a profile problem")
        value = footer([sso(state: "signedOut")], summary: summary("AWS · Access denied"))
        try check(title(value) == "AWS · Sign in to company-sso" && attention(value) && detail(value).contains("signed out") && detail(value).contains("1 need attention") &&
                  actions(value)[0]["title"] as? String == "Sign In", "a sign-in that is needed outranks a profile problem")

        // Sign-in urgency against a profile problem, in every combination.
        let denied = summary("AWS · Access denied")
        func problems(_ value: [String: Any]) -> [[String: String]] { value["problems"] as? [[String: String]] ?? [] }
        value = footer([sso(left: 42 * 60)], summary: denied)
        try check(titles(value) == ["AWS · Access denied · 42m", "AWS · Access denied"] && attention(value) && near(refresh(value), 60), "a problem keeps the time of a sign-in in its last hour when it fits")
        try check(problems(value) == [["name": "", "detail": "Access denied"]] && problems(footer(live)).isEmpty, "the popover is told about the problem")
        value = footer([sso(left: 3600.5)], summary: denied)
        try check(titles(value) == ["AWS · Access denied"] && near(refresh(value), 0.5), "above an hour the problem stands alone until the last hour starts")
        value = footer([sso(left: 600.5)], summary: denied)
        try check(title(value) == "AWS · Access denied · 11m" && near(refresh(value), 0.5), "just above ten minutes the problem still leads")
        value = footer([sso(left: 600)], summary: denied)
        try check(title(value) == "AWS · company-sso 10:00" && near(refresh(value), 1), "at ten minutes the countdown takes over")
        value = footer([sso("alpha-sso", left: 30 * 60), console(left: 20 * 60)], summary: denied)
        try check(title(value) == "AWS · Access denied · 20m", "the soonest end is the one kept beside a problem")
        value = footer([sso("alpha-sso", state: "signedOut"), console(left: 5 * 60)], summary: denied)
        try check(title(value) == "AWS · Sign in to alpha-sso · +1" && attention(value), "a needed sign-in outranks both a countdown and a problem")
        value = footer([sso("alpha-sso", state: "signedOut"), console(state: "signedOut")], summary: denied)
        try check(title(value) == "AWS · Sign in · 2", "several needed sign-ins outrank a problem")
        value = footer([sso("alpha-sso", left: -30)], summary: denied)
        try check(title(value) == "AWS · alpha-sso may have ended", "a possibly ended sign-in outranks a problem")
        value = footer([sso(state: "signedOut", signedIn: false)], summary: denied)
        try check(title(value) == "AWS · Access denied" && attention(value), "with only an unused sign-in the problem is shown")
        value = footer([sso(state: "signedOut", ended: -2 * 86400)], summary: denied)
        try check(title(value) == "AWS · Access denied" && value["signInAllCount"] as? Int == 1, "a sign-in that ended long ago does not displace a problem, and still counts")
        for other in ["AWS · Connection issue", "AWS · Needs attention"] {
            try check(title(footer([sso(left: 581)], summary: summary(other))) == "AWS · company-sso 9:41" &&
                      titles(footer([sso(left: 42 * 60)], summary: summary(other))) == [other + " · 42m", other], other + " follows the same order")
        }

        // With the real catalog the popover is told which profile, by name.
        let deniedProfile = AWSProfileDescriptor(name: "analytics-prod", kind: "sso", region: "us-east-1", ssoStartURL: "https://example.awsapps.com/start",
                                                 ssoRegion: "us-east-1", accountID: "111111111111", roleName: "ReadOnly", ssoSessionName: "company-sso")
        let fineProfile = AWSProfileDescriptor(name: "analytics-dev", kind: "sso", region: "us-east-1", ssoStartURL: "https://example.awsapps.com/start",
                                               ssoRegion: "us-east-1", accountID: "222222222222", roleName: "ReadOnly", ssoSessionName: "company-sso")
        func object(_ descriptor: AWSProfileDescriptor) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(descriptor)) as? [String: Any] ?? [:]
        }
        let realCatalog: [String: Any] = [
            "profiles": try [object(deniedProfile), object(fineProfile)], "configuredProfileIDs": [deniedProfile.id, fineProfile.id], "sources": [String](),
            "accounts": [[String: Any]](), "installed": [[String: Any]](), "signIns": [sso(left: 5 * 3600)],
            "sourceChecks": [deniedProfile.id: ["state": "accessDenied", "checkedAt": clock, "expiresAt": clock + 3600],
                             fineProfile.id: ["state": "ready", "checkedAt": clock, "expiresAt": clock + 3600]]]
        let realSummary = TDBAWSStatusModel.summary(realCatalog, now: now)
        value = TDBAWSFooterPresentation.footer(for: ["state": "ready", "summary": realSummary, "catalog": realCatalog] as NSDictionary, local: true, now: now) as? [String: Any] ?? [:]
        try check(realSummary["title"] as? String == "AWS · Access denied" && title(value) == "AWS · Access denied", "the fixture has a denied profile")
        try check(problems(value).count == 1 && problems(value)[0]["name"] == "analytics-prod" && problems(value)[0]["detail"]?.isEmpty == false,
                  "the denied profile is named, and the healthy one is not")

        // One rule for "needs a sign-in". A sign-in used on this Mac counts
        // however long ago it ended. The title may stay quiet about an old
        // one, but every number shown agrees.
        var old = sso("old-sso", state: "signedOut", ended: -2 * 86400); old["id"] = "old"; old["signedInAt"] = clock - 3 * 86400
        let recent = console(state: "signedOut")
        value = footer([old, recent])
        try check(title(value) == "AWS · Sign in · 2" && attention(value) && value["signInAllCount"] as? Int == 2 &&
                  rows(value).allSatisfy { $0["needsSignIn"] as? Bool == true }, "one ended two days ago and one signed out now count as two everywhere")
        try check(rows(value).map { $0["title"] as? String ?? "" } == ["console-admin", "old-sso"] &&
                  rows(value).map { $0["attention"] as? Bool ?? false } == [true, false] &&
                  (rows(value)[1]["state"] as? String)?.hasPrefix("Signed out · ended ") == true, "the old one is listed with the others, without the attention color")
        var never = sso("never-sso", state: "signedOut", signedIn: false); never["id"] = "never"
        value = footer([old, recent, never])
        try check(value["signInAllCount"] as? Int == 2 && title(value) == "AWS · Sign in · 2", "an unused sign-in changes no count")
        value = footer([old])
        try check(title(value) == "AWS · Sign in" && !attention(value) && value["signInAllCount"] as? Int == 1 && rows(value)[0]["needsSignIn"] as? Bool == true &&
                  rows(value)[0]["group"] as? String == "main", "alone, the old one is a plain invitation that still counts")
        value = footer([old, sso(left: 8 * 3600)])
        try check(title(value) == "AWS · 8h" && !attention(value) && value["signInAllCount"] as? Int == 1 &&
                  rows(value).map { $0["title"] as? String ?? "" } == ["old-sso", "company-sso"], "beside a healthy sign-in the old one stays out of the title and leads the list")
        value = footer([old, sso(left: 20 * 60)])
        try check(title(value) == "AWS · company-sso 20m" && value["signInAllCount"] as? Int == 1, "a countdown is not displaced by the old one")
        var oldUnknown = sso("odd-sso", state: "unknown"); oldUnknown["id"] = "odd"
        var newUnknown = sso("new-sso", state: "unknown", signedIn: false); newUnknown["id"] = "new"
        value = footer([oldUnknown, newUnknown, recent])
        try check(title(value) == "AWS · Sign in · 2" && value["signInAllCount"] as? Int == 2 &&
                  rows(value).map { $0["needsSignIn"] as? Bool ?? false } == [true, true, false], "an unknown state counts only for a sign-in used here")
        for (state, signedInAt, expectedEnd, endedAt, expected) in [
            ("signingIn", clock - 60, nil, clock - 30, false), ("signedIn", clock - 60, clock + 1, nil, false), ("signedIn", clock - 60, clock, nil, true),
            ("signedIn", clock - 60, nil, nil, false), ("signedOut", nil, nil, nil, false), ("signedOut", clock - 90 * 86400, nil, nil, true),
            ("signedOut", nil, nil, clock - 2 * 86400, true), ("unknown", nil, nil, nil, false), ("unknown", clock - 60, nil, nil, true),
        ] as [(String, Double?, Double?, Double?, Bool)] {
            try check(AWSSignInNeed.needsSignIn(state: state, signedInAt: signedInAt, expectedEnd: expectedEnd, endedAt: endedAt, now: clock) == expected, "the rule for " + state)
        }
        value = footer([sso(state: "signingIn")], summary: summary("AWS · Access denied"))
        try check(title(value) == "AWS · Signing in…" && attention(value), "signing in is shown over a problem, in the attention color")
        value = footer(live, summary: summary("AWS · Sign-in needed"))
        try check(title(value) == "AWS · 3h" && attention(value) && detail(value).contains("1 need attention"), "a sign-in summary yields to the countdown but keeps attention")

        // Popover rows: one per sign-in, with one state line and one button.
        var unused = sso("unused-sso", state: "signedOut", signedIn: false); unused["id"] = "unused"
        var endedRow = sso("beta-sso", state: "signedOut", ended: -600); endedRow["id"] = "beta"
        value = footer([unused, sso("alpha-sso", left: 8 * 3600), endedRow, console(left: 581)])
        var list = rows(value)
        try check(list.map { $0["title"] as? String ?? "" } == ["beta-sso", "console-admin", "alpha-sso", "unused-sso"], "what needs the person leads, and sign-ins never used here come last")
        try check(list.map { $0["group"] as? String ?? "" } == ["main", "main", "main", "unused"], "the unused group")
        try check((list[2]["state"] as? String)?.hasPrefix("8 h left · until about ") == true && list[2]["attention"] as? Bool == false, "a healthy row")
        try check((list[0]["state"] as? String)?.hasPrefix("Signed out · ended ") == true && list[0]["attention"] as? Bool == true, "an ended row")
        try check((list[1]["state"] as? String)?.hasPrefix("9:41 left · until ") == true && (list[1]["state"] as? String)?.contains("about") == false && list[1]["attention"] as? Bool == true, "a row in its last ten minutes counts seconds")
        try check(list[3]["state"] as? String == "Not signed in" && list[3]["attention"] as? Bool == false, "an unused row")
        try check(list.map { ($0["action"] as? [String: Any])?["title"] as? String ?? "" } == ["Sign In", "Reauthenticate", "Reauthenticate", "Sign In"], "row buttons")
        try check(list.map { $0["needsSignIn"] as? Bool ?? false } == [true, false, false, false] && value["signInAllCount"] as? Int == 1, "an unused sign-in is not part of Sign In to All")
        try check(((list[2]["action"] as? [String: Any])?["payload"] as? [String: Any])?["restart"] as? Bool == true &&
                  (list[0]["start"] as? [String: Any])?["restart"] == nil && (list[2]["action"] as? [String: Any])?["hint"] as? String == "Reauthenticate alpha-sso", "row payloads")
        try check(near(rowsRefresh(value), 1), "open rows follow the fastest countdown")
        var lapsedRow = sso("gamma-sso", left: -30); lapsedRow["id"] = "gamma"
        var unknownRow = sso("delta-sso", state: "unknown"); unknownRow["id"] = "delta"
        value = footer([endedRow, lapsedRow, unknownRow, unused, sso("alpha-sso")])
        list = rows(value)
        try check(list.map { $0["needsSignIn"] as? Bool ?? false } == [true, true, true, false, false] && value["signInAllCount"] as? Int == 3, "ended, possibly ended and unknown sign-ins need a sign-in")
        try check((list[2]["state"] as? String)?.hasPrefix("May have ended · about ") == true && list[1]["state"] as? String == "Status unknown" && list[3]["state"] as? String == "Signed in", "row state lines")
        try check(list.map { $0["phase"] as? String ?? "" } == ["ended", "unknown", "lapsed", "signedIn", "never"], "row phases")
        var unusedTwo = sso("other-sso", state: "signedOut", signedIn: false); unusedTwo["id"] = "unused-2"
        value = footer([unused, unusedTwo])
        list = rows(value)
        try check(list.allSatisfy { $0["group"] as? String == "main" && $0["needsSignIn"] as? Bool == false && $0["action"] != nil } && value["signInAllCount"] as? Int == 0,
                  "with nothing ever signed in, every sign-in is listed plainly with its button and none is counted")
        value = footer([sso("alpha-sso", state: "signingIn"), endedRow])
        list = rows(value)
        try check(list[1]["state"] as? String == "Signing in…" && (list[1]["action"] as? [String: Any])?["title"] as? String == "Cancel" &&
                  (list[0]["action"] as? [String: Any])?["enabled"] as? Bool == false && list[0]["needsSignIn"] as? Bool == true, "rows while a sign-in runs")
        try check(rows(footer(nil)).isEmpty && rows(footer(live, state: "loading")).isEmpty, "no rows without sign-ins")

        // Row order: what needs the person first, then healthy by time left.
        func named(_ name: String, _ value: [String: Any]) -> [String: Any] { var copy = value; copy["id"] = "order-" + name; return copy }
        func names(_ value: [String: Any]) -> [String] { rows(value).map { $0["title"] as? String ?? "" } }
        let ordered = [named("healthy-late", sso("healthy-late", left: 9 * 3600)), named("no-end", sso("no-end")),
                       named("unused", sso("unused", state: "signedOut", signedIn: false)), named("healthy-soon", sso("healthy-soon", left: 2 * 3600)),
                       named("ending-late", sso("ending-late", left: 50 * 60)), named("running", sso("running", state: "signingIn")),
                       named("ending-soon", sso("ending-soon", left: 5 * 60)), named("zulu-ended", sso("zulu-ended", state: "signedOut", ended: -60)),
                       named("alpha-lapsed", sso("alpha-lapsed", left: -30)), named("mike-unknown", sso("mike-unknown", state: "unknown"))]
        value = footer(ordered)
        try check(names(value) == ["alpha-lapsed", "mike-unknown", "zulu-ended", "running", "ending-soon", "ending-late", "healthy-soon", "healthy-late", "no-end", "unused"],
                  "rows that need the person come first, then healthy ones by time left")
        try check(names(footer(Array(ordered.reversed()))) == names(value), "the order does not depend on the catalog order")
        try check(value["signInAllCount"] as? Int == 3 && rows(value).prefix(3).allSatisfy { $0["needsSignIn"] as? Bool == true } &&
                  rows(value).dropFirst(3).allSatisfy { $0["needsSignIn"] as? Bool == false }, "Sign In to All counts only the rows that need it, and they lead")
        value = footer([named("b", sso("Bravo", left: 4 * 3600)), named("c", sso("charlie", left: 4 * 3600)), named("a", sso("alpha", left: 4 * 3600))])
        try check(names(value) == ["alpha", "Bravo", "charlie"], "equal time left is ordered by name, whatever the case")
        value = footer([named("b", sso("bravo", state: "signedOut", ended: -10)), named("a", sso("alpha", state: "signedOut", ended: -9000)), named("h", sso("aaa", left: 3 * 3600))])
        try check(names(value) == ["alpha", "bravo", "aaa"], "ended sign-ins are ordered by name and lead a healthy one")
        value = footer([named("x", sso("same", left: 4 * 3600)), named("w", sso("same", left: 4 * 3600))])
        try check(rows(value).map { $0["id"] as? String ?? "" } == ["order-x", "order-w"], "identical names keep the catalog order")
        value = footer([named("h", sso("healthy", left: 3601)), named("e", sso("ending", left: 3600))])
        try check(names(value) == ["ending", "healthy"], "the last hour is where a sign-in starts to lead")
        value = footer([named("z", sso("zulu", state: "signedOut", signedIn: false)), named("a", sso("alpha", state: "signedOut", signedIn: false))])
        try check(names(value) == ["alpha", "zulu"] && value["signInAllCount"] as? Int == 0, "with nothing signed in the rows are ordered by name")

        // Sign In to All: one sign-in at a time, in the order shown.
        func step(_ chain: TDBAWSSignInChain, _ signIns: [[String: Any]], after seconds: Double) -> [String: Any]? {
            chain.advance(footer(signIns) as NSDictionary, now: now.addingTimeInterval(seconds)) as? [String: Any]
        }
        func signedIn(_ value: [String: Any]) -> [String: Any] { var copy = value; copy["state"] = "signedIn"; copy["expectedEnd"] = clock + 8 * 3600; copy["endedAt"] = nil; return copy }
        func signing(_ value: [String: Any]) -> [String: Any] { var copy = value; copy["state"] = "signingIn"; return copy }
        let healthy = sso("alpha-sso", left: 8 * 3600)
        var chain = TDBAWSSignInChain()
        try check(!chain.isRunning && step(chain, [endedRow, lapsedRow], after: 0) == nil, "an idle chain sends nothing")
        chain.begin(footer([healthy, endedRow, lapsedRow, unused]) as NSDictionary)
        try check(chain.isRunning && chain.waitingIDs == ["beta", "gamma"] && chain.currentID.isEmpty, "the chain queues what needs a sign-in")
        var sent = step(chain, [healthy, endedRow, lapsedRow, unused], after: 0)
        try check(sent?["operation"] as? String == "aws.signIn.start" && sent?["signIn"] as? String == "beta" &&
                  (sent?["payload"] as? [String: Any])?["ssoSession"] as? String == "beta-sso" && (sent?["payload"] as? [String: Any])?.count == 1, "the first sign-in starts with its catalog payload")
        try check(chain.currentID == "beta" && chain.waitingIDs == ["gamma"], "one runs, one waits")
        try check(step(chain, [healthy, endedRow, lapsedRow, unused], after: 2) == nil, "the chain waits for the service to show the sign-in")
        try check(step(chain, [healthy, signing(endedRow), lapsedRow, unused], after: 4) == nil && chain.currentID == "beta", "the chain waits while the browser is open")
        try check(step(chain, [healthy, signing(endedRow), lapsedRow, unused], after: 400) == nil, "a slow sign-in is not abandoned")
        sent = step(chain, [healthy, signedIn(endedRow), lapsedRow, unused], after: 401)
        try check(sent?["signIn"] as? String == "gamma" && chain.waitingIDs.isEmpty && chain.isRunning, "the next starts when the previous finishes")
        try check(step(chain, [healthy, signedIn(endedRow), signing(lapsedRow), unused], after: 402) == nil, "the last one runs")
        try check(step(chain, [healthy, signedIn(endedRow), signedIn(lapsedRow), unused], after: 410) == nil && !chain.isRunning, "the chain ends after the last sign-in")
        // A sign-in that fails still lets the next one start.
        chain = TDBAWSSignInChain(); chain.begin(footer([endedRow, lapsedRow]) as NSDictionary)
        _ = step(chain, [endedRow, lapsedRow], after: 0)
        _ = step(chain, [signing(endedRow), lapsedRow], after: 1)
        sent = step(chain, [endedRow, lapsedRow], after: 30)
        try check(sent?["signIn"] as? String == "gamma", "the next starts when the previous fails")
        // A start the service never shows is given up after a while.
        chain = TDBAWSSignInChain(); chain.begin(footer([endedRow, lapsedRow]) as NSDictionary)
        _ = step(chain, [endedRow, lapsedRow], after: 0)
        try check(step(chain, [endedRow, lapsedRow], after: TDBAWSSignInChain.startTimeout - 1) == nil, "a start that has not shown yet is given time")
        sent = step(chain, [endedRow, lapsedRow], after: TDBAWSSignInChain.startTimeout + 1)
        try check(sent?["signIn"] as? String == "gamma", "a start that never shows is given up")
        // A sign-in that completes between two snapshots counts as done.
        chain = TDBAWSSignInChain(); chain.begin(footer([endedRow, lapsedRow]) as NSDictionary)
        _ = step(chain, [endedRow, lapsedRow], after: 0)
        sent = step(chain, [signedIn(endedRow), lapsedRow], after: 1)
        try check(sent?["signIn"] as? String == "gamma", "a sign-in that finishes unseen counts as done")
        // Cancel stops the chain. Another sign-in already open makes it wait.
        chain.cancel()
        try check(!chain.isRunning && step(chain, [endedRow, lapsedRow], after: 2) == nil, "Cancel stops the chain")
        chain.begin(footer([healthy, endedRow, lapsedRow]) as NSDictionary)
        try check(step(chain, [signing(healthy), endedRow, lapsedRow], after: 0) == nil && chain.waitingIDs == ["beta", "gamma"], "the chain waits for a sign-in it did not start")
        try check(step(chain, [], after: 1) == nil && step(chain, [signing(healthy), endedRow, lapsedRow], after: 1) == nil && chain.isRunning, "a status gap changes nothing")
        sent = step(chain, [healthy, signedIn(endedRow), lapsedRow], after: 5)
        try check(sent?["signIn"] as? String == "gamma" && !chain.waitingIDs.contains("beta"), "a sign-in that no longer needs it is skipped")
        chain = TDBAWSSignInChain(); chain.begin(footer([endedRow, lapsedRow], local: false) as NSDictionary)
        try check(!chain.isRunning, "a remote tab has nothing to sign in to")

        // Titles: legacy sessions use the portal host.
        var legacy = sso("", left: 3600); legacy["id"] = "legacy"
        value = footer([legacy, console(left: 7200)])
        try check(title(value) == "AWS · example.awsapps.com 1h", "a legacy session is titled by its portal host")
        legacy["startURL"] = ""; legacy["detail"] = "portal.example"
        try check(infos(footer([legacy]))[0].hasPrefix("portal.example · "), "detail is the next title choice")
        legacy["detail"] = ""
        try check(infos(footer([legacy]))[0].hasPrefix("AWS sign-in · "), "an untitled sign-in still has a name")
        legacy["name"] = "bad\u{1b}[31m\nname" + String(repeating: "x", count: 200)
        let cleaned = infos(footer([legacy]))[0]
        try check(!cleaned.contains("\u{1b}") && !cleaned.contains("\n") && cleaned.count < 140, "names are one short printable line")

        // Malformed input never crashes and never invents a sign-in.
        let bad: [Any] = ["text", 7, NSNull(), [String: Any](), ["id": 5], ["id": ""], ["id": "x", "state": 3, "expectedEnd": "soon", "start": "go"],
                          ["id": "y", "state": "signedIn", "expectedEnd": true, "signedInAt": Double.nan, "start": ["profileId": 9]],
                          ["id": "y", "state": "signedOut", "endedAt": clock]]
        value = footer(bad)
        try check(title(value) == "AWS · Signed in" && infos(value) == ["AWS sign-in · Status unknown", "AWS sign-in · Signed in"] && actions(value).isEmpty, "malformed sign-ins degrade safely")
        for malformed in [["state": 5, "summary": "x", "catalog": "y"], ["state": "ready", "catalog": ["signIns": "none"]],
                          ["state": "ready", "summary": ["title": 4, "attentionCount": "many"], "catalog": ["signIns": [live[0]]]],
                          ["state": "ready", "catalog": [1, 2]]] as [[String: Any]] {
            let result = TDBAWSFooterPresentation.footer(for: malformed as NSDictionary, local: true, now: now) as? [String: Any] ?? [:]
            try check(title(result).hasPrefix("AWS") && result["rows"] is [[String: Any]] && result["refreshAfter"] is Double, "malformed snapshot")
        }
        value = footer(Array(repeating: live[0], count: 5))
        try check(infos(value).count == 1, "duplicate ids are listed once")
        value = footer((0..<80).map { index -> [String: Any] in var item = sso("s\(index)", left: 3600); item["id"] = "id\(index)"; return item })
        try check(infos(value).count == 32, "the list is bounded")
        value = TDBAWSFooterPresentation.footer(for: ["state": "ready", "summary": readySummary, "catalog": ["signIns": live]], local: true,
                                                now: Date(timeIntervalSince1970: .nan)) as? [String: Any] ?? [:]
        try check(title(value) == "AWS · 6 ready" && rows(value).isEmpty, "an invalid clock falls back to the summary")
        return checks
    }
}
