import Foundation
import CryptoKit
import Darwin

// Authentication metadata only. OIDC registrations, login caches and AWS keys
// never belong in a descriptor or its shared profile configuration.
struct AWSProfileDescriptor: Codable, Equatable {
    var id: String
    var name: String
    var kind: String
    var region: String
    var ssoStartURL: String
    var ssoRegion: String
    var accountID: String
    var roleName: String
    var loginSession: String
    var ssoSessionName: String

    init(id: String? = nil, name: String, kind: String, region: String = "", ssoStartURL: String = "", ssoRegion: String = "", accountID: String = "", roleName: String = "", loginSession: String = "", ssoSessionName: String = "") {
        self.name = name; self.kind = kind; self.region = region
        self.ssoStartURL = ssoStartURL; self.ssoRegion = ssoRegion
        self.accountID = accountID.isEmpty && kind == "login" ? (loginSession.split(separator: ":", omittingEmptySubsequences: false).dropFirst(4).first.map(String.init) ?? "") : accountID
        self.roleName = roleName
        self.loginSession = loginSession; self.ssoSessionName = ssoSessionName
        self.id = id ?? ""
        if id == nil { self.id = identity }
    }
    private var identity: String {
        // Length-prefixed canonical JSON avoids delimiter ambiguities. A profile
        // alias, output region or locally named SSO session is not an identity.
        let fields = kind == "sso" ? ["sso", ssoStartURL, ssoRegion, accountID, roleName] : ["login", loginSession]
        let bytes = (try? JSONSerialization.data(withJSONObject: fields)) ?? Data()
        return Self.hash(bytes)
    }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func validName(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value == value.trimmingCharacters(in: .whitespacesAndNewlines) &&
            !value.unicodeScalars.contains { breaksLine($0) || "[]".unicodeScalars.contains($0) }
    }
    // Anything that could end a line or hide in one: control and format
    // characters, every newline, and the Unicode line and paragraph
    // separators (U+2028, U+2029). None may reach a configuration file.
    static func breaksLine(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) ||
            scalar.properties.generalCategory == .lineSeparator || scalar.properties.generalCategory == .paragraphSeparator
    }
    static func breaksLine(_ value: String) -> Bool { value.unicodeScalars.contains(where: breaksLine) }
    func validate() throws {
        let fields = [name, kind, region, ssoStartURL, ssoRegion, accountID, roleName, loginSession, ssoSessionName]
        guard Self.validName(name), fields.allSatisfy({ $0.utf8.count <= 2048 && !Self.breaksLine($0) }),
              id.count == 64, id.allSatisfy(\.isHexDigit), id == identity,
              region.isEmpty || region.range(of: #"^[a-z0-9]+(?:-[a-z0-9]+)+-[0-9]+\z"#, options: .regularExpression) != nil else {
            throw PeerFailure("The AWS profile description is invalid.")
        }
        if kind == "sso" {
            guard let url = URLComponents(string: ssoStartURL), url.scheme == "https", url.host != nil,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  ssoRegion.range(of: #"^[a-z0-9]+(?:-[a-z0-9]+)+-[0-9]+$"#, options: .regularExpression) != nil,
                  accountID.count == 12, accountID.utf8.allSatisfy({ (48...57).contains($0) }),
                  !roleName.isEmpty, roleName.utf8.count <= 256,
                  loginSession.isEmpty, ssoSessionName.isEmpty || Self.validName(ssoSessionName) else {
                throw PeerFailure("The AWS SSO profile is incomplete.")
            }
        } else if kind == "login" {
            guard loginSession.range(of: #"^arn:[a-z0-9-]+:(?:iam|sts)::[0-9]{12}:.+$"#, options: .regularExpression) != nil,
                  ssoStartURL.isEmpty, ssoRegion.isEmpty, roleName.isEmpty, ssoSessionName.isEmpty,
                  accountID == loginSession.split(separator: ":", omittingEmptySubsequences: false).dropFirst(4).first.map(String.init) else {
                throw PeerFailure("The AWS login profile is incomplete.")
            }
        } else { throw PeerFailure("Only AWS SSO and browser-login profiles can be shared.") }
    }
}

// Metadata about one SSO session's AWS CLI token cache. No token value
// ever leaves AWSProfileConfiguration.
struct AWSSSOSessionCacheStatus: Equatable {
    var present = false
    var readable = false
    var hasRefreshToken = false
    var accessTokenCurrent = false
    var modifiedAt: Double?
    // The cache file belongs to another start URL or Region, as it does
    // after the sign-in was pointed somewhere else.
    var mismatched = false
    // AWS CLI can renew the access token: it holds a refresh token and a
    // client registration that has not expired.
    var refreshPossible = false
    var accessTokenExpiresAt: Double?
    var registrationExpiresAt: Double?
    // Usable now, or renewable without the browser.
    var usable: Bool { readable && (accessTokenCurrent || refreshPossible) }
    // When it stops being usable, as far as the file alone can tell.
    var localEnd: Double? {
        guard readable, let access = accessTokenExpiresAt else { return nil }
        return refreshPossible ? registrationExpiresAt.map { max(access, $0) } : access
    }
}

// One IAM Identity Center sign-in: a named sso-session, or a legacy start
// URL when `name` is empty.
struct AWSSSOSessionReference: Equatable {
    var name: String
    var startURL: String
    var region: String

    static func validRegion(_ value: String) -> Bool {
        // "\z" and not "$": "$" also matches before a final line terminator.
        value.utf8.count <= 64 && value.range(of: #"^[a-z0-9]+(?:-[a-z0-9]+)+-[0-9]+\z"#, options: .regularExpression) != nil
    }
    static func validStartURL(_ value: String) -> Bool {
        guard value.utf8.count <= 2048, !value.unicodeScalars.contains(where: { AWSProfileDescriptor.breaksLine($0) || CharacterSet.whitespacesAndNewlines.contains($0) }),
              let url = URLComponents(string: value), url.scheme == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return false }
        return true
    }
    var valid: Bool {
        (name.isEmpty || AWSProfileDescriptor.validName(name)) && Self.validStartURL(startURL) && Self.validRegion(region)
    }
}

// Metadata about one console-login (`aws login`) token cache. The cache
// holds 15 minute credentials plus refresh material. AWS does not store the
// overall session end there, so none is reported.
struct AWSLoginCacheStatus: Equatable {
    var present = false
    var readable = false
    var refreshable = false
    var credentialsCurrent = false
    var modifiedAt: Double?
    var credentialsExpireAt: Double?
    var usable: Bool { readable && (refreshable || credentialsCurrent) }
    var localEnd: Double? { readable && !refreshable ? credentialsExpireAt : nil }
}

// One profile section of ~/.aws/config as TerminalDB sees it. `descriptor`
// is nil for sections it does not manage (static keys, role chains, and so on).
struct AWSConfiguredProfile: Equatable {
    var name: String
    var descriptor: AWSProfileDescriptor?
    var ssoSessionName: String
    var ssoStartURL: String
    var ssoRegion: String
}

struct AWSNewSSOProfile: Equatable {
    var name: String
    var accountID: String
    var roleName: String
    var region: String
}

struct AWSProfileInstallation: Codable, Equatable {
    var descriptor: AWSProfileDescriptor
    var targetName: String
    var configurationPath: String
    var backingConfigurationPath: String
    var backupPath: String
    var originalProfile: String?
    var installedProfileHash: String
    var appendedSeparator: String? = nil
}

// Parse only the small, documented authentication subset, while retaining every
// unrelated byte for explicit profile edits. No credentials/config are watched
// or changed merely by constructing this object or discovering profiles.
final class AWSProfileConfiguration {
    let configURL: URL
    let root: URL
    private let ssoCacheURL: URL
    private let loginCacheURL: URL
    private static let maximumBytes = 1_048_576
    static let maximumProfiles = 128
    private static let unsafeAuthentication = Set(["aws_access_key_id", "aws_secret_access_key", "aws_session_token", "aws_security_token", "credential_process", "credential_source", "source_profile", "role_arn", "web_identity_token_file"])
    private static let sourceKeys = Set(["sso_session", "sso_start_url", "sso_region", "sso_account_id", "sso_role_name", "login_session"])

    init(configURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aws/config"), root: URL = PeerPaths.root.appendingPathComponent("aws-profiles"), ssoCacheURL: URL? = nil, loginCacheURL: URL? = nil) {
        self.configURL = configURL; self.root = root
        let home = SharedAccountCodeIdentity.fixture ? root.deletingLastPathComponent() : FileManager.default.homeDirectoryForCurrentUser
        self.ssoCacheURL = ssoCacheURL ?? home.appendingPathComponent(".aws/sso/cache")
        self.loginCacheURL = loginCacheURL ?? home.appendingPathComponent(".aws/login/cache")
    }

    func discover() throws -> [AWSProfileDescriptor] {
        try discover(in: INI(data: readConfig(missing: true) ?? Data()))
    }
    private func discover(in document: INI) throws -> [AWSProfileDescriptor] {
        var result: [AWSProfileDescriptor] = []
        for section in document.sections {
            // When a name is written twice ([default] and [profile default]),
            // only the section AWS CLI uses is a profile.
            guard let name = section.profileName, document.profile(name)?.range == section.range,
                  let descriptor = try descriptor(name: name, fields: section.fields, document: document) else { continue }
            result.append(descriptor)
        }
        for installation in try installations() where installation.originalProfile != nil && !result.contains(where: { $0.id == installation.descriptor.id && $0.name == installation.descriptor.name }) {
            result.append(installation.descriptor)
        }
        guard result.count <= Self.maximumProfiles else { throw PeerFailure("Too many AWS profiles are configured.") }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // Every profile section, including ones TerminalDB does not manage, so
    // callers can detect name collisions and what still uses an sso-session.
    func configuredProfiles() throws -> [AWSConfiguredProfile] {
        let document = try INI(data: readConfig(missing: true) ?? Data())
        return try document.sections.compactMap { section in
            guard let name = section.profileName, document.profile(name)?.range == section.range else { return nil }
            return AWSConfiguredProfile(name: name, descriptor: try descriptor(name: name, fields: section.fields, document: document),
                                        ssoSessionName: section.fields["sso_session"] ?? "", ssoStartURL: section.fields["sso_start_url"] ?? "",
                                        ssoRegion: section.fields["sso_region"] ?? "")
        }
    }

    // Named sso-session sections that are complete and safe to sign in to.
    func ssoSessions() throws -> [AWSSSOSessionReference] {
        try Self.ssoSessions(in: INI(data: readConfig(missing: true) ?? Data()))
    }
    private static func ssoSessions(in document: INI) -> [AWSSSOSessionReference] {
        document.sections.compactMap { section in
            guard section.name.hasPrefix("sso-session ") else { return nil }
            let session = AWSSSOSessionReference(name: String(section.name.dropFirst(12)), startURL: section.fields["sso_start_url"] ?? "", region: section.fields["sso_region"] ?? "")
            guard !session.name.isEmpty, session.valid, !unsafeAuthentication.contains(where: { section.fields[$0] != nil }) else { return nil }
            return session
        }
    }

    func configuredNames() throws -> [String] {
        let document = try INI(data: readConfig(missing: true) ?? Data())
        let names = document.sections.compactMap(\.profileName)
        guard names.count <= 1024 else { throw PeerFailure("Too many AWS profile names are configured.") }
        return Array(Set(names)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // Creates a private source profile even on a receiving Mac. Only supported
    // auth metadata is emitted; endpoint/plugin/process settings never enter it.
    @discardableResult func prepareBackingConfig(_ profile: AWSProfileDescriptor) throws -> URL {
        try profile.validate(); try directory(root, create: true, privateMode: true)
        var lines = [profile.name == "default" ? "[default]" : "[profile \(profile.name)]"]
        if !profile.region.isEmpty { lines.append("region = \(profile.region)") }
        if profile.kind == "login" { lines.append("login_session = \(profile.loginSession)") }
        else {
            lines += ["sso_account_id = \(profile.accountID)", "sso_role_name = \(profile.roleName)"]
            if let session = try resolvedSSOSessionName(for: profile) {
                lines += ["sso_session = \(session)", "", "[sso-session \(session)]", "sso_start_url = \(profile.ssoStartURL)", "sso_region = \(profile.ssoRegion)", "sso_registration_scopes = sso:account:access"]
            } else {
                lines += ["sso_start_url = \(profile.ssoStartURL)", "sso_region = \(profile.ssoRegion)"]
            }
        }
        let file = backingConfiguration(for: profile)
        try atomicWrite(Data((lines.joined(separator: "\n") + "\n").utf8), to: file, mode: 0o600)
        return file
    }

    func backingConfiguration(for profile: AWSProfileDescriptor) -> URL {
        let alias = (try? JSONSerialization.data(withJSONObject: [profile.name, profile.ssoSessionName])) ?? Data()
        return root.appendingPathComponent(profile.id + "-" + AWSProfileDescriptor.hash(alias).prefix(24) + ".config")
    }
    func loginArguments(for profile: AWSProfileDescriptor) throws -> [String] {
        if let session = try resolvedSSOSessionName(for: profile) {
            return ["sso", "login", "--sso-session", session]
        }
        return (profile.kind == "sso" ? ["sso", "login"] : ["login"]) + ["--profile", profile.name]
    }

    func resolvedSSOSessionName(for profile: AWSProfileDescriptor) throws -> String? {
        try profile.validate()
        guard profile.kind == "sso" else { return nil }
        let document = try INI(data: readConfig(missing: true) ?? Data())
        func matches(_ section: INI.Section) -> Bool {
            section.fields["sso_start_url"] == profile.ssoStartURL && section.fields["sso_region"] == profile.ssoRegion
        }
        // An explicit native alias remains authoritative when it exists.
        if let section = document.profile(profile.name),
           let native = try descriptor(name: profile.name, fields: section.fields, document: document), native.id == profile.id {
            return native.ssoSessionName.isEmpty ? nil : native.ssoSessionName
        }
        // Preserve the local session of a deliberately replaced native alias.
        // Do not borrow another local user's session just because portals match.
        for installation in try installations() where installation.descriptor.id == profile.id && (installation.targetName == profile.name || installation.descriptor.name == profile.name) {
            if let original = installation.originalProfile,
               let section = try INI(data: Data(original.utf8)).profile(installation.targetName),
               let native = try descriptor(name: installation.targetName, fields: section.fields, document: document), native.id == profile.id {
                return native.ssoSessionName.isEmpty ? nil : native.ssoSessionName
            }
        }
        guard !profile.ssoSessionName.isEmpty else { return nil }
        if let local = document.sections.first(where: { $0.name == "sso-session " + profile.ssoSessionName }), matches(local) {
            return profile.ssoSessionName
        }
        // All roles imported from one named session share the same local login.
        // Keep different named sessions separate even when their portals match.
        let identity = try JSONSerialization.data(withJSONObject: [profile.ssoStartURL, profile.ssoRegion, profile.ssoSessionName])
        let session = "terminaldb-sso-" + AWSProfileDescriptor.hash(identity)
        if let local = document.sections.first(where: { $0.name == "sso-session " + session }), !matches(local) {
            throw PeerFailure("The private AWS session name already belongs to another portal. Review the AWS configuration before signing in.")
        }
        return session
    }

    // Cached SSO token freshness is independent of longer-lived account/role
    // credentials. The official AWS CLI owns authentication and token refresh.
    // Only status metadata leaves this bounded, local-only read.
    func authenticationStatus(for profile: AWSProfileDescriptor, now: Date = Date()) -> [String: Any] {
        guard profile.kind == "sso" else { return ["state": "notApplicable"] }
        var result: [String: Any] = ["state": "unknown"]
        do {
            let session = try resolvedSSOSessionName(for: profile)
            if let session { result["sessionName"] = session }
            let filename = Self.ssoCacheFilename(session: session, startURL: profile.ssoStartURL)
            guard var bytes = try read(ssoCacheURL.appendingPathComponent(filename), missing: true, maximumBytes: 65_536) else {
                result["state"] = "missing"; return result
            }
            defer { bytes.resetBytes(in: 0..<bytes.count) }
            let metadata = try JSONDecoder().decode(SSOCacheMetadata.self, from: bytes)
            guard metadata.hasAccessToken, metadata.startURL == profile.ssoStartURL, metadata.region == profile.ssoRegion,
                  let expiry = Self.ssoDate(metadata.expiresAt), expiry.timeIntervalSince1970.isFinite else { return result }
            result["expiresAt"] = expiry.timeIntervalSince1970
            result["state"] = expiry > now ? "current" : "expired"
        } catch { /* Unreadable or unsafe cache is unknown, never signed in. */ }
        return result
    }

    // AWS CLI names a session's token cache by the SHA-1 of the sso-session
    // name, or of the start URL for legacy profiles without a named session.
    private static func ssoCacheFilename(session: String?, startURL: String) -> String {
        Insecure.SHA1.hash(data: Data((session ?? startURL).utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    // The sign-in this profile uses on this Mac, or nil for a non-SSO profile.
    func sessionReference(for profile: AWSProfileDescriptor) -> AWSSSOSessionReference? {
        guard profile.kind == "sso" else { return nil }
        let session: String?
        do { session = try resolvedSSOSessionName(for: profile) } catch { return nil }
        return AWSSSOSessionReference(name: session ?? "", startURL: profile.ssoStartURL, region: profile.ssoRegion)
    }
    func ssoSessionCacheFile(for session: AWSSSOSessionReference) -> URL {
        ssoCacheURL.appendingPathComponent(Self.ssoCacheFilename(session: session.name.isEmpty ? nil : session.name, startURL: session.startURL))
    }

    // The token cache file that belongs to this profile's SSO session.
    func ssoSessionCacheFile(for profile: AWSProfileDescriptor) -> URL? {
        sessionReference(for: profile).map { ssoSessionCacheFile(for: $0) }
    }

    // Presence and freshness flags only. Token values are decoded into
    // booleans and the raw bytes are wiped before this returns.
    func ssoSessionCacheStatus(for profile: AWSProfileDescriptor, now: Date = Date()) -> AWSSSOSessionCacheStatus {
        sessionReference(for: profile).map { ssoSessionCacheStatus(for: $0, now: now) } ?? AWSSSOSessionCacheStatus()
    }
    func ssoSessionCacheStatus(for session: AWSSSOSessionReference, now: Date = Date()) -> AWSSSOSessionCacheStatus {
        var status = AWSSSOSessionCacheStatus()
        let file = ssoSessionCacheFile(for: session)
        do {
            guard var bytes = try read(file, missing: true, maximumBytes: 65_536) else { return status }
            defer { bytes.resetBytes(in: 0..<bytes.count) }
            status.present = true
            var st = stat()
            if lstat(file.path, &st) == 0 {
                status.modifiedAt = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000
            }
            let metadata = try JSONDecoder().decode(SSOCacheMetadata.self, from: bytes)
            guard metadata.startURL == session.startURL, metadata.region == session.region else { status.mismatched = true; return status }
            status.readable = true
            status.hasRefreshToken = metadata.hasRefreshToken
            if let expiry = Self.ssoDate(metadata.expiresAt), expiry.timeIntervalSince1970.isFinite {
                status.accessTokenExpiresAt = expiry.timeIntervalSince1970
                status.accessTokenCurrent = metadata.hasAccessToken && expiry > now
            }
            if let registration = Self.ssoDate(metadata.registrationExpiresAt), registration.timeIntervalSince1970.isFinite {
                status.registrationExpiresAt = registration.timeIntervalSince1970
                status.refreshPossible = metadata.hasRefreshToken && metadata.hasClient && registration > now
            }
        } catch { /* An unreadable or unsafe cache reports only its presence. */ }
        return status
    }

    // Copies exactly this session's token cache into a private directory for
    // a sandboxed AWS CLI run. Returns false when the session has no cache.
    func copySSOSessionCache(for profile: AWSProfileDescriptor, into directory: URL) throws -> Bool {
        guard let session = sessionReference(for: profile) else { throw PeerFailure("Choose an AWS SSO profile.") }
        return try copySSOSessionCache(for: session, into: directory)
    }
    func copySSOSessionCache(for session: AWSSSOSessionReference, into directory: URL) throws -> Bool {
        let file = ssoSessionCacheFile(for: session)
        guard var bytes = try read(file, missing: true, maximumBytes: 65_536) else { return false }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        let metadata = try JSONDecoder().decode(SSOCacheMetadata.self, from: bytes)
        guard metadata.startURL == session.startURL, metadata.region == session.region else {
            throw PeerFailure("The AWS session cache belongs to another portal.")
        }
        try self.directory(directory, create: false, privateMode: true)
        try atomicWrite(bytes, to: directory.appendingPathComponent(file.lastPathComponent), mode: 0o600)
        return true
    }

    // Removes only this session's token cache. Other sessions' caches and
    // issued role credentials are never touched.
    func removeSSOSessionCache(for profile: AWSProfileDescriptor) throws {
        guard let session = sessionReference(for: profile) else { throw PeerFailure("Choose an AWS SSO profile.") }
        try removeSSOSessionCache(for: session)
    }
    func removeSSOSessionCache(for session: AWSSSOSessionReference) throws {
        let file = ssoSessionCacheFile(for: session)
        guard FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path) else { return }
        let dir = try directoryFD(file.deletingLastPathComponent()); defer { Darwin.close(dir) }
        var st = stat()
        guard fstatat(dir, file.lastPathComponent, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return }
            throw PeerFailure("The AWS session cache could not be inspected safely.")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid() else { throw PeerFailure("The AWS session cache is not a regular file.") }
        guard unlinkat(dir, file.lastPathComponent, 0) == 0 || errno == ENOENT else { throw PeerFailure("The AWS session cache could not be removed.") }
    }

    // AWS CLI names a session's cache by its sso-session name, so renaming
    // the session would otherwise sign it out. The file is moved only when
    // the portal is unchanged and nothing already uses the new name.
    func moveSSOSessionCache(from old: AWSSSOSessionReference, to new: AWSSSOSessionReference) {
        guard old.startURL == new.startURL, old.region == new.region, old.name != new.name, !new.name.isEmpty else { return }
        let source = ssoSessionCacheFile(for: old), destination = ssoSessionCacheFile(for: new)
        guard ssoSessionCacheStatus(for: old).readable, let dir = try? directoryFD(source.deletingLastPathComponent()) else { return }
        defer { Darwin.close(dir) }
        var st = stat()
        guard fstatat(dir, destination.lastPathComponent, &st, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else { return }
        _ = renameat(dir, source.lastPathComponent, dir, destination.lastPathComponent)
    }

    // AWS CLI v2 names a console-login cache by the SHA-256 of login_session.
    func loginCacheFile(for profile: AWSProfileDescriptor) -> URL? {
        guard profile.kind == "login", !profile.loginSession.isEmpty else { return nil }
        return loginCacheURL.appendingPathComponent(AWSProfileDescriptor.hash(Data(profile.loginSession.utf8)) + ".json")
    }

    // Presence and refresh ability only. No credential or token value is
    // kept, and the raw bytes are wiped before this returns.
    func loginCacheStatus(for profile: AWSProfileDescriptor, now: Date = Date()) -> AWSLoginCacheStatus {
        var status = AWSLoginCacheStatus()
        guard let file = loginCacheFile(for: profile) else { return status }
        do {
            guard var bytes = try read(file, missing: true, maximumBytes: 65_536) else { return status }
            defer { bytes.resetBytes(in: 0..<bytes.count) }
            status.present = true
            var st = stat()
            if lstat(file.path, &st) == 0 {
                status.modifiedAt = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000
            }
            let metadata = try JSONDecoder().decode(LoginCacheMetadata.self, from: bytes)
            guard metadata.accountID.isEmpty || metadata.accountID == profile.accountID else { return status }
            status.readable = true
            status.refreshable = metadata.refreshable
            if let expiry = Self.ssoDate(metadata.expiresAt), expiry.timeIntervalSince1970.isFinite {
                status.credentialsCurrent = expiry > now; status.credentialsExpireAt = expiry.timeIntervalSince1970
            }
        } catch { /* An unreadable or unsafe cache reports only its presence. */ }
        return status
    }

    // The IAM Identity Center portal for a region. Derived only from a
    // validated region. A disposable test can point it at a loopback server
    // through a fixture file; no caller or configuration value can.
    func portalEndpoint(region: String) -> URL? {
        if SharedAccountCodeIdentity.fixture {
            let file = root.deletingLastPathComponent().appendingPathComponent("aws-fixture/portal-endpoint")
            guard let text = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URLComponents(string: text), url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
                  url.path.isEmpty, url.query == nil else { return nil }
            return url.url
        }
        guard AWSSSOSessionReference.validRegion(region) else { return nil }
        return URL(string: "https://portal.sso." + region + (region.hasPrefix("cn-") ? ".amazonaws.com.cn" : ".amazonaws.com"))
    }

    // MARK: SSO access token refresh
    //
    // AWS CLI refreshes an expired access token with the session's cached
    // refresh token and client registration (the OIDC CreateToken refresh
    // grant), then saves the new token to the same cache file. TerminalDB
    // does exactly that when it needs a current token and AWS CLI has not
    // refreshed it. The refresh token and client secret go only into this
    // one request to AWS, and no token value is returned to a caller.

    struct SSOTokenRefresh {
        let request: URLRequest
        fileprivate let cacheDigest: String
    }
    enum SSOTokenRefreshOutcome { case refreshed, signInRequired, failed }

    // The IAM Identity Center OIDC service for a region, derived only from a
    // validated region. A disposable test reaches its loopback stand-in
    // through the same fixture file as the portal.
    func oidcEndpoint(region: String) -> URL? {
        if SharedAccountCodeIdentity.fixture { return portalEndpoint(region: region) }
        guard AWSSSOSessionReference.validRegion(region) else { return nil }
        return URL(string: "https://oidc." + region + (region.hasPrefix("cn-") ? ".amazonaws.com.cn" : ".amazonaws.com"))
    }

    // Nil when the session cannot be refreshed: no refresh token, no client
    // registration, or a registration that has expired. That needs a sign-in.
    func ssoTokenRefresh(for session: AWSSSOSessionReference, timeout: Double, now: Date = Date()) -> SSOTokenRefresh? {
        guard session.valid, let endpoint = oidcEndpoint(region: session.region), var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return nil }
        components.path = "/token"
        guard let url = components.url else { return nil }
        do {
            guard var bytes = try read(ssoSessionCacheFile(for: session), missing: true, maximumBytes: 65_536) else { return nil }
            defer { bytes.resetBytes(in: 0..<bytes.count) }
            guard let cached = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  cached["startUrl"] as? String == session.startURL, cached["region"] as? String == session.region,
                  let refreshToken = cached["refreshToken"] as? String, let clientID = cached["clientId"] as? String,
                  let clientSecret = cached["clientSecret"] as? String, let registration = cached["registrationExpiresAt"] as? String,
                  [refreshToken, clientID, clientSecret].allSatisfy({ !$0.isEmpty && $0.utf8.count <= 16_384 && !AWSProfileDescriptor.breaksLine($0) }),
                  let registrationEnd = Self.ssoDate(registration), registrationEnd > now else { return nil }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
            request.httpMethod = "POST"
            request.httpShouldHandleCookies = false
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["grantType": "refresh_token", "clientId": clientID, "clientSecret": clientSecret, "refreshToken": refreshToken])
            return SSOTokenRefresh(request: request, cacheDigest: AWSProfileDescriptor.hash(bytes))
        } catch { return nil }
    }

    // Saves a refreshed token the way AWS CLI does: the new access token and
    // expiry, the new refresh token when AWS issued one, and everything else
    // in the cache file unchanged. If AWS CLI rewrote the file meanwhile, its
    // token is kept and nothing is written.
    func completeSSOTokenRefresh(_ refresh: SSOTokenRefresh, for session: AWSSSOSessionReference, status: Int, body: Data, now: Date = Date()) -> SSOTokenRefreshOutcome {
        guard body.count <= 65_536, let reply = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return .failed }
        guard status == 200 else {
            // AWS refusing the grant or the registration means the session
            // is over. Throttling and server errors do not.
            let refusals: Set<String> = ["invalid_grant", "expired_token", "invalid_client", "unauthorized_client", "access_denied"]
            return (status == 400 || status == 401) && refusals.contains(reply["error"] as? String ?? "") ? .signInRequired : .failed
        }
        guard let accessToken = reply["accessToken"] as? String, !accessToken.isEmpty, accessToken.utf8.count <= 8192, !AWSProfileDescriptor.breaksLine(accessToken),
              let lifetime = (reply["expiresIn"] as? NSNumber)?.doubleValue, lifetime.isFinite, lifetime >= 60, lifetime <= 604_800 else { return .failed }
        let file = ssoSessionCacheFile(for: session)
        do {
            guard var bytes = try read(file, missing: true, maximumBytes: 65_536) else { return .signInRequired }
            defer { bytes.resetBytes(in: 0..<bytes.count) }
            guard AWSProfileDescriptor.hash(bytes) == refresh.cacheDigest else {
                return ssoSessionCacheStatus(for: session, now: now.addingTimeInterval(60)).accessTokenCurrent ? .refreshed : .failed
            }
            guard var cached = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return .failed }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
            cached["accessToken"] = accessToken
            cached["expiresAt"] = formatter.string(from: now.addingTimeInterval(lifetime))
            if let rotated = reply["refreshToken"] as? String, !rotated.isEmpty, rotated.utf8.count <= 16_384, !AWSProfileDescriptor.breaksLine(rotated) { cached["refreshToken"] = rotated }
            var updated = try JSONSerialization.data(withJSONObject: cached)
            defer { updated.resetBytes(in: 0..<updated.count) }
            try atomicWrite(updated, to: file, mode: 0o600)
            return .refreshed
        } catch { return .failed }
    }

    enum PortalOperation { case accounts, roles(accountID: String) }

    // Builds one ListAccounts or ListAccountRoles request. The cached access
    // token goes only into this request's bearer header. Returns nil when no
    // current token is cached for the session.
    func portalRequest(_ operation: PortalOperation, session: AWSSSOSessionReference, nextToken: String?, timeout: Double, now: Date = Date()) -> URLRequest? {
        guard session.valid, let endpoint = portalEndpoint(region: session.region), var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return nil }
        var query = [URLQueryItem(name: "max_result", value: "100")]
        switch operation {
        case .accounts: components.path = "/assignment/accounts"
        case .roles(let accountID):
            guard accountID.count == 12, accountID.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            components.path = "/assignment/roles"; query.append(URLQueryItem(name: "account_id", value: accountID))
        }
        if let nextToken {
            guard !nextToken.isEmpty, nextToken.utf8.count <= 4096 else { return nil }
            query.append(URLQueryItem(name: "next_token", value: nextToken))
        }
        components.queryItems = query
        // URLComponents leaves "+" unescaped, which a query parser reads as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { return nil }
        do {
            guard var bytes = try read(ssoSessionCacheFile(for: session), missing: true, maximumBytes: 65_536) else { return nil }
            defer { bytes.resetBytes(in: 0..<bytes.count) }
            let cached = try JSONDecoder().decode(SSOCacheToken.self, from: bytes)
            guard cached.startUrl == session.startURL, cached.region == session.region, !cached.accessToken.isEmpty, cached.accessToken.utf8.count <= 8192,
                  !cached.accessToken.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  let expiry = Self.ssoDate(cached.expiresAt), expiry.timeIntervalSince1970 > now.timeIntervalSince1970 + 30 else { return nil }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
            request.httpMethod = "GET"
            request.httpShouldHandleCookies = false
            request.setValue(cached.accessToken, forHTTPHeaderField: "x-amz-sso_bearer_token")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            return request
        } catch { return nil }
    }

    private struct SSOCacheToken: Decodable {
        var startUrl: String
        var region: String
        var expiresAt: String
        var accessToken: String
    }
    private struct LoginCacheMetadata: Decodable {
        var accountID: String
        var expiresAt: String
        var refreshable: Bool
        enum CodingKeys: String, CodingKey { case accessToken, refreshToken, clientId, dpopKey }
        enum AccessKeys: String, CodingKey { case accountId, expiresAt }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            let access = try fields.nestedContainer(keyedBy: AccessKeys.self, forKey: .accessToken)
            accountID = try access.decodeIfPresent(String.self, forKey: .accountId) ?? ""
            expiresAt = try access.decode(String.self, forKey: .expiresAt)
            refreshable = try [CodingKeys.refreshToken, .clientId, .dpopKey].allSatisfy { !(try fields.decodeIfPresent(String.self, forKey: $0) ?? "").isEmpty }
        }
    }

    private struct SSOCacheMetadata: Decodable {
        var startURL: String
        var region: String
        var expiresAt: String
        var hasAccessToken: Bool
        var hasRefreshToken: Bool
        var hasClient: Bool
        var registrationExpiresAt: String
        enum CodingKeys: String, CodingKey { case startUrl, region, expiresAt, accessToken, refreshToken, clientId, clientSecret, registrationExpiresAt }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            startURL = try fields.decode(String.self, forKey: .startUrl)
            region = try fields.decode(String.self, forKey: .region)
            expiresAt = try fields.decode(String.self, forKey: .expiresAt)
            hasAccessToken = !(try fields.decodeIfPresent(String.self, forKey: .accessToken) ?? "").isEmpty
            hasRefreshToken = !(try fields.decodeIfPresent(String.self, forKey: .refreshToken) ?? "").isEmpty
            hasClient = !((try? fields.decodeIfPresent(String.self, forKey: .clientId)) ?? "").isEmpty && !((try? fields.decodeIfPresent(String.self, forKey: .clientSecret)) ?? "").isEmpty
            registrationExpiresAt = ((try? fields.decodeIfPresent(String.self, forKey: .registrationExpiresAt)) ?? nil) ?? ""
        }
    }
    private static func ssoDate(_ text: String) -> Date? {
        let normalized = text.hasSuffix("UTC") ? String(text.dropLast(3)) + "Z" : text
        let formatter = ISO8601DateFormatter()
        if let value = formatter.date(from: normalized) { return value }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: normalized)
    }

    func installations() throws -> [AWSProfileInstallation] {
        let path = root.appendingPathComponent("installations")
        guard FileManager.default.fileExists(atPath: path.path) else { return [] }
        try directory(path, create: false, privateMode: true)
        let files = try FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        guard files.count <= 128 else { throw PeerFailure("Too many managed AWS profiles are configured.") }
        return try files.map {
            guard let bytes = try read($0, missing: false) else { throw PeerFailure("The AWS profile record is unavailable.") }
            let record = try JSONDecoder().decode(AWSProfileInstallation.self, from: bytes)
            try record.descriptor.validate()
            guard AWSProfileDescriptor.validName(record.targetName), record.configurationPath == configURL.path,
                  record.backingConfigurationPath == backingConfiguration(for: record.descriptor).path,
                  record.installedProfileHash.count == 64 else { throw PeerFailure("The managed AWS profile record is invalid.") }
            return record
        }
    }

    // Only this explicit call changes ~/.aws/config. A matching source profile
    // requires approval; a different existing target is never silently replaced.
    @discardableResult func install(_ profile: AWSProfileDescriptor, targetName: String, launcherPath: String, allowReplacingSource: Bool = false) throws -> AWSProfileInstallation {
        try profile.validate()
        guard AWSProfileDescriptor.validName(targetName), launcherPath.hasPrefix("/"), launcherPath.utf8.count <= 4096,
              !launcherPath.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw PeerFailure("Choose a valid AWS profile name and installed credential helper.") }
        return try locked {
            let bytes = try self.readConfig(missing: true) ?? Data()
            let document = try INI(data: bytes)
            let section = document.profile(targetName)
            let existing = try self.installations().first { $0.targetName == targetName }
            if let existing {
                guard existing.descriptor.id == profile.id,
                      section.map({ AWSProfileDescriptor.hash(Data($0.raw.utf8)) }) == existing.installedProfileHash else {
                    throw PeerFailure("That AWS profile has changed. Restore or choose another profile name.")
                }
                return existing
            }
            if let section {
                guard allowReplacingSource,
                      let source = try self.descriptor(name: targetName, fields: section.fields, document: document), source.id == profile.id else {
                    throw PeerFailure("That AWS profile name already exists. Choose another name, or explicitly replace its matching sign-in profile.")
                }
            }
            let backing = try self.prepareBackingConfig(profile)
            let newline = document.newline
            // credential_process has its own argument parser, not a shell. Quote
            // every argument using double-quote/backslash escaping for that parser.
            let command = [launcherPath, "--aws-credentials", profile.id].map(Self.quoteArgument).joined(separator: " ")
            var profileLines = [targetName == "default" ? "[default]" : "[profile \(targetName)]", "# Managed by TerminalDB. Restore in AWS Access to use the original sign-in."]
            if let section {
                for line in section.lines.dropFirst() {
                    if let key = INI.keyValue(line)?.0, Self.sourceKeys.contains(key) { continue }
                    profileLines.append(INI.content(line))
                }
            } else if !profile.region.isEmpty { profileLines.append("region = \(profile.region)") }
            profileLines.append("credential_process = \(command)")
            let replacement = profileLines.joined(separator: newline) + newline
            let updated = document.replacing(section, with: replacement)
            let backupDirectory = self.root.appendingPathComponent("backups")
            try self.directory(backupDirectory, create: true, privateMode: true)
            let backup = backupDirectory.appendingPathComponent(UUID().uuidString + ".config")
            try self.atomicWrite(bytes, to: backup, mode: 0o600)
            var record = AWSProfileInstallation(descriptor: profile, targetName: targetName, configurationPath: self.configURL.path, backingConfigurationPath: backing.path, backupPath: backup.path, originalProfile: section?.raw, installedProfileHash: AWSProfileDescriptor.hash(Data(replacement.utf8)))
            if section == nil && !bytes.isEmpty && bytes.last != 10 { record.appendedSeparator = newline }
            let records = self.root.appendingPathComponent("installations")
            try self.directory(records, create: true, privateMode: true)
            let recordURL = self.installationURL(targetName)
            // Persist the recovery record before editing the public config. If
            // interrupted, restore refuses to overwrite an unexpected profile.
            try self.atomicWrite(try JSONEncoder().encode(record), to: recordURL, mode: 0o600)
            do {
                guard try self.readConfig(missing: true) ?? Data() == bytes else { throw PeerFailure("The AWS configuration changed while preparing this profile. Try again; your edits were kept.") }
                try self.writeConfig(updated, created: false)
            }
            catch { try? FileManager.default.removeItem(at: recordURL); throw error }
            return record
        }
    }

    func restore(_ installation: AWSProfileInstallation) throws {
        try installation.descriptor.validate()
        guard installation.configurationPath == configURL.path, AWSProfileDescriptor.validName(installation.targetName) else { throw PeerFailure("The AWS profile recovery record belongs to another configuration.") }
        try locked {
            guard let stored = try self.installations().first(where: { $0.targetName == installation.targetName }), stored == installation else { throw PeerFailure("The AWS profile recovery record changed. Review its backup before continuing.") }
            let bytes = try self.readConfig(missing: false) ?? Data()
            let document = try INI(data: bytes)
            guard let current = document.profile(installation.targetName), AWSProfileDescriptor.hash(Data(current.raw.utf8)) == installation.installedProfileHash else {
                throw PeerFailure("That AWS profile was edited outside TerminalDB. Your changes were kept; restore it manually from the private backup.")
            }
            guard try self.readConfig(missing: false) == bytes else { throw PeerFailure("The AWS configuration changed during restoration. Your edits were kept.") }
            try self.writeConfig(document.replacing(current, with: installation.originalProfile ?? "", removingAppendedSeparator: installation.appendedSeparator), created: false)
            try FileManager.default.removeItem(at: self.installationURL(installation.targetName))
        }
    }

    // MARK: Profile and sign-in management
    //
    // Every edit below runs under the configuration lock, keeps a private
    // backup of the previous file, changes only the named sections, and is
    // installed atomically. Comments, unknown keys, ordering and unrelated
    // sections are preserved byte for byte.

    // The private folder that holds a copy of the configuration from before
    // each edit, created on first use so there is always something to show.
    // Nil when it cannot be made safely.
    func backupDirectory() -> URL? {
        let backups = root.appendingPathComponent("backups")
        do {
            try directory(root, create: true, privateMode: true)
            try directory(backups, create: true, privateMode: true)
            return backups
        } catch { return nil }
    }

    // Whether the app may edit ~/.aws/config, and a sentence explaining why
    // not. A missing file or directory is fine: it is created on first use.
    func editability() -> (writable: Bool, issue: String) {
        let parent = configURL.deletingLastPathComponent()
        var st = stat()
        do {
            _ = try INI(data: readConfig(missing: true) ?? Data())
            _ = try installations()
            let place = location()
            if place.dangling {
                return (false, "The AWS configuration file is a link to a file that does not exist, so TerminalDB cannot change it.")
            }
            if FileManager.default.fileExists(atPath: parent.path) {
                try directory(parent, create: false)
                guard access(parent.path, W_OK) == 0 else {
                    return (false, "The AWS configuration folder is read-only, so TerminalDB cannot save changes to it.")
                }
                let lock = parent.appendingPathComponent(".terminaldb-aws-config.lock")
                if lstat(lock.path, &st) == 0 {
                    guard (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), st.st_nlink == 1 else {
                        return (false, "The AWS configuration lock file is unsafe, so TerminalDB will not change the configuration.")
                    }
                }
            } else if lstat(parent.path, &st) == 0 {
                // A dangling link or other non-directory where ~/.aws belongs.
                return (false, "The AWS configuration folder is not a regular folder, so TerminalDB will not change it.")
            }
            if place.linked {
                // An edit replaces the file the link points to, in its own
                // folder, so the link itself is never touched.
                let folder = place.url.deletingLastPathComponent()
                guard (try? directory(folder, create: false)) != nil else {
                    return (false, "The AWS configuration file is a link into a folder that is not yours alone, so TerminalDB will not change it. Edit the file it points to instead.")
                }
                guard access(folder.path, W_OK) == 0 else {
                    return (false, "The AWS configuration file is a link into a read-only folder, so TerminalDB cannot save changes to it.")
                }
            }
            // Each edit first keeps a private copy of the previous file.
            for folder in [root, root.appendingPathComponent("backups")] where lstat(folder.path, &st) == 0 {
                guard (try? directory(folder, create: false, privateMode: true)) != nil, access(folder.path, W_OK) == 0 else {
                    return (false, "TerminalDB cannot keep a private copy of the AWS configuration before changing it, so it will not change it.")
                }
            }
            return (true, "")
        } catch {
            return (false, (error as? PeerFailure)?.message ?? "The AWS configuration could not be read safely.")
        }
    }

    // A private configuration holding only one sso-session, for signing in
    // before any profile uses it. Nothing else from the user's file enters it.
    @discardableResult func prepareSessionBackingConfig(_ session: AWSSSOSessionReference) throws -> URL {
        guard session.valid, !session.name.isEmpty else { throw PeerFailure("The AWS sign-in description is invalid.") }
        try directory(root, create: true, privateMode: true)
        let lines = ["[sso-session \(session.name)]", "sso_start_url = \(session.startURL)", "sso_region = \(session.region)", "sso_registration_scopes = sso:account:access"]
        let identity = (try? JSONSerialization.data(withJSONObject: [session.startURL, session.region, session.name])) ?? Data()
        let file = root.appendingPathComponent("session-" + AWSProfileDescriptor.hash(identity) + ".config")
        try atomicWrite(Data((lines.joined(separator: "\n") + "\n").utf8), to: file, mode: 0o600)
        return file
    }

    // `aws login` writes login_session into the profile it signs in. A new
    // console-login profile signs in against this private file first, so the
    // user's configuration changes only after the sign-in succeeded.
    func preparePendingLoginConfig(name: String, region: String) throws -> URL {
        guard AWSProfileDescriptor.validName(name), AWSSSOSessionReference.validRegion(region) else { throw PeerFailure("Enter a valid profile name and AWS Region.") }
        try directory(root, create: true, privateMode: true)
        let file = root.appendingPathComponent("pending-login-" + UUID().uuidString + ".config")
        try atomicWrite(Data(((name == "default" ? "[default]" : "[profile \(name)]") + "\nregion = \(region)\n").utf8), to: file, mode: 0o600)
        return file
    }
    func removePendingLoginConfig(_ file: URL) {
        guard file.deletingLastPathComponent().path == root.path, file.lastPathComponent.hasPrefix("pending-login-") else { return }
        try? FileManager.default.removeItem(at: file)
    }
    // Reads back what `aws login` recorded and adds the profile to the user's
    // configuration. Only the validated session ARN and region are copied.
    func completePendingLogin(_ file: URL, name: String, region: String) throws -> AWSProfileDescriptor {
        guard file.deletingLastPathComponent().path == root.path, file.lastPathComponent.hasPrefix("pending-login-"),
              let bytes = try read(file, missing: false, maximumBytes: 65_536) else { throw PeerFailure("The AWS sign-in result is unavailable.") }
        let pending = try INI(data: bytes)
        guard let section = pending.profile(name), let session = section.fields["login_session"],
              !Self.unsafeAuthentication.contains(where: { section.fields[$0] != nil }),
              let descriptor = try descriptor(name: name, fields: ["login_session": session, "region": section.fields["region"] ?? region], document: pending) else {
            throw PeerFailure("AWS did not report a signed-in identity for this profile. Try signing in again.")
        }
        try mutate { editor in
            guard editor.document.profile(name) == nil, try !self.installations().contains(where: { $0.targetName == name }) else {
                throw PeerFailure("A profile named \(name) already exists. Choose another name.")
            }
            var settings = [("login_session", descriptor.loginSession)]
            if !descriptor.region.isEmpty { settings.append(("region", descriptor.region)) }
            try editor.append(header: Editor.newHeader(profile: name), settings: settings)
        }
        return descriptor
    }

    // Sign-in files left behind if the app quit during a console sign-in.
    func removeStalePendingLogins() {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix("pending-login-") && name.hasSuffix(".config") {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    // Managed mappings that replaced a profile of this sign-in. Restoring one
    // brings back a section that uses the sign-in again.
    func managedProfiles(using session: AWSSSOSessionReference) throws -> [AWSProfileInstallation] {
        try installations().filter { installation in
            guard let original = installation.originalProfile, let fields = try? INI(data: Data(original.utf8)).profile(installation.targetName)?.fields else { return false }
            return session.name.isEmpty
                ? fields["sso_session"] == nil && fields["sso_start_url"] == session.startURL && fields["sso_region"] == session.region
                : fields["sso_session"] == session.name
        }
    }

    func createSSOSession(_ session: AWSSSOSessionReference) throws {
        guard session.valid, !session.name.isEmpty else { throw PeerFailure("Enter a name, an https start URL and an AWS Region for this sign-in.") }
        try mutate { editor in
            guard editor.document.section("sso-session " + session.name) == nil else {
                throw PeerFailure("A sign-in named \(session.name) already exists. Choose another name.")
            }
            try editor.append(header: "sso-session " + session.name,
                              settings: [("sso_start_url", session.startURL), ("sso_region", session.region), ("sso_registration_scopes", "sso:account:access")])
        }
    }

    // Renames or repoints a named sso-session. Profiles that use it follow a
    // rename. Returns the names of the profiles that use the session.
    @discardableResult func updateSSOSession(named old: String, to session: AWSSSOSessionReference, commit: Bool = true) throws -> [String] {
        guard AWSProfileDescriptor.validName(old), session.valid, !session.name.isEmpty else { throw PeerFailure("Enter a name, an https start URL and an AWS Region for this sign-in.") }
        return try mutate(commit: commit) { editor in
            guard let current = editor.document.section("sso-session " + old), !Self.unsafeAuthentication.contains(where: { current.fields[$0] != nil }) else {
                throw PeerFailure("This sign-in is no longer in your AWS configuration.")
            }
            // Every section that names the session follows a rename, including
            // one that another spelling of the same profile name replaces.
            let users = editor.document.sections.filter { $0.profileName != nil && $0.fields["sso_session"] == old }
            if session.name != old {
                guard editor.document.section("sso-session " + session.name) == nil else {
                    throw PeerFailure("A sign-in named \(session.name) already exists. Choose another name.")
                }
                try editor.rename(section: "sso-session " + old, to: "sso-session " + session.name)
                for user in users { try editor.set("sso_session", session.name, in: user.name) }
            }
            if current.fields["sso_start_url"] != session.startURL { try editor.set("sso_start_url", session.startURL, in: "sso-session " + session.name) }
            if current.fields["sso_region"] != session.region { try editor.set("sso_region", session.region, in: "sso-session " + session.name) }
            return Array(Set(users.compactMap(\.profileName))).sorted()
        }
    }

    // Gives a legacy start URL sign-in a named sso-session. Its profiles keep
    // their account and role and switch to the session. Returns their names.
    @discardableResult func convertLegacySSO(startURL: String, region: String, to session: AWSSSOSessionReference, commit: Bool = true) throws -> [String] {
        guard session.valid, !session.name.isEmpty else { throw PeerFailure("Enter a name, an https start URL and an AWS Region for this sign-in.") }
        return try mutate(commit: commit) { editor in
            guard editor.document.section("sso-session " + session.name) == nil else {
                throw PeerFailure("A sign-in named \(session.name) already exists. Choose another name.")
            }
            let managed = Set(try self.installations().map(\.targetName))
            let users = try editor.document.sections.filter { section in
                guard let name = section.profileName, !managed.contains(name), section.fields["sso_session"] == nil,
                      section.fields["sso_start_url"] == startURL, section.fields["sso_region"] == region else { return false }
                return try self.descriptor(name: name, fields: section.fields, document: editor.document) != nil
            }
            guard !users.isEmpty else { throw PeerFailure("This sign-in is no longer in your AWS configuration.") }
            for user in users {
                let header = user.name
                try editor.set("sso_start_url", nil, in: header)
                try editor.set("sso_region", nil, in: header)
                try editor.set("sso_session", session.name, in: header)
            }
            try editor.append(header: "sso-session " + session.name,
                              settings: [("sso_start_url", session.startURL), ("sso_region", session.region), ("sso_registration_scopes", "sso:account:access")])
            return Array(Set(users.compactMap(\.profileName))).sorted()
        }
    }

    // Removes profile sections and, optionally, one sso-session in a single
    // write. A managed mapping must be restored before its name is removed.
    func remove(profiles names: [String], ssoSession: String? = nil, commit: Bool = true) throws {
        try mutate(commit: commit) { editor in
            let managed = Set(try self.installations().map(\.targetName))
            for name in names {
                guard AWSProfileDescriptor.validName(name), !managed.contains(name) else {
                    throw PeerFailure("The profile \(name) uses shared access managed by TerminalDB. Remove it from this Mac first.")
                }
                // Exactly the section AWS CLI uses for this name. Another
                // spelling of the same name, if there is one, is left alone.
                guard let section = editor.document.profile(name) else { continue }
                try editor.remove(section: section.name)
            }
            if let ssoSession {
                guard AWSProfileDescriptor.validName(ssoSession) else { throw PeerFailure("Choose an AWS sign-in.") }
                if let user = editor.document.sections.first(where: { $0.profileName != nil && $0.fields["sso_session"] == ssoSession })?.profileName {
                    throw PeerFailure("The profile \(user) still uses this sign-in. Delete its profiles too, or remove them first.")
                }
                if editor.document.section("sso-session " + ssoSession) != nil { try editor.remove(section: "sso-session " + ssoSession) }
            }
        }
    }

    // Appends profiles that use one sign-in. A legacy sign-in (empty name)
    // gets the legacy start URL keys instead of sso_session.
    @discardableResult func addSSOProfiles(_ profiles: [AWSNewSSOProfile], session: AWSSSOSessionReference) throws -> [AWSProfileDescriptor] {
        guard session.valid, !profiles.isEmpty, profiles.count <= Self.maximumProfiles else { throw PeerFailure("Choose at least one account and role to add.") }
        guard Set(profiles.map(\.name)).count == profiles.count else { throw PeerFailure("Each new profile needs its own name.") }
        for profile in profiles {
            guard AWSProfileDescriptor.validName(profile.name) else { throw PeerFailure("\(profile.name.isEmpty ? "A profile name" : profile.name) is not a valid profile name.") }
            guard profile.accountID.count == 12, profile.accountID.utf8.allSatisfy({ (48...57).contains($0) }) else { throw PeerFailure("Enter the 12 digit AWS account ID for \(profile.name).") }
            guard Self.validRoleName(profile.roleName) else { throw PeerFailure("Enter a valid role name for \(profile.name).") }
            guard profile.region.isEmpty || AWSSSOSessionReference.validRegion(profile.region) else { throw PeerFailure("Enter a valid AWS Region for \(profile.name), such as us-east-1.") }
        }
        return try mutate { editor in
            if !session.name.isEmpty {
                guard Self.ssoSessions(in: editor.document).contains(session) else { throw PeerFailure("This sign-in is no longer in your AWS configuration.") }
            }
            let managed = Set(try self.installations().map(\.targetName))
            for profile in profiles {
                guard editor.document.profile(profile.name) == nil, !managed.contains(profile.name) else {
                    throw PeerFailure("A profile named \(profile.name) already exists. Choose another name.")
                }
                var settings: [(String, String)] = session.name.isEmpty
                    ? [("sso_start_url", session.startURL), ("sso_region", session.region)] : [("sso_session", session.name)]
                settings += [("sso_account_id", profile.accountID), ("sso_role_name", profile.roleName)]
                if !profile.region.isEmpty { settings.append(("region", profile.region)) }
                try editor.append(header: Editor.newHeader(profile: profile.name), settings: settings)
            }
            return try profiles.map { profile in
                guard let section = editor.document.profile(profile.name),
                      let descriptor = try self.descriptor(name: profile.name, fields: section.fields, document: editor.document) else {
                    throw PeerFailure("The profile \(profile.name) could not be added to this sign-in.")
                }
                return descriptor
            }
        }
    }

    // Edits one profile section in place. A nil argument leaves that setting
    // alone; an empty region removes the key. Unknown keys are kept, and a
    // rename also updates source_profile references in other sections.
    @discardableResult func updateProfile(name: String, expectedID: String, newName: String? = nil, region: String? = nil,
                                          accountID: String? = nil, roleName: String? = nil, commit: Bool = true) throws -> AWSProfileDescriptor {
        guard AWSProfileDescriptor.validName(name) else { throw PeerFailure("Choose an AWS profile first.") }
        if let newName { guard AWSProfileDescriptor.validName(newName) else { throw PeerFailure("\(newName.isEmpty ? "That" : newName) is not a valid profile name.") } }
        if let region { guard region.isEmpty || AWSSSOSessionReference.validRegion(region) else { throw PeerFailure("Enter a valid AWS Region, such as us-east-1.") } }
        if let accountID { guard accountID.count == 12, accountID.utf8.allSatisfy({ (48...57).contains($0) }) else { throw PeerFailure("Enter the 12 digit AWS account ID.") } }
        if let roleName { guard Self.validRoleName(roleName) else { throw PeerFailure("Enter a valid role name.") } }
        return try mutate(commit: commit) { editor in
            let managed = Set(try self.installations().map(\.targetName))
            guard !managed.contains(name) else { throw PeerFailure("This profile uses shared access managed by TerminalDB. Remove it from this Mac before editing it.") }
            guard let section = editor.document.profile(name),
                  let current = try self.descriptor(name: name, fields: section.fields, document: editor.document), current.id == expectedID else {
                throw PeerFailure("This profile changed in your AWS configuration. Review it and try again.")
            }
            // The exact section this profile came from, in either spelling.
            var header = section.name
            if accountID != nil || roleName != nil {
                guard current.kind == "sso" else { throw PeerFailure("A console sign-in profile takes its account from the sign-in. Only its name and Region can be edited.") }
            }
            if let region, region != current.region { try editor.set("region", region.isEmpty ? nil : region, in: header) }
            if let accountID, accountID != current.accountID { try editor.set("sso_account_id", accountID, in: header) }
            if let roleName, roleName != current.roleName { try editor.set("sso_role_name", roleName, in: header) }
            if let newName, newName != name {
                guard editor.document.profile(newName) == nil, !managed.contains(newName) else {
                    throw PeerFailure("A profile named \(newName) already exists. Choose another name.")
                }
                try editor.rename(section: header, to: Editor.newHeader(profile: newName))
                header = Editor.newHeader(profile: newName)
                for other in editor.document.sections where other.name != header && other.fields["source_profile"] == name {
                    try editor.set("source_profile", newName, in: other.name)
                }
            }
            let finalName = newName ?? name
            guard let updated = editor.document.profile(finalName),
                  let descriptor = try self.descriptor(name: finalName, fields: updated.fields, document: editor.document) else {
                throw PeerFailure("Those changes would not leave a usable AWS profile. Nothing was changed.")
            }
            return descriptor
        }
    }

    private static func validRoleName(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9+=,.@_-]{1,128}\z"#, options: .regularExpression) != nil
    }

    // With `commit` false the whole edit runs and is validated under the
    // lock, and nothing is written. Callers use it to learn that an edit
    // will succeed before they change anything else on its behalf.
    @discardableResult private func mutate<T>(commit: Bool = true, _ edit: (inout Editor) throws -> T) throws -> T {
        try locked {
            let existing = try self.readConfig(missing: true)
            let bytes = existing ?? Data()
            var editor = Editor(document: try INI(data: bytes))
            let result = try edit(&editor)
            let updated = Data(editor.document.lines.joined().utf8)
            guard updated != bytes else { return result }
            // The result must still be a configuration this app can read.
            guard try self.discover(in: editor.document).count <= Self.maximumProfiles else { throw PeerFailure("Too many AWS profiles are configured.") }
            guard commit else { return result }
            if existing != nil { try self.backupBeforeEdit(bytes) }
            guard try self.readConfig(missing: true) == existing else { throw PeerFailure("The AWS configuration changed while saving. Try again; your edits were kept.") }
            try self.writeConfig(updated, created: existing == nil)
            return result
        }
    }

    // Keeps the previous file privately, and only the most recent edits'
    // worth. Backups that belong to managed mappings are never pruned.
    private func backupBeforeEdit(_ bytes: Data) throws {
        let backups = root.appendingPathComponent("backups")
        try directory(root, create: true, privateMode: true)
        try directory(backups, create: true, privateMode: true)
        let stamp = String(format: "%013.0f", Date().timeIntervalSince1970 * 1000)
        try atomicWrite(bytes, to: backups.appendingPathComponent("edit-" + stamp + "-" + UUID().uuidString + ".config"), mode: 0o600)
        let edits = ((try? FileManager.default.contentsOfDirectory(atPath: backups.path)) ?? []).filter { $0.hasPrefix("edit-") && $0.hasSuffix(".config") }.sorted()
        for name in edits.dropLast(20) { try? FileManager.default.removeItem(at: backups.appendingPathComponent(name)) }
    }

    // Line edits over a parsed document. Each edit reparses and then checks
    // that the settings AWS CLI will read are exactly the intended ones: the
    // one change asked for and nothing else. A file laid out so that an edit
    // would change something else is refused, never written.
    private struct Editor {
        var document: INI

        static let unusualLayout = "This part of your AWS configuration file is laid out in a way TerminalDB cannot edit safely. Nothing was changed. Edit the file directly."
        // The header for a section that does not exist yet.
        static func newHeader(profile name: String) -> String { name == "default" ? "default" : "profile " + name }
        // Compared as bytes: a string comparison treats CRLF as one character
        // that does not end with a line feed.
        private static func terminated(_ line: String) -> Bool { line.utf8.last == 10 }
        private static func safe(_ value: String) -> Bool { !AWSProfileDescriptor.breaksLine(value) }
        private func settings() -> [String: [String: String]] {
            Dictionary(document.sections.map { ($0.name, $0.fields) }, uniquingKeysWith: { first, _ in first })
        }
        private mutating func apply(_ lines: [String], expecting expected: [String: [String: String]]) throws {
            let updated = try INI(data: Data(lines.joined().utf8))
            guard Dictionary(updated.sections.map { ($0.name, $0.fields) }, uniquingKeysWith: { first, _ in first }) == expected,
                  updated.sections.count == expected.count else { throw PeerFailure(Self.unusualLayout) }
            document = updated
        }
        private func required(_ name: String) throws -> INI.Section {
            guard let section = document.section(name) else { throw PeerFailure("That part of the AWS configuration is no longer there.") }
            return section
        }

        mutating func append(header: String, settings: [(String, String)]) throws {
            guard Self.safe(header), !header.contains("["), !header.contains("]"), document.section(header) == nil,
                  settings.allSatisfy({ !$0.1.isEmpty && Self.safe($0.1) }) else {
                throw PeerFailure("The AWS configuration change contains an invalid value.")
            }
            var lines = document.lines
            let newline = document.newline
            if let last = lines.last, !Self.terminated(last) { lines[lines.count - 1] = last + newline }
            if let last = lines.last, document.kinds.last != .blank || !INI.content(last).trimmingCharacters(in: .whitespaces).isEmpty { lines.append(newline) }
            lines.append("[" + header + "]" + newline)
            for (key, value) in settings { lines.append(key + " = " + value + newline) }
            var expected = self.settings()
            expected[header] = Dictionary(settings, uniquingKeysWith: { _, last in last })
            try apply(lines, expecting: expected)
        }

        // Removes the header, its settings and the comments among them. Text
        // after the last setting is kept, since it may introduce the next section.
        mutating func remove(section name: String) throws {
            let section = try required(name)
            var lines = document.lines
            var end = section.range.lowerBound + 1
            for index in end..<section.range.upperBound where document.kinds[index] != .blank { end = index + 1 }
            var after = end
            while after < section.range.upperBound, INI.content(lines[after]).trimmingCharacters(in: .whitespaces).isEmpty { after += 1 }
            let last = after == lines.count
            lines.removeSubrange(section.range.lowerBound..<after)
            // Drop the separator line an appended section was given.
            if last, lines.count >= 2, INI.content(lines[lines.count - 1]).trimmingCharacters(in: .whitespaces).isEmpty,
               !INI.content(lines[lines.count - 2]).trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
            var expected = settings()
            expected.removeValue(forKey: name)
            try apply(lines, expecting: expected)
        }

        // The lines of one setting: its own line and the deeper-indented
        // lines that continue its value.
        private func extent(of index: Int, in body: Range<Int>) -> Range<Int> {
            var end = index + 1, scan = index + 1
            while scan < body.upperBound {
                if document.kinds[scan] == .continuation { end = scan + 1 }
                else if document.kinds[scan] != .blank { break }
                scan += 1
            }
            return index..<end
        }

        // Sets, adds or (with nil) removes one setting of a section. A new
        // setting takes the indentation the section's settings already use.
        mutating func set(_ key: String, _ value: String?, in name: String) throws {
            if let value {
                guard !value.isEmpty, Self.safe(value) else { throw PeerFailure("The AWS configuration change contains an invalid value.") }
            }
            let section = try required(name)
            var lines = document.lines
            let body = (section.range.lowerBound + 1)..<section.range.upperBound
            if let index = body.first(where: { document.kinds[$0] == .option(key) }) {
                let range = extent(of: index, in: body)
                let terminator = Self.terminated(lines[range.upperBound - 1]) ? document.newline : ""
                let indent = String(lines[index].prefix { $0 == " " || $0 == "\t" })
                lines.replaceSubrange(range, with: value.map { [indent + key + " = " + $0 + terminator] } ?? [])
            } else if let value {
                var at = body.lowerBound, indent = ""
                for index in body {
                    guard case .option = document.kinds[index] else { continue }
                    at = extent(of: index, in: body).upperBound
                    indent = String(lines[index].prefix { $0 == " " || $0 == "\t" })
                }
                if !Self.terminated(lines[at - 1]) { lines[at - 1] += document.newline }
                lines.insert(indent + key + " = " + value + document.newline, at: at)
            } else { return }
            var expected = settings()
            expected[name]?[key] = value
            try apply(lines, expecting: expected)
        }

        mutating func rename(section name: String, to newName: String) throws {
            guard Self.safe(newName), !newName.contains("["), !newName.contains("]"), document.section(newName) == nil else {
                throw PeerFailure("The AWS configuration change contains an invalid value.")
            }
            let section = try required(name)
            var lines = document.lines
            let line = lines[section.range.lowerBound]
            guard let open = line.firstIndex(of: "["), let close = line.firstIndex(of: "]"), open < close else {
                throw PeerFailure("The AWS configuration contains an invalid section.")
            }
            lines[section.range.lowerBound] = String(line[...open]) + newName + String(line[close...])
            var expected = settings()
            expected[newName] = expected.removeValue(forKey: name)
            try apply(lines, expecting: expected)
        }
    }

    private func descriptor(name: String, fields: [String: String], document: INI) throws -> AWSProfileDescriptor? {
        guard !Self.unsafeAuthentication.contains(where: { fields[$0] != nil }) else { return nil }
        let profile: AWSProfileDescriptor
        if let login = fields["login_session"] {
            guard !Self.sourceKeys.subtracting(["login_session"]).contains(where: { fields[$0] != nil }) else { return nil }
            let account = login.split(separator: ":", omittingEmptySubsequences: false).dropFirst(4).first.map(String.init) ?? ""
            profile = .init(name: name, kind: "login", region: fields["region"] ?? "", accountID: account, loginSession: login)
        } else if fields["sso_session"] != nil || fields["sso_start_url"] != nil {
            let sessionName = fields["sso_session"] ?? ""
            var auth = fields
            if !sessionName.isEmpty {
                guard AWSProfileDescriptor.validName(sessionName), let session = document.sections.first(where: { $0.name == "sso-session " + sessionName }),
                      !Self.unsafeAuthentication.contains(where: { session.fields[$0] != nil }) else { return nil }
                auth["sso_start_url"] = session.fields["sso_start_url"]; auth["sso_region"] = session.fields["sso_region"]
            }
            profile = .init(name: name, kind: "sso", region: fields["region"] ?? "", ssoStartURL: auth["sso_start_url"] ?? "", ssoRegion: auth["sso_region"] ?? "", accountID: fields["sso_account_id"] ?? "", roleName: fields["sso_role_name"] ?? "", ssoSessionName: sessionName)
        } else { return nil }
        do { try profile.validate(); return profile } catch { return nil }
    }

    private func installationURL(_ name: String) -> URL { root.appendingPathComponent("installations/" + AWSProfileDescriptor.hash(Data(name.utf8)) + ".json") }
    private static func quoteArgument(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

    private struct INI {
        struct Section {
            var name: String
            var range: Range<Int>
            var lines: [String]
            var fields: [String: String]
            var raw: String { lines.joined() }
            var profileName: String? { name == "default" ? "default" : (name.hasPrefix("profile ") ? String(name.dropFirst(8)) : nil) }
        }
        enum Kind: Equatable { case blank, header, option(String), continuation }
        var lines: [String]
        // What each line is, as AWS CLI's parser reads it.
        var kinds: [Kind]
        var sections: [Section]
        var newline: String
        init(data: Data) throws {
            guard data.count <= AWSProfileConfiguration.maximumBytes, let text = String(data: data, encoding: .utf8), !text.contains("\0") else { throw PeerFailure("The AWS configuration is too large or is not valid text.") }
            newline = text.contains("\r\n") ? "\r\n" : "\n"
            // String's Character splitting treats CRLF as one grapheme; split
            // scalar line delimiters so Windows-edited AWS configs work too.
            let parts = text.components(separatedBy: "\n")
            lines = parts.enumerated().map { index, value in value + (index < parts.count - 1 ? "\n" : "") }
            if lines.last == "" { lines.removeLast() }
            guard lines.count <= 20000 else { throw PeerFailure("The AWS configuration has too many lines.") }
            sections = []
            kinds = []
            // AWS CLI reads this file with Python's configparser. A line
            // indented deeper than the setting before it continues that
            // setting's value (the children of an "s3 =" block); a line that
            // is not is a setting of its own, however far it is indented.
            var starts: [(String, Int)] = []
            var hasOption = false, level = 0
            for (i, raw) in lines.enumerated() {
                let text = Self.content(raw)
                let line = text.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { kinds.append(.blank); continue }
                let indent = text.prefix { $0 == " " || $0 == "\t" }.count
                if !starts.isEmpty && hasOption && indent > level { kinds.append(.continuation); continue }
                level = indent
                if line.hasPrefix("[") {
                    guard let close = line.firstIndex(of: "]"), close > line.index(after: line.startIndex) else { throw PeerFailure("The AWS configuration contains an invalid section.") }
                    let trailing = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
                    guard trailing.isEmpty || trailing.hasPrefix("#") || trailing.hasPrefix(";") else { throw PeerFailure("The AWS configuration contains an invalid section.") }
                    let name = String(line[line.index(after: line.startIndex)..<close])
                    guard !starts.contains(where: { $0.0 == name }), starts.count < 512 else { throw PeerFailure("The AWS configuration contains repeated or too many sections.") }
                    starts.append((name, i)); kinds.append(.header); hasOption = false
                } else if starts.isEmpty { throw PeerFailure("The AWS configuration contains settings outside a section.") }
                else if let (key, _) = Self.keyValue(raw) { kinds.append(.option(key)); hasOption = true }
                else if hasOption { kinds.append(.continuation) }
                else { throw PeerFailure("The AWS configuration contains an invalid setting.") }
            }
            for (index, item) in starts.enumerated() {
                let end = index + 1 < starts.count ? starts[index + 1].1 : lines.count
                var fields: [String: String] = [:]
                var previous: String?
                for i in (item.1 + 1)..<end {
                    switch kinds[i] {
                    case .blank, .header: continue
                    case .option(let key):
                        let value = Self.keyValue(lines[i])?.1 ?? ""
                        if fields[key] != nil && (AWSProfileConfiguration.sourceKeys.contains(key) || AWSProfileConfiguration.unsafeAuthentication.contains(key) || key == "region") { throw PeerFailure("The AWS configuration repeats an authentication setting.") }
                        fields[key] = value; previous = key
                    case .continuation:
                        if let previous { fields[previous, default: ""] += "\n" + Self.content(lines[i]).trimmingCharacters(in: .whitespaces) }
                    }
                }
                sections.append(Section(name: item.0, range: item.1..<end, lines: Array(lines[item.1..<end]), fields: fields))
            }
        }
        static func content(_ line: String) -> String { line.trimmingCharacters(in: .newlines) }
        static func keyValue(_ raw: String) -> (String, String)? {
            let line = content(raw).trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), !line.hasPrefix(";"), let split = line.firstIndex(where: { $0 == "=" || $0 == ":" }) else { return nil }
            let key = line[..<split].trimmingCharacters(in: .whitespaces).lowercased()
            guard !key.isEmpty, key.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_.-").contains($0) }) else { return nil }
            return (key, line[line.index(after: split)...].trimmingCharacters(in: .whitespaces))
        }
        // AWS CLI reads [default] and [profile default] as the same profile,
        // and the section written later replaces the earlier one.
        func profile(_ name: String) -> Section? { sections.last { $0.profileName == name } }
        func section(_ name: String) -> Section? { sections.first { $0.name == name } }
        func replacing(_ section: Section?, with value: String, removingAppendedSeparator: String? = nil) -> Data {
            if let section {
                var before = lines[..<section.range.lowerBound].joined()
                let after = lines[section.range.upperBound...].joined()
                if value.isEmpty, after.isEmpty, let separator = removingAppendedSeparator,
                   ["\n", "\r\n"].contains(separator), before.utf8.suffix(separator.utf8.count).elementsEqual(separator.utf8) {
                    before = String(decoding: before.utf8.dropLast(separator.utf8.count), as: UTF8.self)
                }
                let separator = !value.isEmpty && !after.isEmpty && value.utf8.last != 10 ? newline : ""
                return Data((before + value + separator + after).utf8)
            }
            let text = lines.joined(); return Data((text + (text.isEmpty || text.utf8.last == 10 ? "" : newline) + value).utf8)
        }
    }

    // Where the configuration really is. Like AWS CLI, which opens the path
    // and so follows a link, a linked ~/.aws/config (as dotfile managers
    // make) means the file it leads to. The link itself is never replaced.
    private struct ConfigLocation {
        var url: URL
        var linked = false
        var dangling = false
    }
    private func location() -> ConfigLocation {
        var st = stat()
        guard lstat(configURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK else { return ConfigLocation(url: configURL) }
        guard let resolved = realpath(configURL.path, nil) else { return ConfigLocation(url: configURL, linked: true, dangling: true) }
        defer { free(resolved) }
        return ConfigLocation(url: URL(fileURLWithPath: String(cString: resolved)), linked: true)
    }
    // A linked target is opened by its resolved path, never through a link,
    // and what was opened is then checked: a regular file of this user that
    // no one else can write and that has no other name. The folder it is in
    // matters only for writing. A link to nothing is no configuration.
    private func readConfig(missing: Bool) throws -> Data? {
        let place = location()
        guard place.linked else { return try read(configURL, missing: missing) }
        try directory(configURL.deletingLastPathComponent(), create: false)
        guard !place.dangling else {
            if missing { return nil }
            throw PeerFailure("The AWS configuration file is a link to a file that does not exist.")
        }
        return try read(place.url, missing: missing, checkingFolder: false)
    }
    // Replaces the configuration atomically, beside the file a link leads to.
    var failsWritesForTesting = false
    private func writeConfig(_ data: Data, created: Bool) throws {
        let place = location()
        guard !place.dangling, !failsWritesForTesting else { throw PeerFailure("The AWS configuration could not be saved.") }
        try atomicWrite(data, to: place.url, mode: created ? 0o600 : fileMode(place.url))
    }

    private func directory(_ url: URL, create: Bool, privateMode: Bool = false) throws {
        if create && !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid(), st.st_mode & 0o022 == 0,
              !privateMode || st.st_mode & 0o077 == 0 else { throw PeerFailure("The AWS configuration directory must be owned by you and cannot be a symbolic link or writable by other users.") }
    }
    private func directoryFD(_ url: URL, create: Bool = false, privateMode: Bool = false) throws -> Int32 {
        try directory(url, create: create, privateMode: privateMode)
        let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw PeerFailure("The AWS configuration directory could not be opened safely.") }; return fd
    }
    private func read(_ url: URL, missing: Bool, maximumBytes: Int = AWSProfileConfiguration.maximumBytes, checkingFolder: Bool = true) throws -> Data? {
        let fd: Int32
        if checkingFolder {
            if missing && !FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) { return nil }
            let dir = try directoryFD(url.deletingLastPathComponent()); defer { Darwin.close(dir) }
            fd = openat(dir, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        } else {
            fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        if fd < 0 && errno == ENOENT && missing { return nil }
        guard fd >= 0 else { throw PeerFailure("The AWS configuration could not be read safely.") }
        defer { Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), st.st_nlink == 1, st.st_mode & 0o022 == 0, st.st_size <= maximumBytes else { throw PeerFailure("The AWS configuration is not a supported regular file.") }
        var result = Data(); var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw PeerFailure("The AWS configuration could not be read.") }
            if count == 0 { break }; result.append(contentsOf: buffer.prefix(count))
            guard result.count <= maximumBytes else { throw PeerFailure("The AWS configuration is too large.") }
        }
        return result
    }
    private func atomicWrite(_ data: Data, to url: URL, mode: mode_t) throws {
        guard data.count <= Self.maximumBytes else { throw PeerFailure("The AWS configuration is too large.") }
        let dir = try directoryFD(url.deletingLastPathComponent()); defer { Darwin.close(dir) }
        // Check the existing destination before replacing its directory entry.
        var st = stat()
        if fstatat(dir, url.lastPathComponent, &st, AT_SYMLINK_NOFOLLOW) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), st.st_nlink == 1 else { throw PeerFailure("The AWS configuration cannot safely replace a link or another owner’s file.") }
        } else if errno != ENOENT { throw PeerFailure("The AWS configuration destination is unavailable.") }
        let temporary = ".terminaldb-" + UUID().uuidString
        let fd = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { throw PeerFailure("The AWS configuration could not be saved.") }
        var installed = false
        defer { Darwin.close(fd); if !installed { unlinkat(dir, temporary, 0) } }
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw PeerFailure("The AWS configuration could not be saved.") }; offset += count
            }
        }
        guard fsync(fd) == 0, renameat(dir, temporary, dir, url.lastPathComponent) == 0 else { throw PeerFailure("The AWS configuration could not be installed atomically.") }
        installed = true; _ = fsync(dir)
    }
    private func fileMode(_ url: URL) -> mode_t {
        var st = stat()
        return lstat(url.path, &st) == 0 ? st.st_mode & 0o777 : 0o600
    }
    private func locked<T>(_ action: () throws -> T) throws -> T {
        let parent = configURL.deletingLastPathComponent()
        let dir = try directoryFD(parent, create: true); defer { Darwin.close(dir) }
        let fd = openat(dir, ".terminaldb-aws-config.lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw PeerFailure("The AWS profile configuration is locked or unsafe.") }; defer { Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), st.st_nlink == 1,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw PeerFailure("The AWS profile configuration is busy. Try again.") }
        defer { flock(fd, LOCK_UN) }
        return try action()
    }
}
