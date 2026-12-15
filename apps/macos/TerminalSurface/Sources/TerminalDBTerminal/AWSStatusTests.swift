import Foundation

enum AWSStatusTests {
    static func run() throws -> Int {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool) throws {
            guard value() else { throw PeerFailure("An AWS cached status regression failed after \(checks) checks.") }
            checks += 1
        }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let expiry = now.timeIntervalSince1970 + 60
        func profile(_ name: String, account: String) -> AWSProfileDescriptor {
            AWSProfileDescriptor(name: name, kind: "sso", region: "us-east-1", ssoStartURL: "https://example.awsapps.com/start",
                                 ssoRegion: "us-east-1", accountID: account, roleName: "ReadOnly", ssoSessionName: "shared-session")
        }
        func object(_ descriptor: AWSProfileDescriptor) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(descriptor)) as! [String: Any]
        }
        let native = profile("native", account: "111111111111"), alias = profile("native-alias", account: "111111111111")
        let receiver = profile("received", account: "222222222222"), incoming = profile("available", account: "333333333333")
        func account(_ descriptor: AWSProfileDescriptor) throws -> [String: Any] {
            ["profileId": descriptor.id, "descriptor": try object(descriptor), "available": true,
             "expires": expiry, "status": "Ready", "sourceNames": ["Fixture Mac"]]
        }
        let catalog: [String: Any] = [
            "profiles": try [object(native), object(alias)], "configuredProfileIDs": [native.id], "sources": [],
            "accounts": try [account(receiver), account(incoming)],
            "installed": [["profileId": receiver.id, "targetName": "received", "descriptor": try object(receiver), "source": false]],
            "sourceChecks": [native.id: ["state": "ready", "checkedAt": now.timeIntervalSince1970, "expiresAt": expiry]],
            "authentication": [native.id: ["state": "expired", "expiresAt": now.timeIntervalSince1970 - 10]]
        ]
        let summary = TDBAWSStatusModel.summary(catalog, now: now)
        try check(summary["configuredCount"] as? Int == 2 && summary["readyCount"] as? Int == 2)
        try check(summary["attentionCount"] as? Int == 0 && summary["state"] as? String == "ready")
        try check(summary["title"] as? String == "AWS · 2 ready")
        // A received but unmapped copy cannot authenticate an unchecked native
        // alias; selecting the correct AWS provider remains an explicit action.
        var unverified = catalog
        unverified["sourceChecks"] = [:]
        unverified["accounts"] = try [account(native), account(receiver), account(incoming)]
        try check(TDBAWSStatusModel.summary(unverified, now: now)["readyCount"] as? Int == 1)
        var nativeSource = unverified
        nativeSource["sources"] = [native.id]
        var incomingNative = try account(native)
        incomingNative["incomingAvailable"] = true; incomingNative["incomingSourceNames"] = ["Fixture Mac"]
        incomingNative["incomingExpires"] = expiry - 30
        nativeSource["accounts"] = try [incomingNative, account(receiver)]
        for checkState in ["ready", "checking", "signInRequired"] {
            nativeSource["sourceChecks"] = [native.id: ["state": checkState, "expiresAt": now.timeIntervalSince1970 - 1]]
            try check(TDBAWSStatusModel.summary(nativeSource, now: now)["readyCount"] as? Int == 1)
        }
        nativeSource["sourceChecks"] = [native.id: ["state": "checking"]]
        try check(TDBAWSStatusModel.summary(nativeSource, now: now)["readyCount"] as? Int == 1)
        let recoveryRow = AWSProfilePresentation.rows(catalog: nativeSource).first { $0.id == native.id }!
        try check(recoveryRow.needsIncomingSourceRecovery(isSource: true, now: now))
        try check(!recoveryRow.needsIncomingSourceRecovery(isSource: true, now: now.addingTimeInterval(31)))
        try check(TDBAWSStatusModel.summary(nativeSource, now: now.addingTimeInterval(31))["readyCount"] as? Int == 1)
        var denied = catalog
        denied["sourceChecks"] = [native.id: ["state": "accessDenied", "expiresAt": expiry]]
        let deniedSummary = TDBAWSStatusModel.summary(denied, now: now)
        try check(deniedSummary["readyCount"] as? Int == 1 && deniedSummary["attentionCount"] as? Int == 1)
        try check(deniedSummary["state"] as? String == "attention")
        try check(deniedSummary["title"] as? String == "AWS · Access denied")
        var renewable = catalog
        renewable["sourceChecks"] = [native.id: ["state": "signInRequired", "expiresAt": expiry]]
        try check(TDBAWSStatusModel.summary(renewable, now: now)["readyCount"] as? Int == 2)
        try check(TDBAWSStatusModel.summary(renewable, now: now)["attentionCount"] as? Int == 1)
        try check(TDBAWSStatusModel.summary(renewable, now: now)["title"] as? String == "AWS · Sign-in needed")
        var network = catalog
        network["sourceChecks"] = [native.id: ["state": "networkUnavailable", "expiresAt": expiry]]
        try check(TDBAWSStatusModel.summary(network, now: now)["readyCount"] as? Int == 2)
        try check(TDBAWSStatusModel.summary(network, now: now)["title"] as? String == "AWS · Connection issue")
        try check(TDBAWSStatusModel.summary(catalog, now: now.addingTimeInterval(61))["readyCount"] as? Int == 0)
        try check(TDBAWSStatusModel.summary([:], now: now)["state"] as? String == "unavailable")
        try check(TDBAWSStatusModel.summary(["profiles": ["invalid"], "accounts": [], "installed": []], now: now)["state"] as? String == "unavailable")
        try check(TDBAWSStatusModel.summary(catalog, now: Date(timeIntervalSince1970: .nan))["state"] as? String == "unavailable")
        let empty: [String: Any] = ["profiles": [], "accounts": [], "installed": []]
        try check(TDBAWSStatusModel.summary(empty, now: now)["configuredCount"] as? Int == 0)
        try check(TDBAWSStatusModel.summary(empty, now: now)["state"] as? String == "empty")

        // Profiles configured and nobody signed in: the next step is to
        // sign in, and it is not a problem to call out.
        var idle: [String: Any] = ["profiles": try [object(native)], "configuredProfileIDs": [native.id], "sources": [], "accounts": [], "installed": []]
        func signInEntry(_ state: String) -> [String: Any] { ["id": String(repeating: "c", count: 64), "kind": "sso", "name": "shared-session", "state": state, "profileIds": [native.id]] }
        idle["signIns"] = [signInEntry("signedOut")]
        let signedOutSummary = TDBAWSStatusModel.summary(idle, now: now)
        try check(signedOutSummary["title"] as? String == "AWS · Sign in" && signedOutSummary["detail"] as? String == "Not signed in to AWS on this workstation. Click to sign in.")
        try check(signedOutSummary["state"] as? String == "unknown" && signedOutSummary["attentionCount"] as? Int == 0 && signedOutSummary["readyCount"] as? Int == 0 && signedOutSummary["configuredCount"] as? Int == 1)
        idle["signIns"] = [signInEntry("signedOut"), signInEntry("unknown")]
        try check(TDBAWSStatusModel.summary(idle, now: now)["title"] as? String == "AWS · Sign in")
        // Someone signed in or signing in: the automatic checks follow.
        for state in ["signedIn", "signingIn"] {
            idle["signIns"] = [signInEntry("signedOut"), signInEntry(state)]
            let waiting = TDBAWSStatusModel.summary(idle, now: now)
            try check(waiting["title"] as? String == "AWS · Not checked" && waiting["state"] as? String == "unknown")
            try check(waiting["detail"] as? String == "AWS access on this workstation has not been checked yet. Checks run automatically after sign-in.")
        }
        // A check in progress says so, whoever is signed in.
        idle["signIns"] = [signInEntry("signedOut")]
        idle["sourceChecks"] = [native.id: ["state": "checking", "checkedAt": now.timeIntervalSince1970]]
        let checkingSummary = TDBAWSStatusModel.summary(idle, now: now)
        try check(checkingSummary["title"] as? String == "AWS · Checking" && checkingSummary["detail"] as? String == "AWS access checks are in progress." && checkingSummary["state"] as? String == "unknown")
        // A session that ended still needs attention, as before.
        idle["sourceChecks"] = [native.id: ["state": "signInRequired", "checkedAt": now.timeIntervalSince1970]]
        try check(TDBAWSStatusModel.summary(idle, now: now)["title"] as? String == "AWS · Sign-in needed" && TDBAWSStatusModel.summary(idle, now: now)["state"] as? String == "attention")
        // A catalog from before sign-ins were listed keeps its wording.
        idle["sourceChecks"] = nil; idle["signIns"] = nil
        try check(TDBAWSStatusModel.summary(idle, now: now)["title"] as? String == "AWS · Not checked")
        idle["signIns"] = [[String: Any]]()
        try check(TDBAWSStatusModel.summary(idle, now: now)["title"] as? String == "AWS · Not checked")

        let cache = SharedAWSStatusCache()
        try check(cache.envelope(now: now)["state"] as? String == "loading")
        try check(cache.replace(catalog, ticket: cache.ticket(), now: now))
        try check(cache.envelope(now: now)["state"] as? String == "ready")
        let pastExpiry = cache.envelope(now: now.addingTimeInterval(61))
        try check((pastExpiry["summary"] as? [String: Any])?["readyCount"] as? Int == 0)
        let stale = cache.envelope(now: now.addingTimeInterval(91))
        try check(stale["state"] as? String == "stale" && stale["stale"] as? Bool == true)
        try check((stale["summary"] as? [String: Any])?["title"] as? String != "AWS · 2 ready")
        try check(cache.envelope(now: now.addingTimeInterval(-2))["state"] as? String == "stale")
        let oldTicket = cache.ticket(); cache.invalidate()
        try check(!cache.replace(catalog, ticket: oldTicket, now: now))
        try check(cache.envelope(now: now)["state"] as? String == "stale")
        cache.unavailable(ticket: cache.ticket())
        try check(cache.envelope(now: now)["state"] as? String == "unavailable")
        try check(TDBAWSStatusModel.fallback(state: "disconnected")["title"] as? String == "AWS · Reconnecting")
        var unexpected = catalog
        unexpected["credentials"] = ["AccessKeyId": "tdb-test-must-not-enter-status"]
        unexpected["authentication"] = [native.id: ["state": "current", "accessToken": "tdb-test-must-not-enter-status"]]
        try check(cache.replace(unexpected, ticket: cache.ticket(), now: now))
        let encoded = try JSONSerialization.data(withJSONObject: cache.envelope(now: now))
        try check(!String(decoding: encoded, as: UTF8.self).contains("tdb-test-must-not-enter-status"))
        try check(cache.envelope(now: now)["loginExpiresAt"] == nil)
        try check(cache.replace(nativeSource, ticket: cache.ticket(), now: now))
        try check(((cache.envelope(now: now)["catalog"] as? [String: Any])?["accounts"] as? [[String: Any]])?.first?["incomingAvailable"] as? Bool == true)
        try check(((cache.envelope(now: now)["catalog"] as? [String: Any])?["accounts"] as? [[String: Any]])?.first?["incomingExpires"] as? Double == expiry - 30)

        // Every UI reads the catalog through this cache, so the sign-in keys
        // must survive it, field by field, and nothing else may ride along.
        let sessionID = String(repeating: "a", count: 64)
        let signIn: [String: Any] = [
            "id": sessionID, "kind": "sso", "name": "shared-session", "detail": "example.awsapps.com",
            "startURL": "https://example.awsapps.com/start", "region": "us-east-1", "profileIds": [native.id, alias.id].sorted(),
            "state": "signedIn", "signedInAt": now.timeIntervalSince1970 - 600, "expectedEnd": now.timeIntervalSince1970 + 3000,
            "endIsEstimate": true, "endedAt": now.timeIntervalSince1970 - 900, "duration": 3600.0, "durationSource": "learned",
            "canRestart": true, "canConfigure": true, "editable": true,
            "start": ["ssoSession": "shared-session", "accessToken": "tdb-test-must-not-enter-status"],
            "accessToken": "tdb-test-must-not-enter-status", "refreshToken": ["tdb-test-must-not-enter-status"]]
        let console: [String: Any] = [
            "id": receiver.id, "kind": "console", "name": "console", "detail": "synthetic", "startURL": "", "region": "",
            "profileIds": [receiver.id], "state": "signedIn", "endIsEstimate": true, "canRestart": false, "canConfigure": true,
            "signedInAt": now.timeIntervalSince1970 - 300, "expectedEnd": now.timeIntervalSince1970 + 42_900, "duration": 43_200.0, "durationSource": "default",
            "editable": false, "start": ["profileId": receiver.id, "enroll": false, "descriptor": ["secret": "tdb-test-must-not-enter-status"]],
            // A field of the wrong type is dropped rather than passed through.
            "endedAt": "tdb-test-must-not-enter-status", "canRestartReason": "tdb-test-must-not-enter-status"]
        var full = catalog
        // A console sign-in still in the browser has no profile and nothing to start.
        let pendingID = String(repeating: "b", count: 64)
        let pendingEntry: [String: Any] = [
            "id": pendingID, "kind": "console", "name": "new-console", "detail": "", "startURL": "", "region": "",
            "profileIds": [String](), "state": "signingIn", "endIsEstimate": true, "duration": 43_200.0, "durationSource": "default",
            "canRestart": false, "canConfigure": false, "editable": false, "start": [String: Any]()]
        full["signIns"] = [signIn, pendingEntry, console]
        full["ssoSessions"] = [["id": sessionID, "name": "shared-session", "startURL": "https://example.awsapps.com/start",
                                "profileIds": [native.id], "state": "signedIn", "signedInAt": now.timeIntervalSince1970 - 600,
                                "expectedEnd": now.timeIntervalSince1970 + 3000, "duration": 3600.0, "durationSource": "learned",
                                "canRestart": true, "clientSecret": "tdb-test-must-not-enter-status"]]
        full["configWritable"] = false
        full["phase"] = "AWS sign-in did not finish. Try Sign In again."; full["phaseNeedsAttention"] = true
        full["configBackupDirectory"] = "/Users/fixture/Library/Application Support/TerminalDB/aws-profiles/backups"
        full["configIssue"] = "The AWS configuration folder is read-only."
        full["pendingSignIn"] = ["id": sessionID, "kind": "console", "name": "new-console", "attempt": "00000000-0000-4000-8000-000000000001", "dpopKey": "tdb-test-must-not-enter-status"]
        full["authentication"] = [native.id: ["state": "current", "sessionId": sessionID, "sessionName": "shared-session"]]
        full["signInSecrets"] = ["tdb-test-must-not-enter-status"]
        try check(cache.replace(full, ticket: cache.ticket(), now: now))
        let fullEnvelope = cache.envelope(now: now)
        let cached = fullEnvelope["catalog"] as? [String: Any] ?? [:]
        try check(fullEnvelope["state"] as? String == "ready")
        let serialized = String(decoding: try JSONSerialization.data(withJSONObject: fullEnvelope), as: UTF8.self)
        try check(!serialized.contains("tdb-test-must-not-enter-status") && serialized.contains("shared-session"))
        let cachedSignIns = cached["signIns"] as? [[String: Any]] ?? []
        try check(cachedSignIns.count == 3)
        try check(NSDictionary(dictionary: cachedSignIns[1]).isEqual(to: pendingEntry))
        try check((cachedSignIns[1]["start"] as? [String: Any])?.isEmpty == true && (cachedSignIns[1]["profileIds"] as? [String])?.isEmpty == true && cachedSignIns[1]["editable"] as? Bool == false)
        var expected = signIn
        expected["start"] = ["ssoSession": "shared-session"]; expected.removeValue(forKey: "accessToken"); expected.removeValue(forKey: "refreshToken")
        try check(NSDictionary(dictionary: cachedSignIns.first ?? [:]).isEqual(to: expected))
        var expectedConsole = console
        expectedConsole["start"] = ["profileId": receiver.id, "enroll": false]
        expectedConsole.removeValue(forKey: "endedAt"); expectedConsole.removeValue(forKey: "canRestartReason")
        try check(NSDictionary(dictionary: cachedSignIns.last ?? [:]).isEqual(to: expectedConsole))
        // Booleans stay booleans and numbers stay numbers through the cache.
        try check(cachedSignIns.first?["endIsEstimate"] as? Bool == true && cachedSignIns.last?["endIsEstimate"] as? Bool == true)
        // A console sign-in's estimate and length reach every window too.
        try check(cachedSignIns.last?["expectedEnd"] as? Double == now.timeIntervalSince1970 + 42_900 && cachedSignIns.last?["signedInAt"] as? Double == now.timeIntervalSince1970 - 300)
        try check(cachedSignIns.last?["duration"] as? Double == 43_200 && cachedSignIns.last?["durationSource"] as? String == "default" && cachedSignIns.last?["canConfigure"] as? Bool == true)
        try check(cachedSignIns.first?["expectedEnd"] as? Double == now.timeIntervalSince1970 + 3000)
        let cachedSessions = cached["ssoSessions"] as? [[String: Any]] ?? []
        try check(cachedSessions.count == 1 && cachedSessions[0]["id"] as? String == sessionID && cachedSessions[0]["state"] as? String == "signedIn")
        try check(cachedSessions[0]["expectedEnd"] as? Double == now.timeIntervalSince1970 + 3000 && cachedSessions[0]["canRestart"] as? Bool == true)
        try check(cachedSessions[0]["profileIds"] as? [String] == [native.id] && cachedSessions[0]["clientSecret"] == nil)
        try check(cached["configWritable"] as? Bool == false && cached["configIssue"] as? String == "The AWS configuration folder is read-only.")
        // What the service says about its own sentence survives the cache,
        // as a boolean. Anything else is dropped, not guessed at.
        try check(cached["phaseNeedsAttention"] as? Bool == true && cached["phase"] as? String == "AWS sign-in did not finish. Try Sign In again.")
        for (sent, expected) in [(false, false), ("true", nil), (1, nil), (NSNull(), nil)] as [(Any, Bool?)] {
            var flagged = full; flagged["phaseNeedsAttention"] = sent; flagged["phase"] = "Complete AWS sign-in in your browser on this Mac."
            let flagCache = SharedAWSStatusCache()
            try check(flagCache.replace(flagged, ticket: flagCache.ticket(), now: now))
            let flagCatalog = flagCache.envelope(now: now)["catalog"] as? [String: Any] ?? [:]
            try check(flagCatalog["phaseNeedsAttention"] as? Bool == expected && flagCatalog["phase"] as? String == "Complete AWS sign-in in your browser on this Mac.")
            try check(expected != nil || flagCatalog["phaseNeedsAttention"] == nil)
        }
        // The backups folder survives the cache, so the windows that read
        // only the cached status can show it. Anything that is not a plain
        // absolute path is dropped.
        try check(cached["configBackupDirectory"] as? String == "/Users/fixture/Library/Application Support/TerminalDB/aws-profiles/backups")
        try check(serialized.contains("configBackupDirectory"))
        for invalid in ["relative/backups", "", "/line\nbreak", "/" + String(repeating: "a", count: 4096), 7, ["/list"], true] as [Any] {
            var odd = full; odd["configBackupDirectory"] = invalid
            let oddCache = SharedAWSStatusCache()
            try check(oddCache.replace(odd, ticket: oddCache.ticket(), now: now))
            let oddCatalog = oddCache.envelope(now: now)["catalog"] as? [String: Any] ?? [:]
            try check(oddCatalog["configBackupDirectory"] == nil && oddCatalog["configWritable"] as? Bool == false)
        }
        // Another Mac is never sent the path, in a status or a catalog reply.
        let forPeer = SharedAWSRemotePolicy.reply(fullEnvelope, local: false)
        try check((forPeer["catalog"] as? [String: Any])?["configBackupDirectory"] == nil && (forPeer["catalog"] as? [String: Any])?.count == cached.count - 1 && forPeer["state"] as? String == "ready")
        try check(SharedAWSRemotePolicy.reply(full, local: false)["configBackupDirectory"] == nil && SharedAWSRemotePolicy.reply(full, local: false).count == full.count - 1)
        try check((SharedAWSRemotePolicy.reply(fullEnvelope, local: true)["catalog"] as? [String: Any])?["configBackupDirectory"] != nil && SharedAWSRemotePolicy.reply(full, local: true)["configBackupDirectory"] != nil)
        try check((cached["pendingSignIn"] as? [String: Any])?["name"] as? String == "new-console" && (cached["pendingSignIn"] as? [String: Any])?.count == 4)
        try check((cached["authentication"] as? [String: [String: Any]])?[native.id]?["sessionId"] as? String == sessionID)
        try check(cached["signInSecrets"] == nil)
        // A catalog from an older service simply has no sign-in keys.
        try check(cache.replace(catalog, ticket: cache.ticket(), now: now))
        let olderCatalog = cache.envelope(now: now)["catalog"] as? [String: Any] ?? [:]
        try check(olderCatalog["signIns"] == nil && olderCatalog["configWritable"] == nil && olderCatalog["configIssue"] == nil)
        try check(olderCatalog["phaseNeedsAttention"] == nil)

        var lease = PeerControlLease()
        let generation = lease.acquire("paired-viewer")
        try check(SharedAWSRemotePolicy.controls(attached: true, lease: lease, principal: "paired-viewer", generation: generation))
        try check(!SharedAWSRemotePolicy.controls(attached: false, lease: lease, principal: "paired-viewer", generation: generation))
        try check(!SharedAWSRemotePolicy.controls(attached: true, lease: lease, principal: "other-viewer", generation: generation))
        _ = lease.acquire("new-controller")
        try check(!SharedAWSRemotePolicy.controls(attached: true, lease: lease, principal: "paired-viewer", generation: generation))
        try check(!SharedAWSRemotePolicy.controls(attached: true, lease: lease, principal: "new-controller", generation: nil))
        for operation in ["aws.credentials", "aws.signIn.start", "aws.signIn.cancel", "aws.sync.export", "aws.sync.import", "aws.share"] {
            try check(!SharedAWSRemotePolicy.remoteManagement.contains(operation))
        }
        // Editing the AWS configuration and listing a sign-in's accounts are
        // for the Mac that owns the configuration. A paired Mac, controlling
        // the session or not, is refused before the service sees the request.
        let localOnly = ["aws.signIn.save", "aws.signIn.delete", "aws.sso.directory", "aws.profile.add", "aws.console.add",
                         "aws.profile.update", "aws.profile.delete", "aws.session.configure"]
        for operation in localOnly {
            try check(!SharedAWSRemotePolicy.allowsRemote(operation) && !SharedAWSRemotePolicy.remoteManagement.contains(operation))
            try check(!SharedAWSRemotePolicy.readOperations.contains(operation))
            try check((SharedAWSRemotePolicy.capabilities(local: true, controlling: false)["allowedOperations"] as? [String])?.contains(operation) == true)
            try check((SharedAWSRemotePolicy.capabilities(local: false, controlling: true)["allowedOperations"] as? [String])?.contains(operation) == false)
        }
        try check((SharedAWSRemotePolicy.capabilities(local: false, controlling: false)["allowedOperations"] as? [String])?.isEmpty == true)
        for operation in ["aws.status", "aws.catalog", "aws.check", "aws.refresh", "aws.use", "aws.source.enable", "aws.remove"] {
            try check(SharedAWSRemotePolicy.allowsRemote(operation))
        }
        for operation in ["aws.signIn.start", "aws.signIn.cancel", "aws.credentials", "aws.sync.export", "aws.unknown", ""] {
            try check(!SharedAWSRemotePolicy.allowsRemote(operation))
        }
        // The configuration edits are not safe to repeat, so a retried
        // request is answered from its receipt. A listing is just read again.
        for operation in SharedAWSRemotePolicy.localConfiguration { try check(SharedAWSRemotePolicy.receiptOperations.contains(operation)) }
        try check(!SharedAWSRemotePolicy.receiptOperations.contains("aws.sso.directory"))
        try check(!SharedAWSRemotePolicy.receiptOperations.contains("aws.credentials"))
        try check(!SharedAWSRemotePolicy.receiptOperations.contains("aws.sync.export"))
        let observer = SharedAWSRemotePolicy.capabilities(local: false, controlling: false)
        try check(observer["canManage"] as? Bool == false && observer["requiresControl"] as? Bool == true)
        let controller = SharedAWSRemotePolicy.capabilities(local: false, controlling: true)
        try check(Set(controller["allowedOperations"] as? [String] ?? []) == SharedAWSRemotePolicy.remoteManagement)
        try check(controller["canSignIn"] as? Bool == false)
        try check(SharedAWSRemotePolicy.capabilities(local: true, controlling: false)["canSignIn"] as? Bool == true)
        let receipts = PeerReceipts()
        receipts.remember(principal: "paired-viewer", request: "one-action", result: ["accepted": true])
        try check(receipts.result(principal: "paired-viewer", request: "one-action")?["accepted"] as? Bool == true)
        try check(receipts.result(principal: "other-viewer", request: "one-action") == nil)
        receipts.remember(principal: "paired-viewer", request: "rejected-action", result: ["code": "control-required"])
        _ = lease.acquire("paired-viewer")
        try check(receipts.result(principal: "paired-viewer", request: "rejected-action")?["code"] as? String == "control-required")
        let flights = PeerRequestFlights()
        let samePrincipalRequest = "paired-viewer:stable-client:pending-action"
        flights.insert(samePrincipalRequest, operation: "aws.use", now: 10)
        flights.expire(samePrincipalRequest, now: 71)
        try check(flights.contains(samePrincipalRequest) && flights.count == 1)
        // A reconnected client presents the same principal/request scope and
        // remains ineligible to enqueue, while another principal stays separate.
        try check(flights.contains("paired-viewer:stable-client:pending-action"))
        try check(!flights.contains("other-viewer:stable-client:pending-action"))
        flights.remove(samePrincipalRequest)
        try check(!flights.contains(samePrincipalRequest) && flights.count == 0)
        flights.insert("read-request", operation: "health.ping", now: 10)
        flights.expire("read-request", now: 69)
        try check(flights.contains("read-request"))
        flights.expire("read-request", now: 71)
        try check(!flights.contains("read-request"))
        return checks
    }
}
