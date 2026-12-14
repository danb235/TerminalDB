import Foundation
import Darwin
import CryptoKit

enum AWSProfileConfigurationTests {
    static func run(root: URL) throws -> Int {
        let base = root.appendingPathComponent("aws-configuration")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let config = base.appendingPathComponent("config")
        let managed = AWSProfileConfiguration(configURL: config, root: base.appendingPathComponent("managed"), ssoCacheURL: base.appendingPathComponent("sso-cache"))
        var count = 0
        func check(_ value: @autoclosure () throws -> Bool) throws {
            guard try value() else { throw PeerFailure("An AWS profile configuration regression failed after \(count) checks.") }; count += 1
        }
        func rejected(_ operation: () throws -> Void) -> Bool { do { try operation(); return false } catch { return true } }
        func write(_ text: String) throws { try Data(text.utf8).write(to: config); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path) }
        let original = """
        # Keep this ordinary configuration exactly.
        [default]
        region = us-west-2
        output = json

        [profile workspace] # ordinary header comment
        # Preserve comments inside the chosen profile, too.
        sso_session = work-session
        sso_account_id = 123456789012
        sso_role_name = Developer
        region = us-east-1
        endpoint_url = https://unrelated-endpoint.invalid
        ca_bundle = /tmp/unrelated-ca
        plugins = unrelated

        [sso-session work-session]
        sso_start_url = https://example.awsapps.com/start
        sso_region = us-east-1
        sso_registration_scopes = sso:account:access

        [profile legacy]
        sso_start_url = https://example.awsapps.com/start
        sso_region = us-east-1
        sso_account_id = 123456789012
        sso_role_name = Developer
        region = us-west-2

        [profile web-login]
        login_session = arn:aws:iam::123456789012:user/synthetic
        region = us-east-1

        [profile static]
        aws_access_key_id = fixture-not-a-real-aws-key
        aws_secret_access_key = fixture-not-a-real-aws-secret

        [profile chained]
        sso_start_url = https://example.awsapps.com/start
        sso_region = us-east-1
        sso_account_id = 123456789012
        sso_role_name = Developer
        credential_process = /tmp/do-not-run

        """.replacingOccurrences(of: "\n", with: "\r\n")
        try write(original)
        let discovered = try managed.discover()
        try check(discovered.count == 3)
        let source = discovered.first { $0.name == "workspace" }!
        let legacy = discovered.first { $0.name == "legacy" }!
        let login = discovered.first { $0.name == "web-login" }!
        try check(source.id == legacy.id)
        try check(source.id != login.id)
        try check(try managed.configuredNames() == ["chained", "default", "legacy", "static", "web-login", "workspace"])
        func object(_ profile: AWSProfileDescriptor) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as! [String: Any]
        }
        var remoteAlias = source; remoteAlias.name = "office-access"; remoteAlias.region = "eu-west-1"
        let received: [String: Any] = ["profileId": source.id, "descriptor": try object(remoteAlias), "profileNames": ["office-access", "team-access"], "sourceNames": ["Office Mac", "Travel Mac"], "available": true, "status": "Ready", "expires": 2000000000.0]
        let genericCatalog: [String: Any] = ["profiles": try [object(source), object(legacy)], "accounts": [received]]
        let grouped = AWSProfilePresentation.rows(catalog: genericCatalog)
        try check(grouped.count == 1 && grouped[0].localNames == ["legacy", "workspace"])
        try check(grouped[0].name == "legacy" && grouped[0].hasLocalProfile)
        try check(grouped[0].sourceNames == ["Office Mac", "Travel Mac"] && grouped[0].available)
        try check(grouped[0].sharedNames.contains("team-access") && grouped[0].sharedNames.contains("office-access"))
        let beforeReconnect = AWSProfilePresentation.rows(catalog: ["profiles": try [object(source), object(legacy)]])
        try check(beforeReconnect.count == 1 && beforeReconnect[0].name == grouped[0].name && !beforeReconnect[0].available)
        let different = AWSProfileDescriptor(name: "workspace", kind: "sso", ssoStartURL: "https://another.awsapps.com/start", ssoRegion: "us-east-1", accountID: "999999999999", roleName: "Reader")
        let conflictCatalog: [String: Any] = ["profiles": try [object(source)], "accounts": [["profileId": different.id, "descriptor": try object(different), "available": true]]]
        let conflicting = AWSProfilePresentation.rows(catalog: conflictCatalog)
        try check(conflicting.count == 2 && AWSProfilePresentation.namesConflict("workspace", rows: conflicting))
        let remoteRow = conflicting.first { $0.id == different.id }!
        try check(remoteRow.suggestedName(rows: conflicting) == "workspace-9999")
        try check(remoteRow.suggestedName(rows: conflicting, occupiedNames: ["workspace", "workspace-9999", "workspace-9999-2"]) == "workspace-9999-3")
        let mapped = AWSProfilePresentation.rows(catalog: ["profiles": try [object(source)], "accounts": [received], "installed": [["profileId": source.id, "descriptor": try object(source), "targetName": "my-local-name"]]])
        try check(mapped.count == 1 && mapped[0].name == "my-local-name" && mapped[0].isInstalled)
        let twoAliases = AWSProfilePresentation.rows(catalog: ["profiles": try [object(source), object(legacy)], "installed": [["profileId": source.id, "descriptor": try object(legacy), "targetName": "legacy"]]])
        try check(twoAliases[0].suggestedAdditionalName(rows: twoAliases, occupiedNames: ["legacy", "workspace"]) == "workspace")
        let installedOnly = AWSProfilePresentation.rows(catalog: ["profiles": [], "installed": [["profileId": source.id, "descriptor": try object(source), "targetName": "workspace"], ["profileId": source.id, "descriptor": try object(source), "targetName": "workspace-2"]]])
        try check(installedOnly.count == 1 && installedOnly[0].installedNames == ["workspace", "workspace-2"])
        try check(installedOnly[0].suggestedAdditionalName(rows: installedOnly) == "workspace-3")
        try check(installedOnly[0].suggestedAdditionalName(rows: installedOnly, occupiedNames: ["workspace-3", "workspace-4"]) == "workspace-5")
        try check(!Set(installedOnly[0].installedNames).contains(installedOnly[0].suggestedAdditionalName(rows: installedOnly)))
        let privateSource = AWSProfilePresentation.rows(catalog: ["profiles": try [object(remoteAlias)], "configuredProfileIDs": [], "accounts": [received]])
        try check(privateSource.count == 1 && !privateSource[0].hasLocalProfile && privateSource[0].localNames.isEmpty)
        var unicode = different; unicode.name = String(repeating: "🖥", count: 32)
        let unicodeRows = AWSProfilePresentation.rows(catalog: ["profiles": [], "accounts": [["profileId": unicode.id, "descriptor": try object(unicode)]]])
        try check(unicodeRows.count == 1 && AWSProfileDescriptor.validName(unicodeRows[0].suggestedName(rows: unicodeRows, occupiedNames: [unicode.name])))
        var unicodeInstalled = unicodeRows[0]; unicodeInstalled.installedNames = [unicode.name]
        try check(AWSProfileDescriptor.validName(unicodeInstalled.suggestedAdditionalName(rows: [unicodeInstalled], occupiedNames: [unicode.name])))
        var malformed = try object(source); malformed["id"] = String(repeating: "0", count: 64)
        try check(AWSProfilePresentation.rows(catalog: ["profiles": [malformed]]).isEmpty)
        try check(try Data(contentsOf: config) == Data(original.utf8))
        let backing = try managed.prepareBackingConfig(source)
        let backingText = try String(contentsOf: backing, encoding: .utf8)
        try check(backingText.contains("[profile workspace]") && backingText.contains("[sso-session work-session]"))
        try check(!backingText.contains("endpoint_url") && !backingText.contains("ca_bundle") && !backingText.contains("plugins"))
        try check(!backingText.contains("static") && !backingText.contains("credential_process"))
        let aliasBacking = try managed.prepareBackingConfig(legacy)
        try check(aliasBacking != backing && (try String(contentsOf: backing, encoding: .utf8)) == backingText)
        try check(try managed.loginArguments(for: source) == ["sso", "login", "--sso-session", "work-session"])
        try check(try managed.loginArguments(for: login) == ["login", "--profile", "web-login"])
        try check(rejected { _ = try managed.install(source, targetName: "workspace", launcherPath: "/Applications/TerminalDB.app/helper") })
        let aliasReplacement = try managed.install(source, targetName: "legacy", launcherPath: "/Applications/TerminalDB.app/helper", allowReplacingSource: true)
        try check(aliasReplacement.targetName == "legacy" && aliasReplacement.descriptor.id == source.id)
        try managed.restore(aliasReplacement)
        try check(try Data(contentsOf: config) == Data(original.utf8))
        let helper = "/Applications/TerminalDB 'test' \\\".app/helper"
        let installation = try managed.install(source, targetName: "workspace", launcherPath: helper, allowReplacingSource: true)
        let changed = try String(contentsOf: config, encoding: .utf8)
        let defaultBytes = original.components(separatedBy: "[profile workspace]").first!
        let untouchedSuffix = original.components(separatedBy: "[sso-session work-session]").last!
        try check(changed.hasPrefix(defaultBytes))
        try check(changed.hasSuffix("[sso-session work-session]" + untouchedSuffix))
        let publicProfile = changed.components(separatedBy: "[profile workspace]").last!.components(separatedBy: "[sso-session work-session]").first!
        try check(!publicProfile.contains("sso_session =") && !publicProfile.contains("sso_account_id =") && !publicProfile.contains("sso_role_name ="))
        try check(publicProfile.contains("# Preserve comments") && publicProfile.contains("endpoint_url = https://unrelated-endpoint.invalid"))
        try check(publicProfile.contains("credential_process = \"") && publicProfile.contains("--aws-credentials") && publicProfile.contains(source.id))
        try check(try Data(contentsOf: URL(fileURLWithPath: installation.backupPath)) == Data(original.utf8))
        try check(try managed.installations() == [installation])
        try check(try managed.discover().contains { $0.name == source.name && $0.id == source.id })
        try check(try managed.install(source, targetName: "workspace", launcherPath: helper, allowReplacingSource: true) == installation)
        // A user edit in another section survives both migration and restoration.
        let elsewhere = changed.replacingOccurrences(of: "output = json", with: "output = yaml")
        try write(elsewhere)
        try managed.restore(installation)
        try check(try String(contentsOf: config, encoding: .utf8) == original.replacingOccurrences(of: "output = json", with: "output = yaml"))
        try check(try managed.installations().isEmpty)
        let alternate = try managed.install(source, targetName: "workspace-shared", launcherPath: helper)
        try check(alternate.originalProfile == nil)
        try check(try String(contentsOf: config, encoding: .utf8).contains("[profile workspace-shared]\r\n"))
        try managed.restore(alternate)
        try check(try String(contentsOf: config, encoding: .utf8) == original.replacingOccurrences(of: "output = json", with: "output = yaml"))
        // Never overwrite a changed public profile or roll back unrelated edits.
        let changedProfile = try managed.install(source, targetName: "workspace-shared", launcherPath: helper)
        let beforeUnsafeRestore = try String(contentsOf: config, encoding: .utf8).replacingOccurrences(of: "--aws-credentials", with: "--user-edited")
        try write(beforeUnsafeRestore)
        try check(rejected { try managed.restore(changedProfile) })
        try check(try String(contentsOf: config, encoding: .utf8) == beforeUnsafeRestore)
        try check(rejected { _ = try managed.install(source, targetName: "workspace-shared", launcherPath: helper) })
        // A received same-name mapping retains the original local session, not
        // the sending Mac's alias; its sibling local roles use that same login.
        try write(original)
        var incoming = source; incoming.ssoSessionName = "sending-mac-session"
        let receivedMapping = try managed.install(incoming, targetName: "workspace", launcherPath: helper, allowReplacingSource: true)
        try check(try managed.resolvedSSOSessionName(for: incoming) == "work-session")
        try check(try managed.loginArguments(for: incoming) == ["sso", "login", "--sso-session", "work-session"])
        try managed.restore(receivedMapping)
        try check(try Data(contentsOf: config) == Data(original.utf8))

        var legacyIncoming = legacy; legacyIncoming.name = "received-legacy"
        let namedOriginal = try managed.install(legacyIncoming, targetName: "workspace", launcherPath: helper, allowReplacingSource: true)
        try check(try managed.resolvedSSOSessionName(for: legacyIncoming) == "work-session")
        try check(try String(contentsOf: managed.prepareBackingConfig(legacyIncoming), encoding: .utf8).contains("sso_session = work-session"))
        try managed.restore(namedOriginal)
        var namedIncoming = source; namedIncoming.name = "received-named"
        let legacyOriginal = try managed.install(namedIncoming, targetName: "legacy", launcherPath: helper, allowReplacingSource: true)
        try check(try managed.resolvedSSOSessionName(for: namedIncoming) == nil)
        try check(try managed.loginArguments(for: namedIncoming) == ["sso", "login", "--profile", "received-named"])
        try check(!(try String(contentsOf: managed.prepareBackingConfig(namedIncoming), encoding: .utf8)).contains("sso_session ="))
        try managed.restore(legacyOriginal)
        try check(try Data(contentsOf: config) == Data(original.utf8))

        // SSO freshness does not borrow the account's longer-lived role cache.
        let cache = base.appendingPathComponent("sso-cache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        func cachePath(_ key: String) -> URL {
            cache.appendingPathComponent(Insecure.SHA1.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
        }
        let tokenFile = cachePath("work-session")
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        var metadata: [String: Any] = ["startUrl": source.ssoStartURL, "region": source.ssoRegion,
                                     "expiresAt": ISO8601DateFormatter().string(from: now.addingTimeInterval(3600)),
                                     "accessToken": "synthetic-sso-access", "refreshToken": "synthetic-refresh"]
        func saveMetadata() throws {
            try JSONSerialization.data(withJSONObject: metadata).write(to: tokenFile)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFile.path)
        }
        try check(managed.authenticationStatus(for: source, now: now)["state"] as? String == "missing")
        try saveMetadata()
        let current = managed.authenticationStatus(for: source, now: now)
        try check(current["state"] as? String == "current" && current["sessionName"] as? String == "work-session")
        try check(current["expiresAt"] as? Double == now.addingTimeInterval(3600).timeIntervalSince1970)
        let statusText = String(data: try JSONSerialization.data(withJSONObject: current), encoding: .utf8)!
        try check(!statusText.contains("synthetic") && !statusText.contains("accessToken") && !statusText.contains("refreshToken"))
        let otherAccount = AWSProfileDescriptor(name: "project-data", kind: "sso", ssoStartURL: source.ssoStartURL, ssoRegion: source.ssoRegion, accountID: "999999999999", roleName: "Reader", ssoSessionName: "work-session")
        try check(managed.authenticationStatus(for: otherAccount, now: now)["expiresAt"] as? Double == current["expiresAt"] as? Double)
        metadata["expiresAt"] = ISO8601DateFormatter().string(from: now.addingTimeInterval(-1)); try saveMetadata()
        try check(managed.authenticationStatus(for: source, now: now)["state"] as? String == "expired")
        try check(managed.authenticationStatus(for: otherAccount, now: now)["state"] as? String == "expired")
        metadata["expiresAt"] = "2033-05-18T04:33:20.000Z"; try saveMetadata()
        try check(managed.authenticationStatus(for: source, now: now)["state"] as? String == "current")
        metadata["expiresAt"] = "2033-05-18T04:33:20UTC"; try saveMetadata()
        try check(managed.authenticationStatus(for: source, now: now)["state"] as? String == "current")
        metadata["startUrl"] = "https://different.awsapps.com/start"; try saveMetadata()
        try check(managed.authenticationStatus(for: source, now: now)["state"] as? String == "unknown")
        metadata["startUrl"] = source.ssoStartURL; metadata.removeValue(forKey: "accessToken"); try saveMetadata()
        try check(managed.authenticationStatus(for: source, now: now)["state"] as? String == "unknown")
        metadata["accessToken"] = "synthetic-sso-access"; try saveMetadata()
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: tokenFile.path)
        try check(managed.authenticationStatus(for: source, now: now)["state"] as? String == "unknown")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFile.path)
        try Data(repeating: 65, count: 65_537).write(to: tokenFile)
        try check(managed.authenticationStatus(for: source, now: now)["state"] as? String == "unknown")
        try FileManager.default.removeItem(at: tokenFile)
        let cacheTarget = cache.appendingPathComponent("other-cache")
        try Data("{}".utf8).write(to: cacheTarget)
        try FileManager.default.createSymbolicLink(at: tokenFile, withDestinationURL: cacheTarget)
        try check(managed.authenticationStatus(for: source, now: now)["state"] as? String == "unknown")
        try FileManager.default.removeItem(at: tokenFile)
        try saveMetadata()
        try FileManager.default.copyItem(at: tokenFile, to: cachePath(legacy.ssoStartURL))
        try check(managed.authenticationStatus(for: legacy, now: now)["state"] as? String == "current")
        try check(managed.authenticationStatus(for: login, now: now)["state"] as? String == "notApplicable")
        try check(try Data(contentsOf: config) == Data(original.utf8))

        // Session cache metadata, sandbox copies and removal touch only the
        // selected session's cache file, never sibling sessions.
        let cacheStatus = managed.ssoSessionCacheStatus(for: source, now: now)
        try check(cacheStatus.present && cacheStatus.readable && cacheStatus.hasRefreshToken && cacheStatus.accessTokenCurrent && cacheStatus.modifiedAt != nil)
        try check(managed.ssoSessionCacheStatus(for: source, now: now.addingTimeInterval(7200)).accessTokenCurrent == false)
        try check(managed.ssoSessionCacheStatus(for: login, now: now) == AWSSSOSessionCacheStatus())
        try check(managed.ssoSessionCacheFile(for: source) == tokenFile && managed.ssoSessionCacheFile(for: login) == nil)
        let sandbox = base.appendingPathComponent("restart-sandbox")
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try check(try managed.copySSOSessionCache(for: source, into: sandbox))
        try check(try FileManager.default.contentsOfDirectory(atPath: sandbox.path) == [tokenFile.lastPathComponent])
        try check(try Data(contentsOf: sandbox.appendingPathComponent(tokenFile.lastPathComponent)) == Data(contentsOf: tokenFile))
        try check((try FileManager.default.attributesOfItem(atPath: sandbox.appendingPathComponent(tokenFile.lastPathComponent).path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let sharedDirectory = base.appendingPathComponent("restart-shared")
        try FileManager.default.createDirectory(at: sharedDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try check(rejected { _ = try managed.copySSOSessionCache(for: source, into: sharedDirectory) })
        try managed.removeSSOSessionCache(for: source)
        try check(!FileManager.default.fileExists(atPath: tokenFile.path))
        try check(FileManager.default.fileExists(atPath: cachePath(legacy.ssoStartURL).path))
        try check(!managed.ssoSessionCacheStatus(for: source, now: now).present)
        try check(try managed.copySSOSessionCache(for: source, into: sandbox) == false)
        try managed.removeSSOSessionCache(for: source)
        metadata.removeValue(forKey: "refreshToken"); try saveMetadata()
        let withoutRefresh = managed.ssoSessionCacheStatus(for: source, now: now)
        try check(withoutRefresh.present && !withoutRefresh.hasRefreshToken && withoutRefresh.accessTokenCurrent)
        try check(rejected { try managed.removeSSOSessionCache(for: login) })

        // Duplicate auth fields, malformed descriptors, links and oversized input
        // are rejected using only disposable files.
        try write("[profile duplicate]\nsso_start_url = https://example.awsapps.com/start\nsso_start_url = https://second.invalid/start\n")
        try check(rejected { _ = try managed.discover() })
        var invalid = source; invalid.id = String(repeating: "0", count: 64)
        try check(rejected { _ = try managed.prepareBackingConfig(invalid) })
        invalid = source; invalid.name = "bad\n[profile injected]"
        try check(rejected { _ = try managed.prepareBackingConfig(invalid) })
        invalid = login; invalid.accountID = "999999999999"
        try check(rejected { _ = try managed.prepareBackingConfig(invalid) })
        try write(String(repeating: "#", count: 1_048_577))
        try check(rejected { _ = try managed.discover() })
        try FileManager.default.removeItem(at: config)
        let target = base.appendingPathComponent("symlink-target")
        try Data(original.utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: config, withDestinationURL: target)
        try check(rejected { _ = try managed.discover() })
        try check(rejected { _ = try managed.install(source, targetName: "workspace-shared", launcherPath: helper) })
        try check(try String(contentsOf: target, encoding: .utf8) == original)
        // An imported shared profile is usable but does not claim that this Mac
        // holds a source login. Appending/removing it preserves missing EOF EOL.
        let receiverRoot = base.appendingPathComponent("receiver")
        try FileManager.default.createDirectory(at: receiverRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let receiverConfig = receiverRoot.appendingPathComponent("config")
        let noEOL = "# No final newline\n[default]\nregion = us-west-2"
        try Data(noEOL.utf8).write(to: receiverConfig)
        let receiver = AWSProfileConfiguration(configURL: receiverConfig, root: receiverRoot.appendingPathComponent("managed"))
        let receiverInstall = try receiver.install(source, targetName: "workspace-shared", launcherPath: helper)
        let receiverBacking = try String(contentsOf: URL(fileURLWithPath: receiverInstall.backingConfigurationPath), encoding: .utf8)
        let importedSession = try receiver.resolvedSSOSessionName(for: source)!
        try check(receiverBacking.contains("[sso-session " + importedSession + "]") && !receiverBacking.contains("sso_session = work-session"))
        var sibling = source; sibling.accountID = "999999999999"; sibling.name = "other-role"
        sibling = AWSProfileDescriptor(name: sibling.name, kind: "sso", ssoStartURL: sibling.ssoStartURL, ssoRegion: sibling.ssoRegion, accountID: sibling.accountID, roleName: "Reader", ssoSessionName: sibling.ssoSessionName)
        try check(try receiver.resolvedSSOSessionName(for: sibling) == importedSession)
        var separate = source; separate.ssoSessionName = "separate-person"
        try check(try receiver.resolvedSSOSessionName(for: separate) != importedSession)
        try check(try receiver.discover().isEmpty)
        try receiver.restore(receiverInstall)
        try check(try String(contentsOf: receiverConfig, encoding: .utf8) == noEOL)
        let receiverBytes = try Data(contentsOf: receiverConfig)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: receiverConfig.path)
        try check(rejected { _ = try receiver.discover() })
        try check(rejected { _ = try receiver.install(source, targetName: "workspace-shared", launcherPath: helper) })
        try check(try Data(contentsOf: receiverConfig) == receiverBytes)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: receiverConfig.path)
        let otherPortal = noEOL + "\n[sso-session work-session]\nsso_start_url = https://other.awsapps.com/start\nsso_region = us-east-1\n"
        try Data(otherPortal.utf8).write(to: receiverConfig)
        let collisionBacking = try receiver.prepareBackingConfig(source)
        let collisionText = try String(contentsOf: collisionBacking, encoding: .utf8)
        try check(collisionText.contains("sso_session = " + importedSession) && !collisionText.contains("other.awsapps.com"))
        let deliberatePrivateCollision = otherPortal + "[sso-session " + importedSession + "]\nsso_start_url = https://other.awsapps.com/start\nsso_region = us-east-1\n"
        try Data(deliberatePrivateCollision.utf8).write(to: receiverConfig)
        try check(rejected { _ = try receiver.prepareBackingConfig(source) })
        let lockedConfig = receiverRoot.appendingPathComponent("locked-config")
        try Data("[default]\nregion = us-east-1\n".utf8).write(to: lockedConfig)
        let locked = AWSProfileConfiguration(configURL: lockedConfig, root: receiverRoot.appendingPathComponent("locked-managed"))
        let lockPath = receiverRoot.appendingPathComponent(".terminaldb-aws-config.lock").path
        let lockFD = Darwin.open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lockFD >= 0 else { throw PeerFailure("The AWS lock fixture could not start.") }
        defer { Darwin.close(lockFD) }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { throw PeerFailure("The AWS lock fixture is unavailable.") }
        try check(rejected { _ = try locked.install(source, targetName: "workspace-shared", launcherPath: helper) })
        _ = flock(lockFD, LOCK_UN)
        try check(try String(contentsOf: lockedConfig, encoding: .utf8) == "[default]\nregion = us-east-1\n")
        let linkDirectory = base.appendingPathComponent("linked-config-directory")
        try FileManager.default.createSymbolicLink(at: linkDirectory, withDestinationURL: receiverRoot)
        let linked = AWSProfileConfiguration(configURL: linkDirectory.appendingPathComponent("locked-config"), root: base.appendingPathComponent("linked-managed"))
        try check(rejected { _ = try linked.discover() })
        let hardlink = receiverRoot.appendingPathComponent("hard-linked-config")
        try FileManager.default.linkItem(at: lockedConfig, to: hardlink)
        try check(rejected { _ = try locked.discover() })
        try check(rejected { _ = try locked.install(source, targetName: "workspace-shared", launcherPath: helper) })
        count += try management(base: base.appendingPathComponent("management"), helper: helper)
        return count
    }

    // Adding, editing and deleting sign-ins and profiles. Every edit must
    // leave the rest of the file exactly as the user wrote it.
    private static func management(base: URL, helper: String) throws -> Int {
        var count = 0
        func check(_ value: @autoclosure () throws -> Bool, line: UInt = #line) throws {
            guard try value() else { throw PeerFailure("An AWS profile management regression failed after \(count) checks at source line \(line).") }; count += 1
        }
        func rejected(_ operation: () throws -> Void) -> Bool { do { try operation(); return false } catch { return true } }
        func message(_ operation: () throws -> Void) -> String { do { try operation(); return "" } catch { return (error as? PeerFailure)?.message ?? "?" } }
        let files = FileManager.default
        let home = base.appendingPathComponent("home/.aws")
        try files.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let config = home.appendingPathComponent("config")
        let managedRoot = base.appendingPathComponent("managed")
        let cache = base.appendingPathComponent("sso-cache"), loginCache = base.appendingPathComponent("login-cache")
        let managed = AWSProfileConfiguration(configURL: config, root: managedRoot, ssoCacheURL: cache, loginCacheURL: loginCache)
        func text() throws -> String { try String(contentsOf: config, encoding: .utf8) }
        func write(_ value: String) throws { try Data(value.utf8).write(to: config); try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: config.path) }
        // Windows line endings, comments, unknown keys, a nested setting, a
        // role chain and static keys: none of it belongs to TerminalDB.
        let original = """
        # Team configuration. Keep this comment exactly.
        [default]
        region = us-west-2
        output = json
        s3 =
          max_concurrent_requests = 20
          addressing_style = path

        ; A semicolon comment above static keys.
        [profile static]
        aws_access_key_id = fixture-not-a-real-aws-key
        aws_secret_access_key = fixture-not-a-real-aws-secret

        [profile chained]
        role_arn = arn:aws:iam::123456789012:role/Chained
        source_profile = workspace

        [profile workspace] # header comment
        # A comment inside the profile.
        sso_session = work-session
        sso_account_id = 123456789012
        sso_role_name = Developer
        region = us-east-1
        endpoint_url = https://unrelated-endpoint.invalid
        cli_pager =

        [sso-session work-session]
        sso_start_url = https://example.awsapps.com/start
        sso_region = us-east-1
        sso_registration_scopes = sso:account:access

        [profile legacy]
        sso_start_url = https://legacy.awsapps.com/start
        sso_region = us-east-1
        sso_account_id = 123456789012
        sso_role_name = Legacy

        """.replacingOccurrences(of: "\n", with: "\r\n")
        try write(original)
        try check(managed.editability().writable && managed.editability().issue.isEmpty)
        let work = AWSSSOSessionReference(name: "work-session", startURL: "https://example.awsapps.com/start", region: "us-east-1")
        try check(try managed.ssoSessions() == [work])
        let workspace = try managed.discover().first { $0.name == "workspace" }!
        let legacy = try managed.discover().first { $0.name == "legacy" }!
        try check(managed.sessionReference(for: workspace) == work)
        try check(managed.sessionReference(for: legacy) == AWSSSOSessionReference(name: "", startURL: "https://legacy.awsapps.com/start", region: "us-east-1"))

        // A new sign-in is appended. Nothing before it moves.
        let added = AWSSSOSessionReference(name: "second team", startURL: "https://second.awsapps.com/start", region: "eu-west-1")
        try managed.createSSOSession(added)
        let withSession = original + "\r\n[sso-session second team]\r\nsso_start_url = https://second.awsapps.com/start\r\nsso_region = eu-west-1\r\nsso_registration_scopes = sso:account:access\r\n"
        try check(try text() == withSession)
        try check((try files.attributesOfItem(atPath: config.path)[.posixPermissions] as? NSNumber)?.intValue == 0o644)
        try check(try managed.ssoSessions() == [work, added])
        try check(message { try managed.createSSOSession(added) }.contains("already exists"))
        for invalid in [AWSSSOSessionReference(name: "bad]name", startURL: added.startURL, region: added.region),
                        AWSSSOSessionReference(name: "", startURL: added.startURL, region: added.region),
                        AWSSSOSessionReference(name: "insecure", startURL: "http://second.awsapps.com/start", region: added.region),
                        AWSSSOSessionReference(name: "query", startURL: "https://second.awsapps.com/start?x=1", region: added.region),
                        AWSSSOSessionReference(name: "inject", startURL: "https://second.awsapps.com/start\nregion = x", region: added.region),
                        AWSSSOSessionReference(name: "region", startURL: added.startURL, region: "evil.example.com/x")] {
            try check(rejected { try managed.createSSOSession(invalid) })
        }
        try check(try text() == withSession)
        // The previous file is kept privately before each edit.
        let backups = managedRoot.appendingPathComponent("backups")
        let firstBackups = try files.contentsOfDirectory(atPath: backups.path)
        try check(firstBackups.count == 1 && firstBackups[0].hasPrefix("edit-"))
        try check(try Data(contentsOf: backups.appendingPathComponent(firstBackups[0])) == Data(original.utf8))
        try check((try files.attributesOfItem(atPath: backups.appendingPathComponent(firstBackups[0]).path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try check((try files.attributesOfItem(atPath: backups.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700)

        // Profiles for a named sign-in and for a legacy one.
        let created = try managed.addSSOProfiles([AWSNewSSOProfile(name: "second-admin", accountID: "111111111111", roleName: "Admin", region: "eu-west-1"),
                                                  AWSNewSSOProfile(name: "second dev", accountID: "222222222222", roleName: "Developer", region: "")], session: added)
        let withProfiles = withSession + "\r\n[profile second-admin]\r\nsso_session = second team\r\nsso_account_id = 111111111111\r\nsso_role_name = Admin\r\nregion = eu-west-1\r\n" +
            "\r\n[profile second dev]\r\nsso_session = second team\r\nsso_account_id = 222222222222\r\nsso_role_name = Developer\r\n"
        try check(try text() == withProfiles)
        try check(created.map(\.name) == ["second-admin", "second dev"] && created[0].ssoStartURL == added.startURL && created[0].region == "eu-west-1" && created[1].region.isEmpty)
        try check(try managed.discover().contains(created[0]) && managed.discover().contains(created[1]))
        let legacySession = managed.sessionReference(for: legacy)!
        _ = try managed.addSSOProfiles([AWSNewSSOProfile(name: "legacy-two", accountID: "333333333333", roleName: "Audit", region: "")], session: legacySession)
        let withLegacy = withProfiles + "\r\n[profile legacy-two]\r\nsso_start_url = https://legacy.awsapps.com/start\r\nsso_region = us-east-1\r\nsso_account_id = 333333333333\r\nsso_role_name = Audit\r\n"
        try check(try text() == withLegacy)
        try check(message { _ = try managed.addSSOProfiles([AWSNewSSOProfile(name: "workspace", accountID: "111111111111", roleName: "Admin", region: "")], session: added) }.contains("already exists"))
        try check(message { _ = try managed.addSSOProfiles([AWSNewSSOProfile(name: "static", accountID: "111111111111", roleName: "Admin", region: "")], session: added) }.contains("already exists"))
        for invalid in [AWSNewSSOProfile(name: "bad[name", accountID: "111111111111", roleName: "Admin", region: ""),
                        AWSNewSSOProfile(name: "", accountID: "111111111111", roleName: "Admin", region: ""),
                        AWSNewSSOProfile(name: "short-account", accountID: "1111", roleName: "Admin", region: ""),
                        AWSNewSSOProfile(name: "bad-role", accountID: "111111111111", roleName: "Admin\ncredential_process = /tmp/x", region: ""),
                        AWSNewSSOProfile(name: "bad-region", accountID: "111111111111", roleName: "Admin", region: "us-east-1\nx = y")] {
            try check(rejected { _ = try managed.addSSOProfiles([invalid], session: added) })
        }
        try check(rejected { _ = try managed.addSSOProfiles([AWSNewSSOProfile(name: "twice", accountID: "111111111111", roleName: "Admin", region: ""),
                                                             AWSNewSSOProfile(name: "twice", accountID: "111111111111", roleName: "Reader", region: "")], session: added) })
        try check(rejected { _ = try managed.addSSOProfiles([AWSNewSSOProfile(name: "orphan", accountID: "111111111111", roleName: "Admin", region: "")],
                                                            session: AWSSSOSessionReference(name: "missing", startURL: added.startURL, region: added.region)) })
        try check(try text() == withLegacy)

        // Deleting what was added returns the file to its original bytes.
        try managed.remove(profiles: ["legacy-two"])
        try check(try text() == withProfiles)
        try check(message { try managed.remove(profiles: [], ssoSession: "second team") }.contains("still uses this sign-in"))
        try check(try text() == withProfiles)
        try managed.remove(profiles: ["second-admin", "second dev", "not-there"], ssoSession: "second team")
        try check(try text() == original)

        // Editing one profile keeps its comments, unknown keys and neighbours.
        let renamed = try managed.updateProfile(name: "workspace", expectedID: workspace.id, newName: "work main", region: "eu-central-1")
        try check(renamed.name == "work main" && renamed.id == workspace.id && renamed.region == "eu-central-1")
        let afterRename = original.replacingOccurrences(of: "[profile workspace] # header comment", with: "[profile work main] # header comment")
            .replacingOccurrences(of: "sso_role_name = Developer\r\nregion = us-east-1", with: "sso_role_name = Developer\r\nregion = eu-central-1")
            .replacingOccurrences(of: "source_profile = workspace", with: "source_profile = work main")
        try check(try text() == afterRename)
        try check(try text().contains("s3 =\r\n  max_concurrent_requests = 20\r\n  addressing_style = path\r\n") && text().contains("# A comment inside the profile.\r\n") && text().contains("cli_pager =\r\n"))
        // A different account or role is a different profile identity.
        let repointed = try managed.updateProfile(name: "work main", expectedID: workspace.id, accountID: "999999999999", roleName: "Reader")
        try check(repointed.id != workspace.id && repointed.accountID == "999999999999" && repointed.roleName == "Reader")
        try check(try text() == afterRename.replacingOccurrences(of: "sso_account_id = 123456789012\r\nsso_role_name = Developer", with: "sso_account_id = 999999999999\r\nsso_role_name = Reader"))
        // The caller's view must match the file before anything changes.
        try check(message { _ = try managed.updateProfile(name: "work main", expectedID: workspace.id, region: "us-east-1") }.contains("changed in your AWS configuration"))
        try check(message { _ = try managed.updateProfile(name: "work main", expectedID: repointed.id, newName: "legacy") }.contains("already exists"))
        try check(rejected { _ = try managed.updateProfile(name: "work main", expectedID: repointed.id, newName: "bad]") })
        try check(rejected { _ = try managed.updateProfile(name: "work main", expectedID: repointed.id, region: "not a region") })
        try check(rejected { _ = try managed.updateProfile(name: "work main", expectedID: repointed.id, roleName: "x\ny") })
        try check(rejected { _ = try managed.updateProfile(name: "static", expectedID: repointed.id, region: "us-east-1") })
        // Removing the Region removes only that line, and adding it back
        // places it after the profile's last setting.
        let regionless = try managed.updateProfile(name: "work main", expectedID: repointed.id, region: "")
        try check(regionless.region.isEmpty && !(try text()).contains("region = eu-central-1"))
        _ = try managed.updateProfile(name: "work main", expectedID: repointed.id, region: "ap-south-1")
        try check(try text().contains("endpoint_url = https://unrelated-endpoint.invalid\r\ncli_pager =\r\nregion = ap-south-1\r\n\r\n[sso-session work-session]"))
        // The default profile keeps its bare header in both directions.
        try write("[default]\nsso_session = work-session\nsso_account_id = 123456789012\nsso_role_name = Developer\n\n[sso-session work-session]\nsso_start_url = https://example.awsapps.com/start\nsso_region = us-east-1\n")
        let defaultProfile = try managed.discover().first { $0.name == "default" }!
        _ = try managed.updateProfile(name: "default", expectedID: defaultProfile.id, newName: "named")
        try check(try text().hasPrefix("[profile named]\nsso_session = work-session\n"))
        _ = try managed.updateProfile(name: "named", expectedID: defaultProfile.id, newName: "default")
        try check(try text().hasPrefix("[default]\nsso_session = work-session\n"))

        // Renaming a sign-in takes its profiles and its token cache along.
        try write(original)
        try files.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        func cacheFile(_ key: String) -> URL {
            cache.appendingPathComponent(Insecure.SHA1.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
        }
        let now = Date()
        func writeToken(_ key: String, url: String, expires: Date) throws {
            let value: [String: Any] = ["startUrl": url, "region": "us-east-1", "expiresAt": ISO8601DateFormatter().string(from: expires),
                                        "accessToken": "synthetic-portal-token", "refreshToken": "synthetic-refresh", "clientSecret": "synthetic-client-secret"]
            try JSONSerialization.data(withJSONObject: value).write(to: cacheFile(key))
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cacheFile(key).path)
        }
        try writeToken("work-session", url: work.startURL, expires: now.addingTimeInterval(3600))
        let better = AWSSSOSessionReference(name: "work renamed", startURL: work.startURL, region: work.region)
        try check(try managed.updateSSOSession(named: "work-session", to: better) == ["workspace"])
        try check(try text() == original.replacingOccurrences(of: "sso_session = work-session", with: "sso_session = work renamed")
            .replacingOccurrences(of: "[sso-session work-session]", with: "[sso-session work renamed]"))
        try check(try managed.discover().first { $0.name == "workspace" }?.id == workspace.id)
        managed.moveSSOSessionCache(from: work, to: better)
        try check(!files.fileExists(atPath: cacheFile("work-session").path) && managed.ssoSessionCacheStatus(for: better).accessTokenCurrent)
        // Pointing it at another portal changes what its profiles are, and
        // the old portal's token is not carried over.
        let moved = AWSSSOSessionReference(name: "work renamed", startURL: "https://moved.awsapps.com/start", region: "us-west-2")
        try managed.updateSSOSession(named: "work renamed", to: moved)
        try check(try text().contains("[sso-session work renamed]\r\nsso_start_url = https://moved.awsapps.com/start\r\nsso_region = us-west-2\r\nsso_registration_scopes = sso:account:access\r\n"))
        try check(try managed.discover().first { $0.name == "workspace" }?.id != workspace.id)
        let elsewhere = AWSSSOSessionReference(name: "elsewhere", startURL: moved.startURL, region: moved.region)
        managed.moveSSOSessionCache(from: better, to: elsewhere)
        try check(files.fileExists(atPath: cacheFile("work renamed").path) && !files.fileExists(atPath: cacheFile("elsewhere").path))
        try check(message { try managed.updateSSOSession(named: "gone", to: moved) }.contains("no longer in your AWS configuration"))
        try managed.createSSOSession(elsewhere)
        try check(message { try managed.updateSSOSession(named: "work renamed", to: elsewhere) }.contains("already exists"))

        // A legacy start URL sign-in becomes a named session in place.
        try write(original)
        let converted = AWSSSOSessionReference(name: "legacy-named", startURL: legacySession.startURL, region: legacySession.region)
        try check(try managed.convertLegacySSO(startURL: legacySession.startURL, region: legacySession.region, to: converted) == ["legacy"])
        try check(try text() == original.replacingOccurrences(of: "[profile legacy]\r\nsso_start_url = https://legacy.awsapps.com/start\r\nsso_region = us-east-1\r\nsso_account_id = 123456789012\r\nsso_role_name = Legacy\r\n",
                                                             with: "[profile legacy]\r\nsso_account_id = 123456789012\r\nsso_role_name = Legacy\r\nsso_session = legacy-named\r\n") +
            "\r\n[sso-session legacy-named]\r\nsso_start_url = https://legacy.awsapps.com/start\r\nsso_region = us-east-1\r\nsso_registration_scopes = sso:account:access\r\n")
        let convertedProfile = try managed.discover().first { $0.name == "legacy" }!
        try check(convertedProfile.id == legacy.id && convertedProfile.ssoSessionName == "legacy-named")
        try check(rejected { try managed.convertLegacySSO(startURL: legacySession.startURL, region: legacySession.region, to: AWSSSOSessionReference(name: "again", startURL: legacySession.startURL, region: legacySession.region)) })

        // A profile that TerminalDB mapped to shared access is restored
        // before it can be edited or deleted here.
        try write(original)
        let installation = try managed.install(workspace, targetName: "workspace", launcherPath: helper, allowReplacingSource: true)
        let mapped = try text()
        try check(try managed.managedProfiles(using: work).map(\.targetName) == ["workspace"] && managed.managedProfiles(using: legacySession).isEmpty)
        try check(message { _ = try managed.updateProfile(name: "workspace", expectedID: workspace.id, region: "us-west-1") }.contains("managed by TerminalDB"))
        try check(message { try managed.remove(profiles: ["workspace"]) }.contains("managed by TerminalDB"))
        try check(message { _ = try managed.addSSOProfiles([AWSNewSSOProfile(name: "workspace", accountID: "111111111111", roleName: "Admin", region: "")], session: work) }.contains("already exists"))
        try check(try text() == mapped)
        try managed.restore(installation)
        try check(try text() == original)

        // The profile limit holds for additions.
        var many = "[sso-session work-session]\nsso_start_url = https://example.awsapps.com/start\nsso_region = us-east-1\n"
        for index in 1...127 { many += "\n[profile filled-\(index)]\nsso_session = work-session\nsso_account_id = 123456789012\nsso_role_name = Role\(index)\n" }
        try write(many)
        try check(try managed.discover().count == 127)
        try check(rejected { _ = try managed.addSSOProfiles([AWSNewSSOProfile(name: "one-more", accountID: "111111111111", roleName: "Admin", region: ""),
                                                             AWSNewSSOProfile(name: "two-more", accountID: "111111111111", roleName: "Reader", region: "")], session: work) })
        try check(try text() == many)
        _ = try managed.addSSOProfiles([AWSNewSSOProfile(name: "one-more", accountID: "111111111111", roleName: "Admin", region: "")], session: work)
        try check(try managed.discover().count == 128)
        // Only the most recent edits' backups are kept.
        for index in 0..<24 { _ = try managed.updateProfile(name: "one-more", expectedID: try managed.discover().first { $0.name == "one-more" }!.id, region: index % 2 == 0 ? "us-east-1" : "us-west-2") }
        try check(try files.contentsOfDirectory(atPath: backups.path).filter { $0.hasPrefix("edit-") }.count == 20)
        try check(try files.contentsOfDirectory(atPath: backups.path).contains(URL(fileURLWithPath: installation.backupPath).lastPathComponent))

        // No configuration yet: the folder and file are created privately.
        let fresh = base.appendingPathComponent("fresh-home/.aws")
        let freshConfig = fresh.appendingPathComponent("config")
        let empty = AWSProfileConfiguration(configURL: freshConfig, root: base.appendingPathComponent("fresh-managed"), ssoCacheURL: cache, loginCacheURL: loginCache)
        try files.createDirectory(at: fresh.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try check(empty.editability().writable && (try empty.discover()).isEmpty && (try empty.ssoSessions()).isEmpty)
        try empty.createSSOSession(work)
        try check(try String(contentsOf: freshConfig, encoding: .utf8) == "[sso-session work-session]\nsso_start_url = https://example.awsapps.com/start\nsso_region = us-east-1\nsso_registration_scopes = sso:account:access\n")
        try check((try files.attributesOfItem(atPath: freshConfig.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try check((try files.attributesOfItem(atPath: fresh.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        // The first edit of a new file has no previous file to keep.
        try check(!files.fileExists(atPath: base.appendingPathComponent("fresh-managed/backups").path))
        _ = try empty.addSSOProfiles([AWSNewSSOProfile(name: "default", accountID: "111111111111", roleName: "Admin", region: "us-east-1")], session: work)
        try check(try String(contentsOf: freshConfig, encoding: .utf8).hasSuffix("\n[default]\nsso_session = work-session\nsso_account_id = 111111111111\nsso_role_name = Admin\nregion = us-east-1\n"))
        // A file without a final newline gains one before the appended section.
        try Data("[default]\nregion = us-west-2".utf8).write(to: freshConfig)
        try empty.createSSOSession(work)
        try check(try String(contentsOf: freshConfig, encoding: .utf8).hasPrefix("[default]\nregion = us-west-2\n\n[sso-session work-session]\n"))

        // An unsafe configuration is reported and never written.
        let unsafe = base.appendingPathComponent("unsafe-home/.aws")
        try files.createDirectory(at: unsafe, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let target = base.appendingPathComponent("unsafe-target")
        try Data(original.utf8).write(to: target)
        let linkedConfig = unsafe.appendingPathComponent("config")
        try files.createSymbolicLink(at: linkedConfig, withDestinationURL: target)
        let linked = AWSProfileConfiguration(configURL: linkedConfig, root: base.appendingPathComponent("unsafe-managed"), ssoCacheURL: cache, loginCacheURL: loginCache)
        try check(!linked.editability().writable && linked.editability().issue.contains("symbolic link"))
        try check(rejected { try linked.createSSOSession(added) })
        try check(rejected { _ = try linked.addSSOProfiles([AWSNewSSOProfile(name: "x", accountID: "111111111111", roleName: "Admin", region: "")], session: work) })
        try check(rejected { try linked.remove(profiles: ["workspace"]) })
        try check(try Data(contentsOf: target) == Data(original.utf8) && (try files.destinationOfSymbolicLink(atPath: linkedConfig.path)) == target.path)
        try files.removeItem(at: linkedConfig)
        try Data(original.utf8).write(to: linkedConfig)
        try files.setAttributes([.posixPermissions: 0o666], ofItemAtPath: linkedConfig.path)
        try check(!linked.editability().writable && !linked.editability().issue.isEmpty)
        try check(rejected { try linked.createSSOSession(added) })
        try check(try Data(contentsOf: linkedConfig) == Data(original.utf8))
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: linkedConfig.path)
        try check(linked.editability().writable)
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: unsafe.path)
        try check(!linked.editability().writable && linked.editability().issue.contains("read-only"))
        try check(rejected { try linked.createSSOSession(added) })
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unsafe.path)
        try check(try Data(contentsOf: linkedConfig) == Data(original.utf8))
        // An edit that would leave an unreadable file is refused whole.
        try Data("[profile broken]\nsso_start_url = https://example.awsapps.com/start\nsso_start_url = https://twice.invalid/start\n".utf8).write(to: linkedConfig)
        try check(!linked.editability().writable && rejected { try linked.createSSOSession(added) })

        // Console-login cache metadata: presence and refresh ability only.
        try write(original + "\r\n[profile web]\r\nlogin_session = arn:aws:iam::123456789012:user/synthetic\r\nregion = us-east-1\r\n")
        let web = try managed.discover().first { $0.name == "web" }!
        try check(managed.loginCacheStatus(for: web) == AWSLoginCacheStatus() && managed.loginCacheStatus(for: workspace) == AWSLoginCacheStatus())
        try check(managed.loginCacheFile(for: workspace) == nil)
        try files.createDirectory(at: loginCache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let loginFile = loginCache.appendingPathComponent(SHA256.hash(data: Data(web.loginSession.utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
        try check(managed.loginCacheFile(for: web) == loginFile)
        var loginToken: [String: Any] = ["accessToken": ["accessKeyId": "synthetic-login-key", "secretAccessKey": "synthetic-login-secret", "sessionToken": "synthetic-login-session",
                                                         "accountId": "123456789012", "expiresAt": ISO8601DateFormatter().string(from: now.addingTimeInterval(900))],
                                         "tokenType": "aws_sigv4", "clientId": "synthetic-client", "refreshToken": "synthetic-login-refresh",
                                         "idToken": "synthetic-id-token", "dpopKey": "synthetic-dpop-key"]
        func saveLogin() throws {
            try JSONSerialization.data(withJSONObject: loginToken).write(to: loginFile)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: loginFile.path)
        }
        try saveLogin()
        let loginStatus = managed.loginCacheStatus(for: web, now: now)
        try check(loginStatus.present && loginStatus.readable && loginStatus.refreshable && loginStatus.credentialsCurrent && loginStatus.modifiedAt != nil)
        // Expired short-lived credentials with refresh material are normal.
        let later = managed.loginCacheStatus(for: web, now: now.addingTimeInterval(3600))
        try check(later.refreshable && !later.credentialsCurrent)
        loginToken.removeValue(forKey: "refreshToken"); try saveLogin()
        try check(!managed.loginCacheStatus(for: web, now: now).refreshable && managed.loginCacheStatus(for: web, now: now).credentialsCurrent)
        loginToken["refreshToken"] = "synthetic-login-refresh"; loginToken["accessToken"] = ["accountId": "999999999999", "expiresAt": ISO8601DateFormatter().string(from: now.addingTimeInterval(900))]; try saveLogin()
        try check(managed.loginCacheStatus(for: web, now: now).present && !managed.loginCacheStatus(for: web, now: now).readable)
        try Data("not json".utf8).write(to: loginFile)
        try check(managed.loginCacheStatus(for: web, now: now).present && !managed.loginCacheStatus(for: web, now: now).readable)
        try files.removeItem(at: loginFile)
        try files.createSymbolicLink(at: loginFile, withDestinationURL: target)
        try check(!managed.loginCacheStatus(for: web, now: now).present)
        try files.removeItem(at: loginFile)

        // A new console-login profile reaches the file only after sign-in.
        try write(original)
        let pending = try managed.preparePendingLoginConfig(name: "console new", region: "us-east-2")
        try check(pending.deletingLastPathComponent().path == managedRoot.path && (try String(contentsOf: pending, encoding: .utf8)) == "[profile console new]\nregion = us-east-2\n")
        try check((try files.attributesOfItem(atPath: pending.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try check(rejected { _ = try managed.completePendingLogin(pending, name: "console new", region: "us-east-2") })
        try check(rejected { _ = try managed.completePendingLogin(config, name: "workspace", region: "us-east-2") })
        try Data("[profile console new]\nregion = us-east-2\nlogin_session = arn:aws:iam::123456789012:user/synthetic-console\ncredential_process = /tmp/do-not-copy\n".utf8).write(to: pending)
        try check(rejected { _ = try managed.completePendingLogin(pending, name: "console new", region: "us-east-2") })
        try Data("[profile console new]\nregion = us-east-2\nlogin_session = arn:aws:iam::123456789012:user/synthetic-console\nendpoint_url = https://do-not-copy.invalid\n".utf8).write(to: pending)
        let consoleProfile = try managed.completePendingLogin(pending, name: "console new", region: "us-east-2")
        try check(consoleProfile.kind == "login" && consoleProfile.accountID == "123456789012" && consoleProfile.region == "us-east-2")
        try check(try text() == original + "\r\n[profile console new]\r\nlogin_session = arn:aws:iam::123456789012:user/synthetic-console\r\nregion = us-east-2\r\n")
        try check(message { _ = try managed.completePendingLogin(pending, name: "console new", region: "us-east-2") }.contains("already exists"))
        _ = try managed.updateProfile(name: "console new", expectedID: consoleProfile.id, newName: "console", region: "us-west-1")
        try check(try text().hasSuffix("\r\n[profile console]\r\nlogin_session = arn:aws:iam::123456789012:user/synthetic-console\r\nregion = us-west-1\r\n"))
        try check(message { _ = try managed.updateProfile(name: "console", expectedID: consoleProfile.id, accountID: "111111111111") }.contains("console sign-in"))
        managed.removePendingLoginConfig(pending)
        try check(!files.fileExists(atPath: pending.path))
        managed.removePendingLoginConfig(config)
        try check(files.fileExists(atPath: config.path))
        _ = try managed.preparePendingLoginConfig(name: "left behind", region: "us-east-1")
        managed.removeStalePendingLogins()
        try check(try files.contentsOfDirectory(atPath: managedRoot.path).allSatisfy { !$0.hasPrefix("pending-login-") })
        try check(rejected { _ = try managed.preparePendingLoginConfig(name: "bad]", region: "us-east-1") } && rejected { _ = try managed.preparePendingLoginConfig(name: "fine", region: "nowhere") })

        // Signing in to a session with no profiles uses a private file that
        // holds that session and nothing else.
        let sessionBacking = try managed.prepareSessionBackingConfig(work)
        try check(try String(contentsOf: sessionBacking, encoding: .utf8) == "[sso-session work-session]\nsso_start_url = https://example.awsapps.com/start\nsso_region = us-east-1\nsso_registration_scopes = sso:account:access\n")
        try check(rejected { _ = try managed.prepareSessionBackingConfig(legacySession) })

        // Portal requests: fixed host from a validated Region, the two
        // documented paths, and the cached token only in the bearer header.
        // A disposable-test switch in the environment would redirect them.
        let qaSwitch = ProcessInfo.processInfo.environment["TERMINALDB_PEER_QA"]
        unsetenv("TERMINALDB_PEER_QA")
        defer { if let qaSwitch { setenv("TERMINALDB_PEER_QA", qaSwitch, 1) } }
        try writeToken("work-session", url: work.startURL, expires: now.addingTimeInterval(3600))
        let accounts = managed.portalRequest(.accounts, session: work, nextToken: nil, timeout: 10, now: now)
        try check(accounts?.url?.absoluteString == "https://portal.sso.us-east-1.amazonaws.com/assignment/accounts?max_result=100")
        try check(accounts?.httpMethod == "GET" && accounts?.value(forHTTPHeaderField: "x-amz-sso_bearer_token") == "synthetic-portal-token")
        try check(accounts?.httpBody == nil && accounts?.httpShouldHandleCookies == false && accounts?.url?.absoluteString.contains("synthetic") == false)
        let roles = managed.portalRequest(.roles(accountID: "123456789012"), session: work, nextToken: "page+2/=&x", timeout: 10, now: now)
        try check(roles?.url?.absoluteString == "https://portal.sso.us-east-1.amazonaws.com/assignment/roles?max_result=100&account_id=123456789012&next_token=page%2B2/%3D%26x")
        try check(managed.portalRequest(.roles(accountID: "12345"), session: work, nextToken: nil, timeout: 10, now: now) == nil)
        try check(managed.portalRequest(.roles(accountID: "123456789012&x=1"), session: work, nextToken: nil, timeout: 10, now: now) == nil)
        try check(managed.portalRequest(.accounts, session: work, nextToken: "", timeout: 10, now: now) == nil)
        // No current token, another portal's token, or an invalid Region: no request.
        try check(managed.portalRequest(.accounts, session: work, nextToken: nil, timeout: 10, now: now.addingTimeInterval(3590)) == nil)
        try check(managed.portalRequest(.accounts, session: AWSSSOSessionReference(name: "work-session", startURL: "https://other.awsapps.com/start", region: "us-east-1"), nextToken: nil, timeout: 10, now: now) == nil)
        try check(managed.portalRequest(.accounts, session: AWSSSOSessionReference(name: "absent", startURL: work.startURL, region: work.region), nextToken: nil, timeout: 10, now: now) == nil)
        try check(managed.portalRequest(.accounts, session: AWSSSOSessionReference(name: "work-session", startURL: work.startURL, region: "evil.example.com/x"), nextToken: nil, timeout: 10, now: now) == nil)
        try check(managed.portalEndpoint(region: "eu-west-1")?.absoluteString == "https://portal.sso.eu-west-1.amazonaws.com")
        try check(managed.portalEndpoint(region: "us-gov-west-1")?.absoluteString == "https://portal.sso.us-gov-west-1.amazonaws.com")
        try check(managed.portalEndpoint(region: "cn-north-1")?.absoluteString == "https://portal.sso.cn-north-1.amazonaws.com.cn")
        try check(managed.portalEndpoint(region: "us-east-1.evil.example") == nil && managed.portalEndpoint(region: "") == nil && managed.portalEndpoint(region: "us-east-1@evil") == nil)
        return count
    }
}
