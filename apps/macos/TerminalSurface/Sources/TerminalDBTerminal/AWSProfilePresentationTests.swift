import Foundation

enum AWSProfilePresentationTests {
    static func run() throws -> Int {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool) throws {
            guard value() else { throw PeerFailure("An AWS access presentation regression failed after \(checks) checks.") }
            checks += 1
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let future = now.addingTimeInterval(3600).timeIntervalSince1970
        let profile = AWSProfileDescriptor(name: "project-work", kind: "sso", region: "us-west-2",
            ssoStartURL: "https://example.awsapps.com/start", ssoRegion: "us-east-1",
            accountID: "111111111111", roleName: "Reader", ssoSessionName: "company-sso")
        func row(local: Bool = false, installed: Bool = true, auth: String = "expired",
                 available: Bool = true, status: String = "Ready", expires: Double? = nil,
                 checkState: String? = nil, checkedExpiry: Double? = nil, needsSharedRenewal: Bool = false, incoming: Bool = false, incomingExpiry: Double? = nil) -> AWSProfilePresentation {
            var check: [String: Any] = ["needsSharedRenewal": needsSharedRenewal]
            if let checkState { check["state"] = checkState }
            if let checkedExpiry { check["expiresAt"] = checkedExpiry }
            return AWSProfilePresentation(id: profile.id, descriptor: profile,
                localNames: local ? [profile.name] : [], installedNames: installed ? [profile.name] : [],
                sharedNames: [profile.name], sourceNames: ["Office Mac"], available: available,
                expiration: expires ?? future, status: status,
                authentication: AWSProfileAuthentication(["state": auth, "sessionName": "company-sso", "expiresAt": now.addingTimeInterval(-60).timeIntervalSince1970]),
                sourceCheck: AWSSourceCheck(check), incomingAvailable: incoming, incomingSourceNames: incoming ? ["Viewing Mac"] : [], incomingExpiration: incoming ? (incomingExpiry ?? expires ?? future) : nil)
        }
        func state(_ row: AWSProfilePresentation, source: Bool = false) -> AWSProfileRowState {
            row.rowState(isSource: source, sourceStatus: nil, isSigningIn: false, now: now)
        }
        // Valid credentials, rather than an OAuth cache timestamp, determine
        // readiness. Healthy rows have no renewal task or expiry warning.
        for local in [false, true] {
            for auth in ["current", "expired", "missing", "unknown", "notApplicable"] {
                let receiver = state(row(local: local, auth: auth))
                try check(receiver.primaryAction == .ready && receiver.primaryAction?.title == "Ready")
                try check(receiver.secondaryAction == nil && !receiver.needsAttention)
                try check(receiver.authenticationText == "From Office Mac")
                try check(!receiver.availabilityText.contains("until") && !receiver.authenticationText.contains("SSO"))
                let source = state(row(local: true, auth: auth), source: true)
                try check(source.primaryAction == .ready && source.secondaryAction == nil)
                try check(source.availabilityText == "Renews automatically" && source.authenticationText == "Shared from This Mac")
            // Every configured name is listed, the displayed name first.
            var twin = row(local: true, installed: false)
            twin.localNames = ["beta", "gamma", "alpha", "alpha"]
            try check(twin.name == "beta" && twin.configuredNames == ["beta", "alpha", "gamma"])
            try check(row().configuredNames == [row().name])
            }
        }
        for auth in ["expired", "missing", "unknown", "current"] {
            let local = state(row(local: true, installed: false, auth: auth, available: false))
            try check(local.primaryAction == .shareAccess && local.secondaryAction == nil)
            try check(local.availabilityText == "Not checked" && !local.needsAttention)
        }
        let verified = state(row(local: true, installed: false, available: false, checkState: "ready", checkedExpiry: future))
        try check(verified.primaryAction == .shareAccess && verified.availabilityText == "Ready" && AWSProfileRowAction.shareAccess.title == "Share with Approved Macs")
        let staleVerified = state(row(local: true, installed: false, available: false, checkState: "ready", checkedExpiry: now.timeIntervalSince1970 - 1))
        try check(staleVerified.availabilityText == "Not checked")
        let noExpiry = state(row(local: true, installed: false, available: false, checkState: "ready"))
        try check(noExpiry.availabilityText == "Not checked")

        let renewalRequired = state(row(local: true, checkState: "signInRequired"), source: true)
        try check(renewalRequired.primaryAction == .ready && renewalRequired.secondaryAction == .signIn)
        try check(renewalRequired.needsAttention && renewalRequired.availabilityText.contains("renewal"))
        let expiredRequired = state(row(local: true, available: false, checkState: "signInRequired"), source: true)
        try check(expiredRequired.primaryAction == .signIn && expiredRequired.needsAttention)
        let ignoredOldLocalFailure = state(row(local: true, checkState: "signInRequired"))
        try check(ignoredOldLocalFailure.primaryAction == .ready && ignoredOldLocalFailure.secondaryAction == nil)
        let legacyStatus = row(local: true).rowState(isSource: true, sourceStatus: "Sign in on this Mac to renew", isSigningIn: false, now: now)
        try check(legacyStatus.primaryAction == .ready && legacyStatus.secondaryAction == nil)

        for failure in ["accessDenied", "checkFailed"] {
            for source in [false, true] {
                let failed = state(row(local: true, checkState: failure, checkedExpiry: future), source: source)
                try check(failed.primaryAction != .ready && failed.primaryAction != .signIn && failed.needsAttention)
            }
            let local = state(row(local: true, installed: false, available: false, checkState: failure, checkedExpiry: future))
            try check(local.primaryAction != .ready && !local.availabilityText.hasPrefix("Ready"))
            // A failed native provider must not hide a valid shared import.
            let migration = state(row(local: true, installed: false, checkState: failure))
            try check(migration.primaryAction == .useSharedAccess && migration.secondaryAction == .shareAccess)
        }
        let offlineCached = state(row(local: true, checkState: "networkUnavailable"), source: true)
        try check(offlineCached.primaryAction == .ready && offlineCached.needsAttention)
        let offlineEmpty = state(row(local: true, available: false, checkState: "networkUnavailable"), source: true)
        try check(offlineEmpty.primaryAction == .networkUnavailable && offlineEmpty.primaryAction != .signIn)
        let missingShared = state(row(available: false, checkState: "checkFailed", needsSharedRenewal: true))
        try check(missingShared.primaryAction == .syncNow && missingShared.secondaryAction == nil)
        let renewedShared = state(row(checkState: "checkFailed", needsSharedRenewal: true))
        try check(renewedShared.primaryAction == .ready && !renewedShared.needsAttention)
        let waiting = state(row(available: false, status: "Expired"))
        try check(waiting.primaryAction == .syncNow && waiting.secondaryAction == nil)
        let stale = state(row(expires: now.timeIntervalSince1970 - 1))
        try check(stale.primaryAction == .syncNow)
        let malformed = state(row(expires: .nan))
        try check(malformed.primaryAction == .syncNow)
        let retainedCheckMustNotOverride = state(row(local: true, available: false, checkState: "ready", checkedExpiry: future))
        try check(retainedCheckMustNotOverride.primaryAction == .syncNow)
        let fresh = state(row(installed: false))
        try check(fresh.primaryAction == .useSharedAccess && fresh.availabilityText == "Ready to use")
        let sourceNeedsAlias = state(row(installed: false), source: true)
        try check(sourceNeedsAlias.primaryAction == .useSharedAccess)
        let conflict = state(row(status: "Choose Account Again"))
        try check(conflict.primaryAction == .review && conflict.needsAttention)
        let signing = row().rowState(isSource: false, sourceStatus: nil, isSigningIn: true, now: now)
        try check(signing.primaryAction == .signingIn && signing.availabilityText.isEmpty)
        let checking = state(row(local: true, available: false, checkState: "checking"), source: true)
        try check(checking.primaryAction == .refreshing && checking.primaryAction?.title == "Checking…")
        let healthyChecking = state(row(local: true, checkState: "checking"), source: true)
        try check(healthyChecking.primaryAction == .ready)
        // Viewer-local reauthentication only transfers a credential copy.
        // Native CLI configuration stays explicit until Use Shared Access.
        let unmappedSource = row(local: true, installed: false, checkState: "signInRequired")
        try check(state(unmappedSource, source: true).primaryAction == .signIn)
        try check(state(unmappedSource, source: true).primaryAction != .ready)
        for failure in ["signInRequired", "networkUnavailable", "checkFailed", "accessDenied", "notChecked"] {
            let incomingSource = row(local: true, installed: false, checkState: failure, incoming: true)
            let recovery = state(incomingSource, source: true)
            try check(recovery.primaryAction == .useSharedAccess && recovery.secondaryAction == nil && recovery.needsAttention)
            try check(recovery.authenticationText == "From Viewing Mac" && recovery.availabilityText == "Use shared access to continue")
        }
        let expiredIncoming = row(local: true, installed: false, expires: now.timeIntervalSince1970 - 1, checkState: "signInRequired", incoming: true)
        try check(state(expiredIncoming, source: true).primaryAction == .signIn)
        let conflictedIncoming = row(local: true, installed: false, status: "Choose Account Again", checkState: "signInRequired", incoming: true)
        try check(state(conflictedIncoming, source: true).primaryAction == .review)
        let verifiedSource = row(local: true, installed: false, checkState: "ready", checkedExpiry: future, incoming: true)
        try check(state(verifiedSource, source: true).primaryAction == .ready)
        let verifiedRenewalNeeded = row(local: true, installed: false, checkState: "signInRequired", checkedExpiry: future, incoming: true)
        try check(state(verifiedRenewalNeeded, source: true).primaryAction == .useSharedAccess)
        let expiredShorterIncoming = row(local: true, installed: false, checkState: "signInRequired", incoming: true, incomingExpiry: now.timeIntervalSince1970 - 1)
        try check(!expiredShorterIncoming.needsIncomingSourceRecovery(isSource: true, now: now) && state(expiredShorterIncoming, source: true).primaryAction == .signIn)
        let invalidIncomingClock = row(local: true, installed: false, checkState: "signInRequired", incoming: true, incomingExpiry: .nan)
        try check(!invalidIncomingClock.needsIncomingSourceRecovery(isSource: true, now: now))
        var missingIncomingClock = row(local: true, installed: false, checkState: "signInRequired", incoming: true)
        missingIncomingClock.incomingExpiration = nil
        try check(!missingIncomingClock.needsIncomingSourceRecovery(isSource: true, now: now))
        let mappedIncoming = row(local: true, installed: true, checkState: "ready", incoming: true)
        try check(state(mappedIncoming).primaryAction == .ready && !mappedIncoming.needsIncomingSourceRecovery(isSource: false, now: now))

        try check(AWSSourceCheck(["state": "arbitrary"]).state == "notChecked")
        try check(AWSSourceCheck(["state": "accessDenied"]).guidance != AWSSourceCheck(["state": "networkUnavailable"]).guidance)
        // No status or guidance points at controls that no longer exist.
        for failure in ["accessDenied", "checkFailed", "networkUnavailable", "signInRequired"] {
            for source in [false, true] {
                for usable in [false, true] {
                    let text = state(row(local: true, installed: false, available: usable, checkState: failure, checkedExpiry: usable ? future : nil), source: source).availabilityText
                    try check(!text.contains("Details") && !text.contains("Check Access"))
                }
            }
            try check(!AWSSourceCheck(["state": failure]).guidance.contains("Check Access"))
        }

        // Sign-ins: the unit a user signs in to.
        let time = now.timeIntervalSince1970
        func signIn(_ state: String, kind: String = "sso", end: Double? = nil, estimate: Bool? = nil, ended: Double? = nil,
                    profiles: [String] = ["a", "b", "c"], extra: [String: Any] = [:]) -> AWSSignInPresentation {
            var value: [String: Any] = ["id": kind == "sso" ? String(repeating: "b", count: 64) : profile.id, "kind": kind,
                "name": kind == "sso" ? "company-sso" : "admin", "detail": kind == "sso" ? "example.awsapps.com" : "alice",
                "startURL": kind == "sso" ? "https://example.awsapps.com/start" : "", "region": kind == "sso" ? "us-east-1" : "",
                "profileIds": profiles, "state": state, "canRestart": kind == "sso", "canConfigure": kind == "sso", "editable": true,
                "start": ["profileId": profiles.first ?? ""]]
            if kind == "sso" { value["duration"] = 28800.0; value["durationSource"] = "default" }
            if let end { value["expectedEnd"] = end; value["signedInAt"] = end - 28800 }
            if let estimate { value["endIsEstimate"] = estimate }
            if let ended { value["endedAt"] = ended }
            for (key, item) in extra { value[key] = item }
            return AWSSignInPresentation.signIns(catalog: ["signIns": [value]])![0]
        }
        try check(AWSSignInPresentation.signIns(catalog: [:]) == nil)
        try check(AWSSignInPresentation.signIns(catalog: ["ssoSessions": [["id": "legacy", "state": "signedIn"]]]) == nil)
        try check(AWSSignInPresentation.signIns(catalog: ["signIns": [[String: Any]]()])?.isEmpty == true)
        try check(AWSSignInPresentation.signIns(catalog: ["signIns": [["kind": "sso"], ["id": "x", "kind": "other"]]])?.isEmpty == true)

        let active = signIn("signedIn", end: time + 3 * 3600 + 12 * 60, estimate: true)
        let activeSummary = active.summary(profileCount: 6, now: now)
        try check(activeSummary.status == "Signed in · 3 h 12 min left" && activeSummary.action == .reauthenticate && !activeSummary.needsAttention)
        try check(activeSummary.detail == "Until about " + AWSSignInPresentation.moment(time + 3 * 3600 + 12 * 60, now: now) + " · 6 profiles")
        try check(active.summary(profileCount: 1, now: now).detail.hasSuffix(" · 1 profile") && active.summary(profileCount: 0, now: now).detail.hasSuffix(" · No profiles yet"))
        try check(!active.needsSignIn(now: now) && active.title == "company-sso" && active.portal == "example.awsapps.com" && active.isSSO)
        try check(AWSSignInAction.signIn.title == "Sign In" && AWSSignInAction.reauthenticate.title == "Reauthenticate" && AWSSignInAction.cancel.title == "Cancel")
        // The displayed minute turns when the time left does, not on the wall clock.
        try check(active.summary(profileCount: 6, now: now.addingTimeInterval(1)).status == "Signed in · 3 h 12 min left")
        try check(active.summary(profileCount: 6, now: now.addingTimeInterval(60)).status == "Signed in · 3 h 11 min left")

        try check(active.summary(profileCount: 6, now: now, countInDetail: false).detail == "Until about " + AWSSignInPresentation.moment(time + 3 * 3600 + 12 * 60, now: now))
        try check(signIn("signedIn").summary(profileCount: 6, now: now, countInDetail: false).detail == "End time appears after your next sign-in")
        try check(active.summary(profileCount: 0, now: now, countInDetail: false).detail.hasSuffix(" · No profiles yet"))
        let soon = signIn("signedIn", end: time + 29 * 60, estimate: true).summary(profileCount: 6, now: now)
        try check(soon.status == "Signed in · 29 min left" && soon.needsAttention && soon.action == .reauthenticate)
        try check(!signIn("signedIn", end: time + 30 * 60, estimate: true).summary(profileCount: 6, now: now).needsAttention)

        let passed = signIn("signedIn", end: time - 60, estimate: true)
        let passedSummary = passed.summary(profileCount: 6, now: now)
        try check(passed.needsSignIn(now: now) && passedSummary.status == "Session may have ended" && passedSummary.action == .signIn && passedSummary.needsAttention)
        try check(passedSummary.detail == "Expected to end about " + AWSSignInPresentation.moment(time - 60, now: now) + ". Sign in to keep 6 profiles renewing.")
        let realEnd = signIn("signedIn", kind: "console", end: time - 60, estimate: false, profiles: [profile.id]).summary(profileCount: 1, now: now)
        try check(realEnd.status == "Session ended" && realEnd.action == .signIn && realEnd.detail == "Ended " + AWSSignInPresentation.moment(time - 60, now: now) + ". Sign in to use this profile.")

        let noEnd = signIn("signedIn").summary(profileCount: 6, now: now)
        try check(noEnd.status == "Signed in" && noEnd.action == .reauthenticate && noEnd.detail == "6 profiles · End time appears after your next sign-in")

        let out = signIn("signedOut", ended: time - 600)
        let outSummary = out.summary(profileCount: 6, now: now)
        try check(out.needsSignIn(now: now) && outSummary.status == "Signed out" && outSummary.action == .signIn && outSummary.needsAttention)
        try check(outSummary.detail == "Ended " + AWSSignInPresentation.moment(time - 600, now: now) + ". Sign in to renew 6 profiles.")
        try check(signIn("signedOut").summary(profileCount: 1, now: now).detail == "Sign in to renew 1 profile.")
        try check(signIn("signedOut", profiles: []).summary(profileCount: 0, now: now).detail == "Sign in, then add profiles.")

        let unknownSignIn = signIn("unknown")
        let unknown = unknownSignIn.summary(profileCount: 6, now: now)
        try check(unknown.status == "Sign-in status unknown" && unknown.action == .signIn && unknown.detail == "Sign in to renew 6 profiles.")
        try check(signIn("arbitrary").state == "unknown" && signIn("arbitrary").needsSignIn(now: now))
        let running = signIn("signingIn")
        try check(!running.needsSignIn(now: now) && running.summary(profileCount: 6, now: now) == .init(status: "Signing in…", detail: "Finish signing in in your browser.", needsAttention: false, action: .cancel, brief: "Signing in… · finish in your browser"))
        // One line for a header: the state, then its time.
        try check(activeSummary.brief == "Signed in · 3 h 12 min left · until about " + AWSSignInPresentation.moment(time + 3 * 3600 + 12 * 60, now: now))
        try check(outSummary.brief == "Signed out · ended " + AWSSignInPresentation.moment(time - 600, now: now) && signIn("signedOut").summary(profileCount: 1, now: now).brief == "Signed out")
        try check(passedSummary.brief == "Session may have ended · expected about " + AWSSignInPresentation.moment(time - 60, now: now) && realEnd.brief == "Session ended · " + AWSSignInPresentation.moment(time - 60, now: now))
        try check(noEnd.brief == "Signed in" && unknown.brief == "Sign-in status unknown")
        // What kind of sign-in it is, and which sign-ins the service checks.
        try check(active.kindLine() == "SSO · example.awsapps.com" && signIn("signedOut", extra: ["name": ""]).kindLine() == "SSO · us-east-1")
        try check(active.checksAutomatically && unknownSignIn.checksAutomatically && !out.checksAutomatically && !running.checksAutomatically)

        // A console login reports AWS's real end and names its identity.
        let consoleSignIn = signIn("signedIn", kind: "console", end: time + 11 * 3600, profiles: [profile.id])
        let consoleSummary = consoleSignIn.summary(profileCount: 1, now: now, identity: "111111111111 · alice")
        try check(!consoleSignIn.isSSO && !consoleSignIn.endIsEstimate && !consoleSignIn.canConfigure && consoleSignIn.title == "admin")
        try check(consoleSummary.brief == "Signed in · 11 h left · until " + AWSSignInPresentation.moment(time + 11 * 3600, now: now))
        try check(consoleSignIn.kindLine(identity: "111111111111 · alice") == "Console login · 111111111111 · alice" && consoleSignIn.kindLine() == "Console login · alice")
        try check(consoleSummary.status == "Signed in · 11 h left" && consoleSummary.detail == "Until " + AWSSignInPresentation.moment(time + 11 * 3600, now: now) + " · 111111111111 · alice")
        try check(signIn("signedOut", kind: "console", profiles: [profile.id]).summary(profileCount: 1, now: now).detail == "Sign in to use this profile.")
        try check(active.endIsEstimate && signIn("signedIn", end: time + 60).endIsEstimate)

        // The start payload is the service's own, reduced to the keys it documents.
        try check(NSDictionary(dictionary: active.start).isEqual(to: ["profileId": "a"]))
        try check(NSDictionary(dictionary: signIn("signedOut", profiles: [], extra: ["start": ["ssoSession": "company-sso", "restart": true, "other": 1]]).start).isEqual(to: ["ssoSession": "company-sso"]))
        try check(NSDictionary(dictionary: signIn("signedOut", extra: ["start": [String: Any]()]).start).isEqual(to: ["profileId": "a"]))
        try check(NSDictionary(dictionary: signIn("signedOut", profiles: [], extra: ["start": "bad"]).start).isEqual(to: ["ssoSession": "company-sso"]))
        try check(signIn("signedOut", profiles: [], extra: ["start": [String: Any](), "name": ""]).start.isEmpty)
        // A sign-in that must not start sharing keeps the service's flag.
        try check(NSDictionary(dictionary: signIn("signedOut", extra: ["start": ["profileId": "a", "enroll": false]]).start).isEqual(to: ["profileId": "a", "enroll": false]))
        try check(signIn("signedOut", extra: ["start": ["profileId": "a", "enroll": true]]).start["enroll"] == nil)
        try check(signIn("signedOut", extra: ["name": ""]).title == "example.awsapps.com")

        // Sorted by title without regard to case, then by id.
        let sorted = AWSSignInPresentation.signIns(catalog: ["signIns": [
            ["id": "3", "kind": "sso", "name": "beta"], ["id": "2", "kind": "sso", "name": "Alpha"], ["id": "1", "kind": "sso", "name": "alpha"],
            ["id": "4", "kind": "console", "name": "Zed"]]])!
        try check(sorted.map(\.id) == ["1", "2", "3", "4"])

        // Session length: presets, a custom entry and its bounds.
        try check(signIn("signedIn", extra: ["duration": 36000.0, "durationSource": "custom"]).lengthDescription == "10 hours (set by you)")
        try check(!signIn("signedIn", extra: ["duration": 36000.0]).hasPresetDuration && signIn("signedIn", extra: ["duration": 43200.0]).hasPresetDuration)
        try check(signIn("signedIn", extra: ["duration": 60.0]).duration == AWSSignInPresentation.defaultDuration)
        try check(AWSSignInPresentation.customDuration("15", unit: 0).seconds == 900 && AWSSignInPresentation.customDuration("14", unit: 0).error == "Enter at least 15 minutes.")
        try check(AWSSignInPresentation.customDuration("90", unit: 2).seconds == 7_776_000 && AWSSignInPresentation.customDuration("91", unit: 2).error == "Enter at most 90 days.")
        try check(AWSSignInPresentation.customDuration(" 1,5 ", unit: 1).seconds == 5400 && AWSSignInPresentation.customDuration("0.25", unit: 1).seconds == 900)
        for invalid in ["", " ", "ten", "-1", "0", "1e2", "1.2.3", "٣"] {
            let entry = AWSSignInPresentation.customDuration(invalid, unit: 1)
            try check(entry.seconds == nil && entry.error == "Enter a number, such as 10.")
        }
        try check(AWSSignInPresentation.customDuration("10", unit: 7).seconds == nil)
        for (seconds, text, unit) in [(900.0, "15", 0), (3600.0, "1", 1), (36000.0, "10", 1), (5400.0, "90", 0), (86400.0, "1", 2), (7_776_000.0, "90", 2)] {
            let entry = AWSSignInPresentation.lengthEntry(seconds)
            try check(entry.text == text && entry.unit == unit && AWSSignInPresentation.customDuration(entry.text, unit: entry.unit).seconds == seconds)
        }

        // The status line is shown by what the sign-ins say, not by its words.
        func fixtureSignIn(_ state: String, signedInAt: Double? = nil) -> AWSSignInPresentation {
            var value: [String: Any] = ["id": "fixture", "kind": "sso", "name": "fixture", "state": state, "profileIds": ["p"]]
            if let signedInAt { value["signedInAt"] = signedInAt; value["expectedEnd"] = signedInAt + 8 * 3600 }
            return AWSSignInPresentation.signIns(catalog: ["signIns": [value]])![0]
        }
        let lineNow = Date(timeIntervalSince1970: 1_800_000_000), stamp = lineNow.timeIntervalSince1970
        let lineOut = fixtureSignIn("signedOut"), inEarlier = fixtureSignIn("signedIn", signedInAt: stamp - 3600), inLater = fixtureSignIn("signedIn", signedInAt: stamp - 10)
        func line(_ phase: String, _ before: AWSSignInPresentation?, _ after: AWSSignInPresentation?, all: [AWSSignInPresentation] = []) -> AWSStatusLine {
            AWSSignInPresentation.statusLine(phase: phase, attempt: before.map { ($0, after) }, now: lineNow)
        }
        // A problem word in a healthy state is not a problem.
        try check(!line("No failed checks remain. Nothing was denied.", lineOut, inLater).needsAttention && line("AWS sign-in failed.", lineOut, inLater).shown.isEmpty)
        try check(!line("AWS sign-in failed. Try again.", nil, nil, all: [inLater]).needsAttention)
        // The service saying its sentence is a problem shows it, with no
        // attempt tracked and every sign-in healthy. Its saying nothing
        // changes nothing, and there is never a line without a sentence.
        func flaggedLine(_ phase: String, _ flagged: Bool, all: [AWSSignInPresentation]) -> AWSStatusLine {
            AWSSignInPresentation.statusLine(phase: phase, flagged: flagged, attempt: nil, now: lineNow)
        }
        let failure = "AWS sign-in did not finish. Try Sign In again."
        try check(flaggedLine(failure, true, all: [inLater]) == AWSStatusLine(text: failure, needsAttention: true) && flaggedLine(failure, true, all: [inLater]).shown == failure)
        try check(flaggedLine(failure, true, all: []).needsAttention && !flaggedLine(failure, false, all: [inLater]).needsAttention && flaggedLine(failure, false, all: [inLater]).shown.isEmpty)
        try check(!flaggedLine("", true, all: [inLater]).needsAttention && flaggedLine("", true, all: [inLater]).shown.isEmpty)
        try check(AWSSignInPresentation.statusLine(phase: failure, flagged: true, attempt: (lineOut, inLater), now: lineNow).needsAttention)
        try check(!flaggedLine("Complete AWS sign-in in your browser on this Mac.", false, all: [inLater]).needsAttention)
        // A cheerful sentence about a sign-in that did not sign in is one.
        try check(line("All done.", lineOut, lineOut).needsAttention && line("All done.", lineOut, lineOut).shown == "All done.")
        try check(line("SSO session signed in.", inEarlier, inEarlier).needsAttention && !line("SSO session signed in.", inEarlier, inLater).needsAttention)
        try check(line("Signed in.", lineOut, nil).needsAttention)
        // With no attempt tracked and nothing flagged, another sign-in being
        // signed out never shows a success or progress sentence.
        let cheerful = "SSO session signed in. Its profiles can renew access on this Mac."
        try check(!line(cheerful, nil, nil).needsAttention && line(cheerful, nil, nil).shown.isEmpty && line(cheerful, nil, nil).text == cheerful)
        try check(flaggedLine(cheerful, false, all: [inLater, lineOut]).shown.isEmpty && flaggedLine("Complete AWS sign-in in your browser on this Mac.", false, all: [lineOut]).shown.isEmpty)
        try check(flaggedLine(failure, true, all: [inLater, lineOut]).shown == failure)
        try check(!line("Finish in your browser.", lineOut, fixtureSignIn("signingIn")).needsAttention && !line("", lineOut, lineOut).needsAttention && line("", lineOut, lineOut).shown.isEmpty)

        // Disclosure: collapsed until chosen, remembered per sign-in.
        let store = AWSSignInDisclosureStore.memory()
        try check(!store.isExpanded("one"))
        store.setExpanded("one", true)
        try check(store.isExpanded("one") && !store.isExpanded("two"))
        store.setExpanded("one", false)
        try check(!store.isExpanded("one") && !AWSSignInDisclosureStore.memory().isExpanded("one"))
        return checks
    }
}
