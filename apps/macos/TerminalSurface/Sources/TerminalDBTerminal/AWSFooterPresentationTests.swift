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
        func items(_ value: [String: Any]) -> [[String: Any]] { value["items"] as? [[String: Any]] ?? [] }
        func actions(_ value: [String: Any]) -> [[String: Any]] { items(value).filter { $0["kind"] as? String == "action" } }
        func infos(_ value: [String: Any]) -> [String] { items(value).filter { $0["kind"] as? String == "info" }.compactMap { $0["title"] as? String } }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }

        // Without sign-ins, or with a non-current envelope, nothing changes.
        var value = footer(nil)
        try check(title(value) == "AWS · 6 ready" && detail(value) == "6 of 6 configured profiles ready." && !attention(value), "summary title without a catalog")
        try check(items(value).isEmpty && refresh(value) == 0 && value["hasSignIns"] as? Bool == false, "no sign-in items without sign-ins")
        value = footer([[String: Any]]())
        try check(title(value) == "AWS · 6 ready" && items(value).isEmpty, "empty sign-in list keeps the summary")
        value = footer(nil, summary: summary("AWS · Sign-in needed"))
        try check(title(value) == "AWS · Sign-in needed" && attention(value), "summary attention is kept")
        let live = [sso(left: 3 * 3600 + 12 * 60)]
        value = footer(live, state: "loading")
        try check(title(value) == "AWS · Checking…" && detail(value) == "Waiting for AWS profile status." && items(value).isEmpty && refresh(value) == 0, "loading hides sign-ins")
        value = footer(live, state: "stale")
        // Each service change marks status stale briefly. The countdown stays.
        try check(title(value) == "AWS · 3h 12m" && !attention(value) && !items(value).isEmpty, "a refreshing status keeps the countdown")
        value = footer(live, state: "stale", summary: summary("AWS · Access denied"))
        try check(title(value) == "AWS · 3h 12m", "a summary that is not current is not shown as a problem")
        value = footer([[String: Any]](), state: "stale")
        try check(title(value) == "AWS · Updating…" && detail(value).contains("out of date") && items(value).isEmpty, "stale without sign-ins is unchanged")
        value = footer(live, state: "unavailable")
        try check(title(value) == "AWS · Unavailable" && !attention(value) && items(value).isEmpty, "unavailable hides sign-ins")
        value = footer(live, state: "unavailable", summary: ["title": "AWS · Reconnecting", "state": "disconnected", "detail": "Waiting for the execution Mac."])
        try check(title(value) == "AWS · Reconnecting" && detail(value) == "Waiting for the execution Mac." && items(value).isEmpty, "connection override survives")
        value = footer(live, state: "unavailable", summary: ["title": "Update needed", "state": "unavailable"])
        try check(title(value) == "AWS · Update needed" && detail(value).isEmpty, "summary titles gain the AWS prefix")
        value = TDBAWSFooterPresentation.footer(for: [:], local: true, now: now) as? [String: Any] ?? [:]
        try check(title(value) == "AWS · Checking…" && value["spoken"] as? String == "Checking", "an empty snapshot is loading")

        // Countdown wording, at minute and then second granularity.
        value = footer(live)
        try check(title(value) == "AWS · 3h 12m" && value["compactTitle"] as? String == "AWS · 3h 12m" && !attention(value), "single sign-in countdown")
        try check(value["spoken"] as? String == "3 hours 12 minutes left", "spoken countdown")
        try check(detail(value).hasPrefix("company-sso: signed in, 3 h 12 min left, until about ") &&
                  detail(value).contains(TDBAWSFooterPresentation.estimateNote) && detail(value).hasSuffix("6 of 6 configured profiles ready."), "tooltip names the estimate")
        try check(near(refresh(value), 60), "a whole minute lasts a minute")
        try check(infos(value).count == 1 && infos(value)[0].hasPrefix("company-sso · 3h 12m left, until about "), "info row wording")
        value = footer([sso(left: 3 * 3600 + 11 * 60 + 12.5)])
        try check(title(value) == "AWS · 3h 12m" && near(refresh(value), 12.5), "minutes round up and refresh at the boundary")
        value = footer([sso(left: 3 * 3600)])
        try check(title(value) == "AWS · 3h" && value["spoken"] as? String == "3 hours left", "whole hours")
        value = footer([sso(left: 3600)])
        try check(title(value) == "AWS · 1h" && value["spoken"] as? String == "1 hour left", "one hour")
        value = footer([sso(left: 42 * 60)])
        try check(title(value) == "AWS · 42m" && !attention(value), "under an hour")
        value = footer([sso(left: 5 * 86400 + 3600)])
        try check(title(value) == "AWS · 5d" && near(refresh(value), 3600 + 60) && value["spoken"] as? String == "5 days left", "long sessions count days")
        value = footer([sso(left: 48 * 3600)])
        try check(title(value) == "AWS · 2d" && near(refresh(value), 60), "two days is the smallest day count")
        value = footer([sso(left: 48 * 3600 - 60)])
        try check(title(value) == "AWS · 47h 59m", "below two days counts hours")

        // The thirty minute boundary turns on attention with the text.
        value = footer([sso(left: 1800.5)])
        try check(title(value) == "AWS · 31m" && !attention(value) && near(refresh(value), 0.5), "just above thirty minutes")
        value = footer([sso(left: 1800)])
        try check(title(value) == "AWS · 30m" && attention(value) && near(refresh(value), 60), "thirty minutes needs attention")
        value = footer([sso(left: 1799)])
        try check(title(value) == "AWS · 30m" && attention(value) && near(refresh(value), 59), "inside thirty minutes")

        // The ten minute boundary switches to minutes and seconds.
        value = footer([sso(left: 600.25)])
        try check(title(value) == "AWS · 11m" && near(refresh(value), 0.25), "just above ten minutes")
        value = footer([sso(left: 600)])
        try check(title(value) == "AWS · 10:00" && near(refresh(value), 1) && value["spoken"] as? String == "10 minutes left", "ten minutes shows seconds")
        value = footer([sso(left: 581)])
        try check(title(value) == "AWS · 9:41" && attention(value) && near(refresh(value), 1) && value["spoken"] as? String == "9 minutes 41 seconds left", "minutes and seconds")
        value = footer([sso(left: 580.4)])
        try check(title(value) == "AWS · 9:41" && near(refresh(value), 0.4), "seconds round up")
        try check(infos(value)[0].hasPrefix("company-sso · 10m left"), "menu rows never show seconds")
        value = footer([sso(left: 59)])
        try check(title(value) == "AWS · 0:59" && value["spoken"] as? String == "59 seconds left", "the last minute")
        value = footer([sso(left: 0.5)])
        try check(title(value) == "AWS · 0:01" && near(refresh(value), 0.5) && value["spoken"] as? String == "1 second left", "the last second ends on time")

        // A passed estimate is honest about being an estimate.
        value = footer([sso(left: 0)])
        try check(title(value) == "AWS · Session may have ended" && attention(value) && refresh(value) == 0, "passed estimate")
        try check(detail(value).contains("may have ended") && detail(value).contains(TDBAWSFooterPresentation.estimateNote), "passed estimate tooltip")
        try check(actions(value).count == 1 && actions(value)[0]["title"] as? String == "Sign In" &&
                  (actions(value)[0]["payload"] as? [String: Any])?["restart"] == nil, "passed estimate offers a plain sign-in")
        try check(infos(value)[0].hasPrefix("company-sso · May have ended, expected about "), "passed estimate info row")
        value = footer([console(left: -5)])
        try check(title(value) == "AWS · Sign in" && attention(value) && !detail(value).contains(TDBAWSFooterPresentation.estimateNote), "a real end that passed asks for sign-in")

        // Signed in with no known end.
        value = footer([sso()])
        try check(title(value) == "AWS · Signed in" && !attention(value) && refresh(value) == 0 && infos(value) == ["company-sso · Signed in"], "signed in without an end")
        try check(actions(value)[0]["title"] as? String == "Reauthenticate", "signed in offers Reauthenticate")
        value = footer([console(left: 3600)])
        try check(title(value) == "AWS · 1h" && !detail(value).contains(TDBAWSFooterPresentation.estimateNote) &&
                  detail(value).contains("until ") && !detail(value).contains("until about"), "a real end time is not called an estimate")
        try check(!infos(value)[0].contains("about"), "a real end time in the menu is not called an estimate")

        // Ended sign-ins outrank a countdown. Never signed in does not nag.
        value = footer([sso(state: "signedOut", ended: -120)])
        try check(title(value) == "AWS · Sign in" && attention(value) && value["spoken"] as? String == "Sign-in needed", "ended sign-in")
        try check(infos(value)[0].hasPrefix("company-sso · Signed out, ended ") && actions(value)[0]["title"] as? String == "Sign In", "ended sign-in rows")
        value = footer([sso(state: "signedOut")])
        try check(title(value) == "AWS · Sign in" && infos(value) == ["company-sso · Signed out"], "signed out after a sign-in without an end time")
        value = footer([sso(state: "signedOut", signedIn: false)])
        try check(title(value) == "AWS · 6 ready" && !attention(value) && infos(value) == ["company-sso · Not signed in"] &&
                  actions(value)[0]["title"] as? String == "Sign In" && refresh(value) == 0, "never signed in does not nag")
        value = footer([sso(state: "unknown", signedIn: false)])
        try check(title(value) == "AWS · 6 ready" && infos(value) == ["company-sso · Status unknown"], "unknown does not nag")
        value = footer([sso(state: "surprising")])
        try check(title(value) == "AWS · 6 ready" && infos(value) == ["company-sso · Status unknown"], "an unrecognised state is unknown")

        // Several sign-ins: name the one shown, soonest first.
        let pair = [sso("alpha-sso", left: 5 * 3600), console(left: 2 * 3600 + 60)]
        value = footer(pair)
        try check(title(value) == "AWS · console-admin 2h 1m · alpha-sso 5h", "two signed-in sign-ins both count down, soonest first")
        try check(value["compactTitle"] as? String == "AWS · console-admin 2h 1m · +1" && value["shortTitle"] as? String == "AWS · 2h 1m · +1", "narrower titles keep the soonest and count the other")
        try check(value["spoken"] as? String == "console-admin, 2 hours 1 minute left. alpha-sso, 5 hours left" && near(refresh(value), 60), "every sign-in is spoken")
        try check(detail(value).hasPrefix("console-admin: signed in, 2 h 1 min left, until ") && detail(value).contains(" alpha-sso: signed in, 5 h left, until about ") &&
                  detail(value).contains(TDBAWSFooterPresentation.estimateNote), "the tooltip describes every sign-in")
        try check(items(value).map { $0["kind"] as? String ?? "" } == ["info", "action", "separator", "info", "action"], "menu groups")
        try check(actions(value).allSatisfy { $0["title"] as? String == "Reauthenticate" && $0["enabled"] as? Bool == true }, "both can reauthenticate")
        value = footer([sso("alpha-sso", left: 5 * 3600), console(state: "signedOut")])
        try check(title(value) == "AWS · console-admin Sign in · alpha-sso 5h" && attention(value), "an ended sign-in leads the other countdown")
        try check(value["compactTitle"] as? String == "AWS · console-admin Sign in · +1" && value["shortTitle"] as? String == "AWS · Sign in · +1", "one ended sign-in is named and the other counted")
        try check(near(refresh(value), 60) && value["spoken"] as? String == "console-admin, sign-in needed. alpha-sso, 5 hours left", "the countdown beside an ended sign-in keeps ticking")
        // A sign-in left signed out for more than a day no longer displaces a live countdown.
        value = footer([sso("alpha-sso", state: "signedOut", signedIn: false, ended: -25 * 3600), console(left: 3600)])
        try check(title(value) == "AWS · console-admin 1h" && !attention(value) && infos(value).count == 2, "an old ended sign-in stops nagging but stays in the menu")
        value = footer([sso("alpha-sso", state: "signedOut", signedIn: false, ended: -23 * 3600), console(left: 3600)])
        try check(attention(value) && title(value).contains("alpha-sso Sign in"), "a sign-in that ended within a day still asks for sign-in")
        value = footer([sso("alpha-sso", state: "signedOut", ended: -60), console(state: "signedOut")])
        try check(title(value) == "AWS · alpha-sso Sign in · console-admin Sign in" && value["compactTitle"] as? String == "AWS · alpha-sso Sign in · +1" &&
                  value["spoken"] as? String == "alpha-sso, sign-in needed. console-admin, sign-in needed" && refresh(value) == 0, "several ended sign-ins")
        value = footer([sso("alpha-sso", left: -30), console(left: 3600)])
        try check(title(value) == "AWS · alpha-sso may have ended · console-admin 1h" && value["compactTitle"] as? String == "AWS · alpha-sso may have ended · +1" &&
                  value["shortTitle"] as? String == "AWS · Session may have ended · +1" && attention(value), "a passed estimate outranks a countdown")
        value = footer([sso("alpha-sso", left: -30), console(state: "signedOut")])
        try check(title(value) == "AWS · console-admin Sign in · alpha-sso may have ended" && value["compactTitle"] as? String == "AWS · console-admin Sign in · +1", "a known end outranks a passed estimate")
        value = footer([sso("alpha-sso", left: 3600), console(state: "signedOut", signedIn: false)])
        try check(title(value) == "AWS · alpha-sso 1h" && value["compactTitle"] as? String == "AWS · alpha-sso 1h" && value["shortTitle"] as? String == "AWS · 1h" &&
                  value["spoken"] as? String == "alpha-sso, 1 hour left. console-admin, not signed in", "a never used sign-in does not displace the countdown")
        value = footer([sso("alpha-sso"), console(left: 900)])
        try check(title(value) == "AWS · console-admin 15m · alpha-sso signed in" && value["compactTitle"] as? String == "AWS · console-admin 15m · +1" && attention(value) &&
                  value["spoken"] as? String == "console-admin, 15 minutes left. alpha-sso, signed in", "a countdown leads a sign-in with no known end")

        // Two countdowns: the timer follows whichever text changes first.
        value = footer([sso("alpha-sso", left: 5 * 3600 + 12.5), console(left: 2 * 3600 + 40)])
        try check(title(value) == "AWS · console-admin 2h 1m · alpha-sso 5h 1m" && near(refresh(value), 12.5), "the later countdown can tick first")
        value = footer([sso("alpha-sso", left: 5 * 3600 + 50), console(left: 2 * 3600 + 40)])
        try check(near(refresh(value), 40), "the sooner countdown can tick first")
        value = footer([sso("alpha-sso", left: 3600 + 20), console(left: 581.5)])
        try check(title(value) == "AWS · console-admin 9:42 · alpha-sso 1h 1m" && near(refresh(value), 0.5) &&
                  value["spoken"] as? String == "console-admin, 9 minutes 42 seconds left. alpha-sso, 1 hour 1 minute left", "one countdown in seconds beside one in minutes")
        value = footer([sso("alpha-sso", left: 590.75), console(left: 581.5)])
        try check(title(value) == "AWS · console-admin 9:42 · alpha-sso 9:51" && near(refresh(value), 0.5), "two countdowns in seconds")
        value = footer([sso("alpha-sso", left: 590.75), console(left: 581.5)], summary: summary("AWS · Access denied"))
        try check(title(value) == "AWS · Access denied" && near(refresh(value), 41.5), "hidden countdowns tick by the minute")

        // Three or more: the soonest and a count.
        var third = sso("zeta-sso", left: 9 * 3600 + 30); third["id"] = "third"
        value = footer([sso("alpha-sso", left: 5 * 3600 + 10), console(left: 2 * 3600 + 40), third])
        try check(title(value) == "AWS · console-admin 2h 1m · +2" && value["compactTitle"] as? String == "AWS · console-admin 2h 1m · +2" &&
                  value["shortTitle"] as? String == "AWS · 2h 1m · +2" && near(refresh(value), 10), "three sign-ins show the soonest and a count")
        try check(value["spoken"] as? String == "console-admin, 2 hours 1 minute left. alpha-sso, 5 hours 1 minute left. zeta-sso, 9 hours 1 minute left" &&
                  detail(value).contains("zeta-sso: signed in, 9 h 1 min left"), "three sign-ins are all described")
        value = footer([sso("alpha-sso", left: 590.75), console(left: 581.5), third])
        try check(title(value) == "AWS · console-admin 9:42 · +2" && near(refresh(value), 0.5), "only the countdown shown ticks in seconds")
        third["state"] = "signedOut"
        value = footer([sso("alpha-sso", left: 5 * 3600), console(left: 2 * 3600), third])
        try check(title(value) == "AWS · zeta-sso Sign in · +2" && value["compactTitle"] as? String == "AWS · zeta-sso Sign in · +2" && attention(value), "an ended sign-in leads the count")
        third["signedInAt"] = nil
        value = footer([sso("alpha-sso", left: 5 * 3600), console(left: 2 * 3600), third])
        try check(title(value) == "AWS · console-admin 2h · alpha-sso 5h" && !attention(value), "a never used third sign-in is not counted")

        // Titles for every width, richest first. Whatever leaves a sign-in
        // out counts it, and a name is shortened before a sign-in is dropped.
        func titles(_ value: [String: Any]) -> [String] { value["titles"] as? [String] ?? [] }
        try check(titles(footer(live)) == ["AWS · 3h 12m"] && titles(footer(nil)) == ["AWS · 6 ready"], "one statement needs one title")
        var second = sso("fixture-console-2", left: 11 * 3600 + 50 * 60); second["id"] = "second"
        value = footer([sso("fixture-console", left: 11 * 3600 + 49 * 60), second])
        try check(titles(value) == ["AWS · fixture-console 11h 49m · fixture-console-2 11h 50m",
                                    "AWS · fixtur…nsole 11h 49m · fixtur…ole-2 11h 50m",
                                    "AWS · fixture-console 11h 49m · +1", "AWS · fixtur…nsole 11h 49m · +1",
                                    "AWS · 11h 49m · +1", "AWS · 11h 49m"], "two signed-in sign-ins at every width")
        try check(titles(value).dropLast().allSatisfy { $0.hasSuffix(" 11h 50m") || $0.hasSuffix(" · +1") }, "only the last resort drops a sign-in without a count")
        var fourth = sso("fixture-console-2", left: 12 * 3600); fourth["id"] = "fourth"
        var legacyHost = sso("", left: 7 * 3600 + 56 * 60); legacyHost["id"] = "legacy-host"; legacyHost["startURL"] = "https://fixture-legacy.awsapps.com/start"
        value = footer([sso("company-sso", left: 8 * 3600), sso("fixture-console", left: 11 * 3600), fourth, legacyHost])
        try check(titles(value) == ["AWS · fixture-legacy.awsapps.com 7h 56m · +3",
                                    "AWS · fixture-…pps.com 7h 56m · +3", "AWS · fixtur…s.com 7h 56m · +3",
                                    "AWS · 7h 56m · +3", "AWS · 7h 56m"], "four sign-ins keep their count at every width but the last")
        value = footer([sso("alpha-sso", left: 5 * 3600), console(state: "signedOut")])
        try check(titles(value) == ["AWS · console-admin Sign in · alpha-sso 5h", "AWS · console-admin Sign in · +1", "AWS · Sign in · +1", "AWS · Sign in"], "an ended sign-in at every width")
        value = footer([sso("alpha-sso", left: 3600), console(state: "signedOut", signedIn: false)])
        try check(titles(value) == ["AWS · alpha-sso 1h", "AWS · 1h"], "a never used sign-in is not counted")
        value = footer([sso("alpha-sso", state: "signedOut"), console(state: "signedOut", signedIn: false)])
        try check(titles(value) == ["AWS · Sign in to alpha-sso", "AWS · Sign in"], "the only ended sign-in keeps its sentence")
        try check(titles(footer(live, summary: summary("AWS · Access denied"))) == ["AWS · Access denied"], "a problem has one title")
        try check(titles(footer([sso(state: "signingIn"), console(left: 3600)])) == ["AWS · Signing in…"], "signing in has one title")
        for form in titles(footer([sso(String(repeating: "n", count: 40), left: 3600), console(left: 7200)])) {
            try check(form.contains("1h") && (form.hasSuffix(" 2h") || form.hasSuffix(" 1h · +1") || form == "AWS · 1h"), "a name never appears without its time")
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
        try check(title(value) == "AWS · Signing in…" && value["shortTitle"] as? String == title(value) && !attention(value) &&
                  value["spoken"] as? String == "alpha-sso, signing in. console-admin, 1 hour left", "signing in title")
        try check(infos(value)[0] == "alpha-sso · Signing in, finish in your browser", "signing in info row")
        var rows = actions(value)
        try check(rows.count == 2 && rows[0]["title"] as? String == "Cancel Sign-In" && rows[0]["operation"] as? String == "aws.signIn.cancel" &&
                  rows[0]["enabled"] as? Bool == true && (rows[0]["payload"] as? [String: Any])?.isEmpty == true, "cancel row")
        try check(rows[1]["title"] as? String == "Reauthenticate" && rows[1]["enabled"] as? Bool == false, "other sign-ins wait for the running one")
        let attempt = "00000000-0000-4000-8000-000000000001"
        for (sent, expected) in [(attempt, attempt as String?), ("not-a-uuid", nil)] {
            let fenced = TDBAWSFooterPresentation.footer(for: ["state": "ready", "summary": readySummary,
                "catalog": ["signIns": [sso("alpha-sso", state: "signingIn")], "signInAttempt": sent]] as NSDictionary, local: true, now: now) as? [String: Any] ?? [:]
            try check((actions(fenced).first?["payload"] as? [String: Any])?["signInAttempt"] as? String == expected, "cancel names the running attempt only")
        }
        let unshared = footer([["id": "legacy", "kind": "sso", "name": "", "startURL": "https://example.awsapps.com/start", "profileIds": ["p"], "state": "signedOut",
                         "signedInAt": clock - 9000, "endedAt": clock - 60, "start": ["profileId": "p", "enroll": false]]])
        try check((actions(unshared).first?["payload"] as? [String: Any])?["enroll"] as? Bool == false, "a sign-in that must not start sharing keeps its flag")
        try check(near(refresh(value), 60), "signing in still refreshes the other session's description")
        value = footer([sso("alpha-sso", state: "signingIn"), console(state: "signedOut")])
        try check(title(value) == "AWS · Signing in…", "signing in outranks an ended sign-in")

        // Payloads.
        value = footer(pair)
        rows = actions(value)
        var payload = rows[0]["payload"] as? [String: Any] ?? [:]
        try check(rows[0]["operation"] as? String == "aws.signIn.start" && payload.count == 2 &&
                  payload["ssoSession"] as? String == "alpha-sso" && payload["restart"] as? Bool == true, "restart is sent when the session can restart")
        payload = rows[1]["payload"] as? [String: Any] ?? [:]
        try check(payload.count == 1 && payload["profileId"] as? String == "console-profile-id", "no restart flag when the sign-in cannot restart")
        try check(rows[0]["hint"] as? String == "Reauthenticate alpha-sso" && rows[0]["signIn"] as? String == pair[0]["id"] as? String, "action rows name their sign-in")
        value = footer([sso(state: "signedOut", restart: true)])
        payload = actions(value)[0]["payload"] as? [String: Any] ?? [:]
        try check(payload.count == 1 && payload["ssoSession"] as? String == "company-sso", "Sign In never restarts")
        var extra = sso(left: 3600)
        extra["start"] = ["profileId": "p", "ssoSession": "", "descriptor": ["secret": "x"], "restart": false] as [String: Any]
        payload = actions(footer([extra]))[0]["payload"] as? [String: Any] ?? [:]
        try check(payload.count == 2 && payload["profileId"] as? String == "p" && payload["restart"] as? Bool == true, "only documented start keys are sent")

        // A remote execution Mac shows state but no sign-in actions.
        value = footer(pair, local: false)
        try check(title(value) == "AWS · console-admin 2h 1m · alpha-sso 5h" && actions(value).isEmpty && infos(value).count == 2 &&
                  items(value).count == 3, "remote has no actions")
        value = footer([sso(state: "signingIn")], local: false)
        try check(title(value) == "AWS · Signing in…" && actions(value).isEmpty, "remote cannot cancel")

        // A problem that signing in cannot fix stays in the footer.
        for problem in ["AWS · Access denied", "AWS · Connection issue", "AWS · Needs attention"] {
            value = footer(live, summary: summary(problem))
            try check(title(value) == problem && value["compactTitle"] as? String == problem && attention(value), problem + " stays visible")
            try check(detail(value).hasPrefix("company-sso: signed in, 3 h 12 min left") && detail(value).contains("1 need attention"), problem + " keeps the countdown in the tooltip")
            try check(infos(value)[0].hasPrefix("company-sso · 3h 12m left") && actions(value).count == 1 && near(refresh(value), 60), problem + " keeps the menu")
            try check((value["spoken"] as? String)?.hasSuffix(". 3 hours 12 minutes left") == true, problem + " is spoken with the countdown")
        }
        value = footer([sso(left: 581)], summary: summary("AWS · Access denied"))
        try check(title(value) == "AWS · Access denied" && near(refresh(value), 41) && (value["spoken"] as? String)?.hasSuffix("10 minutes left") == true, "a hidden countdown never ticks each second")
        value = footer([sso(state: "signedOut")], summary: summary("AWS · Access denied"))
        try check(title(value) == "AWS · Access denied" && detail(value).contains("signed out") && actions(value)[0]["title"] as? String == "Sign In", "a problem outranks Sign in")
        value = footer([sso(state: "signingIn")], summary: summary("AWS · Access denied"))
        try check(title(value) == "AWS · Signing in…" && attention(value), "signing in is shown over a problem, in the attention color")
        value = footer(live, summary: summary("AWS · Sign-in needed"))
        try check(title(value) == "AWS · 3h 12m" && attention(value) && detail(value).contains("1 need attention"), "a sign-in summary yields to the countdown but keeps attention")
        value = footer([sso(state: "signedOut", signedIn: false)], summary: summary("AWS · Sign-in needed"))
        try check(title(value) == "AWS · Sign-in needed" && attention(value), "the summary still reports its own sign-in need")

        // Titles: legacy sessions use the portal host.
        var legacy = sso("", left: 3600); legacy["id"] = "legacy"
        value = footer([legacy, console(left: 7200)])
        try check(title(value) == "AWS · example.awsapps.com 1h · console-admin 2h", "a legacy session is titled by its portal host")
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
            try check(title(result).hasPrefix("AWS") && result["items"] is [[String: Any]] && result["refreshAfter"] is Double, "malformed snapshot")
        }
        value = footer(Array(repeating: live[0], count: 5))
        try check(infos(value).count == 1, "duplicate ids are listed once")
        value = footer((0..<80).map { index -> [String: Any] in var item = sso("s\(index)", left: 3600); item["id"] = "id\(index)"; return item })
        try check(infos(value).count == 32, "the menu is bounded")
        value = TDBAWSFooterPresentation.footer(for: ["state": "ready", "summary": readySummary, "catalog": ["signIns": live]], local: true,
                                                now: Date(timeIntervalSince1970: .nan)) as? [String: Any] ?? [:]
        try check(title(value) == "AWS · 6 ready" && items(value).isEmpty, "an invalid clock falls back to the summary")
        return checks
    }
}
