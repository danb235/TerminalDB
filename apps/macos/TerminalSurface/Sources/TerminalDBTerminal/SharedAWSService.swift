import Foundation
import Darwin
import CryptoKit

// AWS CLI output is private protocol data. It is never forwarded to terminal
// renderers, UI errors, telemetry, command history or log streams.
private final class SharedAWSCommand {
    private let queue: DispatchQueue
    private let task = Process()
    private var reader: DispatchSourceRead?
    private var errorReader: DispatchSourceRead?
    private var deadline: DispatchSourceTimer?
    private var output = Data()
    private var errorOutput = Data()
    private var descriptor: Int32 = -1
    private var errorDescriptor: Int32 = -1
    private var completed = false
    private var callback: ((Result<Data, Error>) -> Void)?
    private var pipe: Pipe?
    private var errorPipe: Pipe?
    private let maximumOutput = 65_536
    private let maximumErrorOutput = 16_384

    init(queue: DispatchQueue) { self.queue = queue }

    func start(executable: URL, arguments: [String], environment: [String: String],
               timeout: Double, capture: Bool,
               completion: @escaping (Result<Data, Error>) -> Void) throws {
        callback = completion
        task.executableURL = executable; task.arguments = arguments
        task.environment = environment
        task.standardInput = FileHandle.nullDevice
        let errors = Pipe(); errorPipe = errors
        errorDescriptor = errors.fileHandleForReading.fileDescriptor
        guard fcntl(errorDescriptor, F_SETFL, fcntl(errorDescriptor, F_GETFL) | O_NONBLOCK) == 0 else {
            callback = nil; finish(.failure(SharedAWSCommandFailure(state: .checkFailed)))
            throw SharedAWSCommandFailure(state: .checkFailed)
        }
        task.standardError = errors
        let errorSource = DispatchSource.makeReadSource(fileDescriptor: errorDescriptor, queue: queue)
        errorSource.setEventHandler { [weak self] in self?.drainErrors() }
        errorReader = errorSource; errorSource.resume()
        if capture {
            let channel = Pipe(); pipe = channel
            descriptor = channel.fileHandleForReading.fileDescriptor
            guard fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK) == 0 else {
                callback = nil; finish(.failure(SharedAWSCommandFailure(state: .checkFailed)))
                throw SharedAWSCommandFailure(state: .checkFailed)
            }
            task.standardOutput = channel
            let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
            source.setEventHandler { [weak self] in self?.drain() }
            reader = source; source.resume()
        } else { task.standardOutput = FileHandle.nullDevice }
        task.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                self.drain(); self.drainErrors()
                guard !self.completed else { return }
                if self.task.terminationStatus == 0 { self.finish(.success(self.output)) }
                else { self.finish(.failure(SharedAWSCommandFailure.classify(self.errorOutput))) }
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { [weak self] in
            self?.finish(.failure(SharedAWSCommandFailure(state: .networkUnavailable)))
        }
        deadline = timer; timer.resume()
        do { try task.run() }
        catch { callback = nil; finish(.failure(SharedAWSCommandFailure(state: .checkFailed))); throw SharedAWSCommandFailure(state: .checkFailed) }
    }

    private func drain() {
        guard descriptor >= 0, !completed else { return }
        var bytes = [UInt8](repeating: 0, count: 4096)
        defer { bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        for _ in 0..<32 {
            let count = Darwin.read(descriptor, &bytes, bytes.count)
            guard count > 0 else { break }
            guard output.count + count <= maximumOutput else {
                finish(.failure(SharedAWSCommandFailure(state: .checkFailed))); return
            }
            output.append(contentsOf: bytes.prefix(count))
        }
    }

    private func drainErrors() {
        guard errorDescriptor >= 0, !completed else { return }
        var bytes = [UInt8](repeating: 0, count: 4096)
        defer { bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        for _ in 0..<32 {
            let count = Darwin.read(errorDescriptor, &bytes, bytes.count)
            guard count > 0 else { break }
            guard errorOutput.count + count <= maximumErrorOutput else {
                finish(.failure(SharedAWSCommandFailure(state: .checkFailed))); return
            }
            errorOutput.append(contentsOf: bytes.prefix(count))
        }
    }

    private func finish(_ result: Result<Data, Error>) {
        guard !completed else { return }; completed = true
        deadline?.cancel(); deadline = nil
        reader?.cancel(); reader = nil; descriptor = -1
        errorReader?.cancel(); errorReader = nil; errorDescriptor = -1
        try? pipe?.fileHandleForReading.close(); try? pipe?.fileHandleForWriting.close(); pipe = nil
        try? errorPipe?.fileHandleForReading.close(); try? errorPipe?.fileHandleForWriting.close(); errorPipe = nil
        if task.isRunning {
            task.terminate()
            let process = task
            queue.asyncAfter(deadline: .now() + 2) {
                if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            }
        }
        output.resetBytes(in: 0..<output.count); output.removeAll()
        errorOutput.resetBytes(in: 0..<errorOutput.count); errorOutput.removeAll()
        let completion = callback; callback = nil; completion?(result)
    }
    func cancel() { finish(.failure(SharedAWSCommandFailure(state: .checkFailed))) }
}

private enum SharedAWSCLI {
    static func executable(root: URL) throws -> URL {
        let files = FileManager.default
        if SharedAccountCodeIdentity.fixture {
            guard let candidate = ProcessInfo.processInfo.environment["TERMINALDB_AWS_QA_EXECUTABLE"] else {
                throw PeerFailure("The disposable AWS fixture is not configured.")
            }
            let url = URL(fileURLWithPath: candidate).resolvingSymlinksInPath()
            guard url.path.hasPrefix(root.resolvingSymlinksInPath().path + "/"), files.isExecutableFile(atPath: url.path) else {
                throw PeerFailure("Real AWS sign-ins cannot be used in a disposable test.")
            }
            return url
        }
        for candidate in ["/opt/homebrew/bin/aws", "/usr/local/bin/aws", "/usr/local/aws-cli/aws", "/usr/local/aws-cli/v2/current/bin/aws"] {
            let url = URL(fileURLWithPath: candidate).resolvingSymlinksInPath()
            guard files.isExecutableFile(atPath: url.path),
                  ["/opt/homebrew/Cellar/awscli/", "/usr/local/Cellar/awscli/", "/usr/local/aws-cli/"].contains(where: { url.path.hasPrefix($0) }) else { continue }
            var parent = url
            var safe = true
            while parent.path != "/" {
                var value = stat()
                if lstat(parent.path, &value) != 0 || (value.st_uid != 0 && value.st_uid != getuid()) || (value.st_mode & 0o002 != 0 || (value.st_mode & 0o020 != 0 && value.st_gid != getgrnam("admin")?.pointee.gr_gid)) {
                    safe = false; break
                }
                parent.deleteLastPathComponent()
            }
            if safe { return url }
        }
        throw PeerFailure("Install AWS CLI v2 from AWS or Homebrew on this Mac to sign in.")
    }

    static func environment(root: URL, config: URL, credentials: AWSRoleCredentials? = nil, region: String? = nil) throws -> [String: String] {
        let emptyCredentials = root.appendingPathComponent("aws-empty-credentials")
        if !FileManager.default.fileExists(atPath: emptyCredentials.path) {
            try Data().write(to: emptyCredentials, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: emptyCredentials.path)
        }
        var env = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                   "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                   "TMPDIR": NSTemporaryDirectory(), "TERM": "dumb", "NO_COLOR": "1",
                   "AWS_CONFIG_FILE": config.path,
                   "AWS_SHARED_CREDENTIALS_FILE": emptyCredentials.path,
                   "AWS_EC2_METADATA_DISABLED": "true", "AWS_CLI_AUTO_PROMPT": "off", "AWS_PAGER": ""]
        if SharedAccountCodeIdentity.fixture { env["HOME"] = root.path; env["TERMINALDB_PEER_QA"] = "1"; env["TERMINALDB_PEER_EPHEMERAL_IDENTITY"] = "1" }
        if let region, !region.isEmpty { env["AWS_DEFAULT_REGION"] = region }
        if let credentials {
            env["AWS_ACCESS_KEY_ID"] = credentials.accessKeyId
            env["AWS_SECRET_ACCESS_KEY"] = credentials.secretAccessKey
            env["AWS_SESSION_TOKEN"] = credentials.sessionToken
        }
        return env
    }
}

private enum SharedAWSPrincipal {
    static func verify(_ response: [String: Any], profile: AWSProfileDescriptor) throws -> String {
        guard let account = response["Account"] as? String, account.count == 12, account.allSatisfy(\.isNumber),
              let arn = response["Arn"] as? String, arn.utf8.count <= 2048,
              !arn.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              profile.accountID.isEmpty || account == profile.accountID else {
            throw PeerFailure("AWS returned credentials for a different account. Sign in again for the selected profile.")
        }
        let parts = arn.split(separator: ":", maxSplits: 5, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 6, parts[0] == "arn", parts[4] == account else {
            throw PeerFailure("AWS returned an invalid account identity.")
        }
        if profile.kind == "sso" {
            let resource = parts[5].split(separator: "/").map(String.init)
            guard parts[2] == "sts", resource.count == 3, resource[0] == "assumed-role" else {
                throw PeerFailure("AWS returned a different role. Sign in again for the selected profile.")
            }
            let prefix = "AWSReservedSSO_" + profile.roleName + "_"
            let role = resource[1]
            let suffix = role.hasPrefix(prefix) ? String(role.dropFirst(prefix.count)) : ""
            guard suffix.count == 16 && suffix.allSatisfy(\.isHexDigit) else {
                throw PeerFailure("AWS returned a different role. Sign in again for the selected profile.")
            }
        } else {
            guard canonical(arn) == canonical(profile.loginSession) else {
                throw PeerFailure("AWS returned a different signed-in identity. Sign in again for the selected profile.")
            }
        }
        return arn
    }
    private static func canonical(_ arn: String) -> String {
        var parts = arn.split(separator: ":", maxSplits: 5, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 6 else { return "" }
        let resource = parts[5].split(separator: "/").map(String.init)
        if parts[2] == "sts", resource.count == 3, resource[0] == "assumed-role" {
            parts[2] = "iam"; parts[5] = "role/" + resource[1]
        } else if parts[2] == "iam", resource.count >= 2, resource[0] == "role" {
            parts[5] = "role/" + resource[resource.count - 1]
        }
        return parts.joined(separator: ":")
    }
}

private struct SharedAWSLocalSource: Codable {
    var descriptor: AWSProfileDescriptor
    var lastAttempt: Double = 0
    var lastExpiry: Double = 0
    var failed: Bool = false
}
// What this Mac knows about one IAM Identity Center sign-in session. AWS
// never exposes a session's end time to clients, so the duration is either
// the AWS default, a value the user entered, or an upper bound learned from
// an observed end. `fresh` means a new session is known to have started at
// `signedInAt` (rather than an existing one being reused).
struct SharedAWSSessionRecord: Codable, Equatable {
    static let defaultDuration: Double = 28_800
    // AWS documents 12 hours as the sign-in session length of an IAM user or
    // role signed in with `aws login`, unless an administrator changed it.
    static let consoleDefaultDuration: Double = 43_200
    static let minimumDuration: Double = 900
    static let maximumDuration: Double = 7_776_000
    static let sources: Set<String> = ["default", "learned", "custom"]

    var signedInAt: Double?
    var fresh = false
    var endedAt: Double?
    var duration = SharedAWSSessionRecord.defaultDuration
    var durationSource = "default"
    // The length of a timed session that ended at under half the estimate.
    // One such end is treated as a one-off and only remembered here.
    var earlyEnd: Double?

    init() {}
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        signedInAt = try fields.decodeIfPresent(Double.self, forKey: .signedInAt)
        fresh = try fields.decodeIfPresent(Bool.self, forKey: .fresh) ?? false
        endedAt = try fields.decodeIfPresent(Double.self, forKey: .endedAt)
        duration = try fields.decodeIfPresent(Double.self, forKey: .duration) ?? Self.defaultDuration
        durationSource = try fields.decodeIfPresent(String.self, forKey: .durationSource) ?? "default"
        earlyEnd = try? fields.decodeIfPresent(Double.self, forKey: .earlyEnd)
    }

    var valid: Bool {
        (signedInAt.map { $0.isFinite && $0 >= 0 } ?? true) && (endedAt.map { $0.isFinite && $0 >= 0 } ?? true) &&
            duration.isFinite && duration >= Self.minimumDuration && duration <= Self.maximumDuration &&
            Self.sources.contains(durationSource)
    }
    // A confirmed end after the last known start means the session is over.
    var ended: Bool { endedAt.map { $0 > (signedInAt ?? 0) } ?? false }

    // What an AWS refusal teaches about the session length, given how long
    // the session this Mac timed had lasted. An observed end is an upper
    // bound, so learning only ever shortens, in whole 15 minute steps.
    //  - Under AWS's 15 minute minimum, the end was a revocation or a
    //    failure, not a session length. Nothing is learned.
    //  - From half the estimate up to the estimate, the estimate becomes
    //    the observed length.
    //  - Under half the estimate, one end is treated as a one-off and only
    //    remembered. If the next timed session also ends under half, the
    //    estimate becomes the longer of the two observed lengths.
    // A length the user chose is never replaced.
    mutating func learn(observed: Double) {
        guard durationSource != "custom", observed.isFinite, observed >= Self.minimumDuration else { return }
        guard observed < duration - 60 else { earlyEnd = nil; return }
        func whole(_ length: Double) -> Double { max(Self.minimumDuration, floor(length / Self.minimumDuration) * Self.minimumDuration) }
        if observed >= duration / 2 {
            duration = whole(observed); durationSource = "learned"; earlyEnd = nil
        } else if let previous = earlyEnd {
            duration = whole(max(previous, observed)); durationSource = "learned"; earlyEnd = nil
        } else {
            earlyEnd = observed
        }
    }
}

// Everything a browser sign-in needs after asynchronous restart steps.
private struct SharedAWSSignInContext {
    // The profile's id, or the session key when signing in to an sso-session
    // directly, or a placeholder id for a console-login profile being added.
    let id: String
    let profile: AWSProfileDescriptor?
    let session: AWSSSOSessionReference?
    // A configured profile of the session, used to refresh its token before
    // a restart ends it.
    let refreshProfile: AWSProfileDescriptor?
    // Whether completing this sign-in may start sharing `profile`.
    let enroll: Bool
    let arguments: [String]
    let pendingLogin: SharedAWSPendingLogin?
    let key: String
    let attempt: String
    let sessionKey: String?
    let renewalGeneration: UInt64
    let executable: URL
    let environment: [String: String]
    let endedBefore: Bool
    let missingBefore: Bool
    // The SSO token cache before the sign-in: when it was written, and
    // whether it was this sign-in's own usable session. A cache left by an
    // edited sign-in, or an expired one, is not.
    var cacheWrittenBefore: Double? = nil
    var usableBefore = false
}

private struct SharedAWSPendingLogin {
    let file: URL
    let name: String
    let region: String
}

// One sign-in as the catalog reports it, with the local profiles it covers.
private struct SharedAWSSignIn {
    let id: String
    let kind: String
    let state: String
    let profiles: [AWSProfileDescriptor]
    let entry: [String: Any]
}

private struct SharedAWSLocalDocument: Codable {
    var sources: [String: SharedAWSLocalSource] = [:]
    // Optional so documents written before session tracking still decode.
    var sessions: [String: SharedAWSSessionRecord]? = nil
}

// A separate service intentionally keeps AWS's rotating login material on the
// Mac that owns it. Paired Macs receive only expiring account/role credentials.
final class SharedAWSService {
    private let queue = DispatchQueue(label: "com.terminaldb.aws")
    private let root: URL
    private let configuration: AWSProfileConfiguration
    private let store: SharedAWSStore
    private var refreshTimer: DispatchSourceTimer?
    private var document = SharedAWSLocalDocument()
    private var loaded = false
    private var jobs: [String: SharedAWSCommand] = [:]
    private var renewing: Set<String> = []
    private var signInProfile: String?
    private var signInAttempt: String?
    private var signInSessionKey: String?
    private var signInRenewalGeneration: UInt64 = 0
    // A sentence about the last sign-in attempt. `phaseSubject` is the
    // sign-in a success message is about: the message goes when that
    // sign-in is no longer signed in.
    // `phaseNeedsAttention` says whether the sentence reports a failure or
    // something the person must act on, so no window has to guess from its
    // words. Progress and success do not. Both are set together, by `say`.
    private var phase = "" { didSet { phaseSubject = nil; phaseNeedsAttention = false } }
    private var phaseNeedsAttention = false
    private func say(_ text: String, attention: Bool) { phase = text; phaseNeedsAttention = attention && !text.isEmpty }
    private var phaseSubject: String?
    private var localEndWatched: Double?
    private var sourceStatus: [String: String] = [:]
    private var sourceChecks: [String: SharedAWSAccessCheck] = [:]
    private let statusCache = SharedAWSStatusCache()
    private let statusWatchQueue = DispatchQueue(label: "com.terminaldb.aws-status-watch")
    private var statusWatchTimer: DispatchSourceTimer?
    private var watchedMetadata: [String: String]?
    private var statusRefreshScheduled = false
    private var lastStatusRefresh: Double = 0
    // Fences OIDC reachability probes so a cancelled check cannot report.
    private var pendingProbes: [String: UUID] = [:]
    // SSO token cache files of known sessions. Owned by statusWatchQueue so
    // an external `aws sso login` is noticed without polling AWS.
    private var watchedCacheFiles: [URL] = []
    private var pendingLogin: SharedAWSPendingLogin?
    // Automatic, non-publishing access checks waiting for a CLI job slot.
    private var accessCheckQueue: [(id: String, force: Bool)] = []
    private var accessChecksRunning = 0
    private var accessCheckRetryScheduled = false
    // Last reported state per sign-in, to notice a sign-in made elsewhere.
    private var signInStates: [String: String] = [:]
    private var directoryRequests: [UUID: SharedAWSDirectoryRequest] = [:]
    private var tokenRefreshes: Set<UUID> = []
    // Automatic checks now running, by profile. A sign-in the user starts
    // may cancel one to take its place.
    private var automaticChecks: [String: UUID] = [:]
    private static let maximumAutomaticChecks = 2
    private static let maximumJobs = 4
    static let accessRecheckInterval: Double = 3600
    private static let maximumLocalSources = 16
    private static let maximumSessionRecords = 256
    static let restartPhase = "Ending the current AWS session so the new sign-in starts a full session…"
    var changed: (() -> Void)?

    init(root: URL = PeerPaths.root) {
        self.root = root
        let config = SharedAccountCodeIdentity.fixture
            ? root.appendingPathComponent("aws-fixture/config")
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aws/config")
        configuration = AWSProfileConfiguration(configURL: config, root: root.appendingPathComponent("aws-profiles"))
        store = SharedAWSStore(root: root)
    }
    func start() {
        queue.async {
            guard self.refreshTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 2, repeating: 60)
            timer.setEventHandler { [weak self] in self?.refreshEligible(); self?.checkSignedInProfiles(); self?.scheduleStatusRefresh() }
            self.refreshTimer = timer; timer.resume()
        }
        statusWatchQueue.async {
            guard self.statusWatchTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.statusWatchQueue)
            timer.schedule(deadline: .now(), repeating: 5)
            timer.setEventHandler { [weak self] in self?.watchStatusMetadata() }
            self.statusWatchTimer = timer; timer.resume()
        }
    }
    deinit { refreshTimer?.cancel(); statusWatchTimer?.cancel() }

    func status() -> [String: Any] { statusCache.envelope() }

    func handle(_ operation: String, payload: [String: Any], audit: Data? = nil, authenticate: Bool = false,
                queuedAuthorization: (() -> Bool)? = nil,
                completion: @escaping ([String: Any]) -> Void) {
        if operation == "aws.status" { completion(status()); return }
        queue.async {
            let reply: ([String: Any]) -> Void = { value in DispatchQueue.main.async { completion(value) } }
            do {
                if authenticate && operation != "aws.catalog" {
                    let authorized: Bool
                    if operation == "aws.credentials" {
                        authorized = audit.map { SharedAccountCodeIdentity.allowsCredentialLauncher(audit: $0) } ?? false
                    } else {
                        authorized = audit.map { SharedAccountCodeIdentity.allowsLocalManagement(audit: $0) } ?? false
                    }
                    guard authorized else { throw PeerFailure("Use the installed TerminalDB app to manage AWS access.") }
                }
                guard queuedAuthorization?() != false else {
                    reply(["error": "This view no longer controls the session. Choose Take Control.", "code": "control-required"])
                    return
                }
                try self.load()
                // What the last sign-in attempt said is not about the next action.
                if self.signInProfile == nil && ["aws.source.enable", "aws.share", "aws.use", "aws.remove", "aws.refresh", "aws.check", "aws.session.configure",
                                                 "aws.signIn.save", "aws.signIn.delete", "aws.profile.add", "aws.profile.update", "aws.profile.delete",
                                                 "aws.sso.directory"].contains(operation) && payload["manual"] as? Bool != false {
                    self.say("", attention: false)
                }
                switch operation {
                case "aws.catalog": reply(try self.snapshotCatalog())
                case "aws.check":
                    let profile = try self.profile(payload)
                    let receiving = try self.configuration.installations().contains(where: { $0.descriptor.id == profile.id })
                    let configured = try self.configuration.discover().contains(where: { $0 == profile })
                    guard self.document.sources[profile.id] == nil,
                          receiving || configured else {
                        throw PeerFailure("Check a local AWS profile, or use the shared profile's access controls.")
                    }
                    let manual = payload["manual"] as? Bool == true
                    let accepted = self.checkLocal(profile, manual: manual, receiving: receiving)
                    if manual && !accepted { throw PeerFailure("AWS is checking other profiles. Try again in a moment.") }
                    reply(["accepted": accepted])
                case "aws.sync.digest": reply(["digest": try self.store.digest()])
                case "aws.sync.export": reply(["bundle": try self.store.exportBundle()])
                case "aws.sync.import":
                    guard let bundle = payload["bundle"] as? [String: Any] else { throw PeerFailure("The AWS credential transfer is incomplete.") }
                    try self.store.importBundle(bundle); self.notify(); reply(["accepted": true])
                case "aws.source.enable":
                    guard let id = payload["profileId"] as? String, Self.validID(id),
                          let profile = try self.configuration.discover().first(where: { $0.id == id }) else {
                        throw PeerFailure("Choose an AWS SSO or browser-login profile configured on this Mac, or use Sign In first.")
                    }
                    guard !self.isSigningIn(profile) else { throw PeerFailure("Complete or cancel this AWS session sign-in before sharing its current access.") }
                    guard self.document.sources[id] != nil || self.document.sources.count < Self.maximumLocalSources else {
                        throw PeerFailure("Share up to 16 AWS profiles from this Mac. Stop sharing one before adding another.")
                    }
                    // Native source profiles keep their existing AWS commands
                    // and configuration. Only selected temporary credentials
                    // are published; no credential_process mapping is needed.
                    _ = try self.configuration.prepareBackingConfig(profile)
                    let changed = try self.saveSource(profile)
                    if changed { self.cancelRefresh(id) }
                    self.refresh(id, manual: true)
                    self.notify(); reply(try self.snapshotCatalog())
                case "aws.share", "aws.use":
                    let profile = try self.profile(payload)
                    let target = payload["targetName"] as? String ?? profile.name
                    let stopSource = operation == "aws.use" && payload["stopSource"] as? Bool == true
                    if stopSource {
                        guard payload["replaceSource"] as? Bool == true, self.document.sources[profile.id] != nil,
                              !self.isSigningIn(profile) else { throw PeerFailure("Confirm switching this local source to shared AWS access first.") }
                        guard try self.store.hasIncomingCredentials(forProfile: profile.id) else {
                            throw PeerFailure("Shared access is unavailable. Reconnect a providing Mac before switching this profile.")
                        }
                    }
                    if operation == "aws.share" {
                        guard !self.isSigningIn(profile) else { throw PeerFailure("Complete or cancel this AWS session sign-in before sharing its current access.") }
                        guard try self.localProfiles().contains(where: { $0.id == profile.id }) else {
                            throw PeerFailure("Sign in on this Mac before sharing this AWS profile.")
                        }
                        guard self.document.sources[profile.id] != nil || self.document.sources.count < Self.maximumLocalSources else {
                            throw PeerFailure("Share up to 16 AWS profiles from this Mac. Stop sharing one before adding another.")
                        }
                    }
                    let previousInstallation = try self.configuration.installations().first { $0.targetName == target }
                    guard queuedAuthorization?() != false else {
                        reply(["error": "This view no longer controls the session. Choose Take Control.", "code": "control-required"]); return
                    }
                    let installation = try self.configuration.install(profile, targetName: target, launcherPath: TDBSharedAWS.launcherPath,
                                                                      allowReplacingSource: payload["replaceSource"] as? Bool == true)
                    if stopSource {
                        let previousSource = self.document.sources[profile.id]
                        do {
                            guard try self.store.hasIncomingCredentials(forProfile: profile.id) else { throw PeerFailure("The shared access changed before this profile could switch.") }
                            guard queuedAuthorization?() != false else {
                                if previousInstallation == nil { try self.configuration.restore(installation) }
                                reply(["error": "This view no longer controls the session. Choose Take Control.", "code": "control-required"]); return
                            }
                            self.document.sources.removeValue(forKey: profile.id)
                            try self.save()
                            try self.store.withdraw(profile.id)
                        } catch {
                            self.document.sources[profile.id] = previousSource
                            try? self.save()
                            if previousInstallation == nil { try? self.configuration.restore(installation) }
                            throw PeerFailure("The switch to shared access did not finish. Check this profile in AWS Access before trying again.")
                        }
                        self.sourceStatus.removeValue(forKey: profile.id)
                    }
                    if operation == "aws.use" {
                        self.cancelRefresh(profile.id)
                        self.sourceChecks.removeValue(forKey: profile.id)
                    }
                    if operation == "aws.share" {
                        do {
                            let changed = try self.saveSource(profile)
                            if changed { self.cancelRefresh(profile.id) }
                        }
                        catch {
                            if previousInstallation == nil { try? self.configuration.restore(installation) }
                            throw error
                        }
                        self.refresh(profile.id, manual: true)
                    }
                    self.notify(); reply(try self.snapshotCatalog())
                case "aws.signIn.start":
                    guard self.signInProfile == nil else { throw PeerFailure("Complete or cancel the AWS sign-in already open in your browser.") }
                    guard payload["restart"] == nil || Self.isBoolean(payload["restart"]) else {
                        throw PeerFailure("Choose whether this sign-in restarts the AWS session.")
                    }
                    guard payload["enroll"] == nil || Self.isBoolean(payload["enroll"]) else {
                        throw PeerFailure("Choose whether this sign-in shares the profile.")
                    }
                    let restart = payload["restart"] as? Bool == true
                    let context: SharedAWSSignInContext
                    if payload["ssoSession"] != nil {
                        // Signs in to the session itself. It may have no
                        // profiles yet, and no profile starts sharing.
                        guard payload["profileId"] == nil, payload["descriptor"] == nil, let name = payload["ssoSession"] as? String, AWSProfileDescriptor.validName(name),
                              let session = try self.configuration.ssoSessions().first(where: { $0.name == name }) else {
                            throw PeerFailure("This AWS sign-in is no longer in your AWS configuration.")
                        }
                        context = try self.prepareSignIn(session: session, restart: restart)
                    } else {
                        let profile = try self.profile(payload, allowingSignInDescriptor: true)
                        context = try self.prepareSignIn(profile: profile, enroll: payload["enroll"] as? Bool != false, restart: restart)
                    }
                    try self.beginSignIn(context, restart: restart)
                    reply(["accepted": true, "signInAttempt": context.attempt])
                case "aws.session.configure":
                    // The SSO session identifier is the catalog's ssoSessions id.
                    // "ssoSessionId" is accepted too because peer requests also
                    // use "sessionId" for the terminal session.
                    guard let id = (payload["ssoSessionId"] ?? payload["sessionId"]) as? String, Self.validID(id) else {
                        throw PeerFailure("Choose an AWS sign-in.")
                    }
                    // A console sign-in is identified by its profile id.
                    let console = try self.localProfiles().contains { $0.id == id && $0.kind == "login" }
                    guard try console || self.sessionGroups(try self.localProfiles())[id] != nil ||
                            self.configuration.ssoSessions().contains(where: { Self.sessionKey($0) == id }) else {
                        throw PeerFailure("This AWS sign-in is no longer configured on this Mac.")
                    }
                    let automatic = console ? SharedAWSSessionRecord.consoleDefaultDuration : SharedAWSSessionRecord.defaultDuration
                    var record = console ? self.loginRecord(id) : self.document.sessions?[id] ?? SharedAWSSessionRecord()
                    let value = payload["duration"]
                    record.earlyEnd = nil
                    if value == nil || value is NSNull {
                        record.duration = automatic; record.durationSource = "default"
                    } else {
                        guard !Self.isBoolean(value), let number = value as? NSNumber, number.doubleValue.isFinite else {
                            throw PeerFailure("Enter the AWS session length in seconds.")
                        }
                        let seconds = number.doubleValue
                        if seconds == 0 {
                            record.duration = automatic; record.durationSource = "default"
                        } else {
                            guard seconds >= SharedAWSSessionRecord.minimumDuration, seconds <= SharedAWSSessionRecord.maximumDuration else {
                                throw PeerFailure("Choose an AWS session length from 15 minutes to 90 days.")
                            }
                            record.duration = seconds; record.durationSource = "custom"
                        }
                    }
                    let previous = self.document.sessions
                    self.setSession(id, record)
                    do { try self.save() } catch { self.document.sessions = previous; throw error }
                    self.notify(); reply(try self.snapshotCatalog())
                case "aws.signIn.cancel":
                    if let id = payload["profileId"] as? String {
                        guard Self.validID(id) else { throw PeerFailure("Choose the AWS sign-in to cancel.") }
                        guard let current = self.signInProfile else { reply(["accepted": true]); return }
                        guard id == current else { throw PeerFailure("A different AWS sign-in is running. Manage it from its own window.") }
                    }
                    if let attempt = payload["signInAttempt"] as? String {
                        guard UUID(uuidString: attempt) != nil else { throw PeerFailure("Choose the AWS sign-in to cancel.") }
                        guard self.signInProfile != nil else { reply(["accepted": true]); return }
                        guard attempt == self.signInAttempt else { throw PeerFailure("This AWS sign-in has changed. Manage the current sign-in from its own window.") }
                    }
                    let kept = self.cachedAccessClause(profileID: self.signInProfile, sessionKey: self.signInSessionKey)
                    self.cancelSignIn()
                    self.say("AWS sign-in cancelled." + kept, attention: false); self.notify(); reply(["accepted": true])
                case "aws.refresh":
                    if let id = payload["profileId"] as? String {
                        guard let source = self.document.sources[id] else { throw PeerFailure("Sign in on this Mac to renew this AWS profile.") }
                        guard !self.isSigningIn(source.descriptor) else { throw PeerFailure("Complete or cancel this AWS sign-in before checking access.") }
                        if self.renewing.contains(id) { reply(["accepted": true]); return }
                        guard self.jobs.count < 4 else { throw PeerFailure("AWS is checking other profiles. Try again in a moment.") }
                        self.refresh(id, manual: true)
                    } else { self.refreshEligible(manual: true) }
                    reply(["accepted": true])
                case "aws.remove":
                    let profile = try self.profile(payload)
                    guard try self.removeAccess(profile) else {
                        self.notify()
                        throw PeerFailure("Sharing from this Mac has stopped. Some edited or unavailable profile names could not be restored safely; other names were restored where possible. Your configuration changes were kept.")
                    }
                    self.notify(); reply(try self.snapshotCatalog())
                case "aws.signIn.save":
                    try self.requireEditable()
                    guard let name = payload["name"] as? String, let startURL = payload["startURL"] as? String, let region = payload["region"] as? String else {
                        throw PeerFailure("Enter a name, start URL and AWS Region for this sign-in.")
                    }
                    let session = AWSSSOSessionReference(name: name.trimmingCharacters(in: .whitespacesAndNewlines), startURL: Self.normalizedStartURL(startURL),
                                                         region: region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                    guard AWSProfileDescriptor.validName(session.name) else { throw PeerFailure("Enter a name for this sign-in. It cannot contain square brackets.") }
                    guard AWSSSOSessionReference.validStartURL(session.startURL) else { throw PeerFailure("Enter your AWS access portal URL, starting with https://.") }
                    guard AWSSSOSessionReference.validRegion(session.region) else { throw PeerFailure("Enter the AWS Region of your IAM Identity Center, such as us-east-1.") }
                    guard let key = Self.sessionKey(session) else { throw PeerFailure("Enter a name, start URL and AWS Region for this sign-in.") }
                    if payload["id"] != nil {
                        guard let id = payload["id"] as? String, Self.validID(id) else { throw PeerFailure("Choose an AWS sign-in to edit.") }
                        try self.editSignIn(id, to: session, key: key)
                    } else { try self.configuration.createSSOSession(session) }
                    self.notify()
                    var result = try self.snapshotCatalog(); result["signInId"] = key; reply(result)
                case "aws.signIn.delete":
                    try self.requireEditable()
                    guard let id = payload["id"] as? String, Self.validID(id), payload["deleteProfiles"] == nil || Self.isBoolean(payload["deleteProfiles"]) else {
                        throw PeerFailure("Choose an AWS sign-in to remove.")
                    }
                    try self.deleteSignIn(id, deleteProfiles: payload["deleteProfiles"] as? Bool == true)
                    self.notify(); reply(try self.snapshotCatalog())
                case "aws.profile.add":
                    try self.requireEditable()
                    guard let id = payload["signInId"] as? String, Self.validID(id), let items = payload["profiles"] as? [[String: Any]], !items.isEmpty else {
                        throw PeerFailure("Choose at least one account and role to add.")
                    }
                    guard let session = try self.ssoSignIn(id) else { throw PeerFailure("Choose an AWS SSO sign-in to add profiles to.") }
                    let profiles = try items.map { item -> AWSNewSSOProfile in
                        guard let name = item["name"] as? String, let account = item["accountId"] as? String, let role = item["roleName"] as? String,
                              item["region"] == nil || item["region"] is String else { throw PeerFailure("Each new profile needs a name, an account and a role.") }
                        return AWSNewSSOProfile(name: name.trimmingCharacters(in: .whitespacesAndNewlines), accountID: account, roleName: role,
                                                region: (item["region"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                    }
                    guard try self.configuration.discover().count + profiles.count <= AWSProfileConfiguration.maximumProfiles else {
                        throw PeerFailure("This Mac supports up to 128 AWS profiles. Delete some before adding more.")
                    }
                    let added = try self.configuration.addSSOProfiles(profiles, session: session)
                    self.enqueueAccessChecks(added.map(\.id), force: true)
                    self.notify(); reply(try self.snapshotCatalog())
                case "aws.console.add":
                    try self.requireEditable()
                    guard let rawName = payload["name"] as? String, let rawRegion = payload["region"] as? String else { throw PeerFailure("Enter a profile name and an AWS Region.") }
                    let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines), region = rawRegion.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard AWSProfileDescriptor.validName(name) else { throw PeerFailure("Enter a profile name. It cannot contain square brackets.") }
                    guard AWSSSOSessionReference.validRegion(region) else { throw PeerFailure("Enter an AWS Region, such as us-east-1.") }
                    guard try !self.configuration.configuredProfiles().contains(where: { $0.name == name }),
                          try !self.configuration.installations().contains(where: { $0.targetName == name }) else {
                        throw PeerFailure("A profile named \(name) already exists. Choose another name.")
                    }
                    guard try self.configuration.discover().count < AWSProfileConfiguration.maximumProfiles else {
                        throw PeerFailure("This Mac supports up to 128 AWS profiles. Delete some before adding more.")
                    }
                    self.makeRoomForSignIn()
                    guard self.jobs.count < 4 else { throw PeerFailure("AWS is renewing other profiles. Try again in a moment.") }
                    self.signInRenewalGeneration &+= 1
                    let executable = try SharedAWSCLI.executable(root: self.root)
                    let file = try self.configuration.preparePendingLoginConfig(name: name, region: region)
                    let context: SharedAWSSignInContext
                    do {
                        let id = AWSProfileDescriptor.hash(Data(("console-add:" + name).utf8))
                        context = SharedAWSSignInContext(id: id, profile: nil, session: nil, refreshProfile: nil, enroll: false,
                                                         arguments: ["login", "--profile", name],
                                                         pendingLogin: SharedAWSPendingLogin(file: file, name: name, region: region),
                                                         key: "signin:" + id, attempt: UUID().uuidString, sessionKey: nil,
                                                         renewalGeneration: self.signInRenewalGeneration, executable: executable,
                                                         environment: try SharedAWSCLI.environment(root: self.root, config: file),
                                                         endedBefore: false, missingBefore: false)
                        try self.beginSignIn(context, restart: false)
                    } catch { self.configuration.removePendingLoginConfig(file); self.pendingLogin = nil; throw error }
                    reply(["accepted": true, "signInAttempt": context.attempt, "profileName": name])
                case "aws.profile.update":
                    try self.requireEditable()
                    guard let id = payload["profileId"] as? String, Self.validID(id), let name = payload["name"] as? String,
                          let changes = payload["changes"] as? [String: Any], Set(changes.keys).isSubset(of: ["name", "region", "accountId", "roleName"]),
                          changes.values.allSatisfy({ $0 is String }) else { throw PeerFailure("Choose an AWS profile and the settings to change.") }
                    try self.updateProfile(id: id, name: name, changes: changes.compactMapValues { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) })
                    self.notify(); reply(try self.snapshotCatalog())
                case "aws.profile.delete":
                    try self.requireEditable()
                    guard let id = payload["profileId"] as? String, Self.validID(id), let name = payload["name"] as? String else { throw PeerFailure("Choose an AWS profile to delete.") }
                    try self.deleteProfile(id: id, name: name)
                    self.notify(); reply(try self.snapshotCatalog())
                case "aws.sso.directory":
                    guard let id = payload["id"] as? String, Self.validID(id) else { throw PeerFailure("Choose an AWS SSO sign-in.") }
                    guard let session = try self.ssoSignIn(id) else { throw PeerFailure("This sign-in is no longer in your AWS configuration.") }
                    guard self.signInSessionKey != id else { reply(["error": "Finish signing in, then list your accounts again.", "code": "signInRequired"]); return }
                    guard self.directoryRequests.count + self.tokenRefreshes.count < 2 else { reply(["error": "AWS is already listing accounts. Try again in a moment.", "code": "failed"]); return }
                    let configured = try self.configuration.configuredProfiles()
                    let existing: [[String: Any]] = configured.compactMap { item in
                        guard let descriptor = item.descriptor, descriptor.kind == "sso", (try? self.sessionKey(for: descriptor)) == id else { return nil }
                        return ["accountId": descriptor.accountID, "roleName": descriptor.roleName, "profileName": item.name]
                    }
                    self.listDirectory(session, key: id) { result in
                        switch result {
                        case .success(let listing):
                            reply(["accounts": listing.accounts.map { ["accountId": $0.id, "accountName": $0.name, "email": $0.email, "roles": $0.roles, "rolesIncomplete": $0.rolesIncomplete] },
                                   "existing": existing, "truncated": listing.truncated])
                        case .failure(.signInRequired): reply(["error": "Sign in to list your accounts and roles.", "code": "signInRequired"])
                        case .failure(.network): reply(["error": "AWS could not be reached. Check your connection and try again.", "code": "network"])
                        case .failure(.failed): reply(["error": "AWS did not return your accounts and roles. Try again.", "code": "failed"])
                        }
                    }
                case "aws.credentials":
                    guard let id = payload["profileId"] as? String, Self.validID(id) else { throw PeerFailure("Choose a configured AWS profile.") }
                    do {
                        let credentials = try self.store.credentials(forProfile: id)
                        self.refresh(id, manual: false)
                        reply(["credentials": credentials.processOutput()])
                    } catch {
                        guard let source = self.document.sources[id], !self.renewing.contains(id), !self.isSigningIn(source.descriptor) else { throw error }
                        self.document.sources[id]?.lastExpiry = 0
                        self.refresh(id, manual: false) {
                            do { reply(["credentials": try self.store.credentials(forProfile: id).processOutput()]) }
                            catch { reply(["error": "AWS credentials are expired. Sign in on this Mac or reconnect a signed-in Mac."]) }
                        }
                    }
                default: throw PeerFailure("This AWS operation is unsupported.")
                }
            } catch {
                let text = (error as? PeerFailure)?.message ?? "AWS access could not finish. Open AWS Access to check this profile."
                reply(["error": text])
            }
        }
    }

    private static func validID(_ value: String) -> Bool { value.count == 64 && value.allSatisfy(\.isHexDigit) }
    private func load() throws {
        guard !loaded else { return }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = root.appendingPathComponent("aws-service.json")
        if FileManager.default.fileExists(atPath: path.path) {
            let data = try Data(contentsOf: path)
            guard data.count <= 1_048_576 else { throw PeerFailure("Too many AWS profiles are configured.") }
            document = try JSONDecoder().decode(SharedAWSLocalDocument.self, from: data)
            guard document.sources.count <= Self.maximumLocalSources else { throw PeerFailure("Too many AWS profiles are configured.") }
            for (id, source) in document.sources {
                try source.descriptor.validate()
                guard id == source.descriptor.id, source.lastAttempt.isFinite, source.lastExpiry.isFinite else { throw PeerFailure("The local AWS source record is invalid.") }
            }
            // Session timing is advisory. Drop damaged records rather than
            // blocking AWS access over them.
            let sessions = (document.sessions ?? [:]).filter { Self.validID($0.key) && $0.value.valid }
            document.sessions = sessions.isEmpty ? nil : (sessions.count <= Self.maximumSessionRecords ? sessions : nil)
        }
        configuration.removeStalePendingLogins()
        loaded = true
    }
    private func save() throws {
        guard document.sources.count <= Self.maximumLocalSources else { throw PeerFailure("Too many AWS profiles are configured.") }
        let path = root.appendingPathComponent("aws-service.json")
        try JSONEncoder().encode(document).write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }
    @discardableResult private func saveSource(_ profile: AWSProfileDescriptor, forceRenewal: Bool = false) throws -> Bool {
        let previous = document.sources[profile.id]
        guard previous != nil || document.sources.count < Self.maximumLocalSources else { throw PeerFailure("Share up to 16 AWS profiles from this Mac.") }
        let changed = previous?.descriptor != profile
        var source = previous ?? SharedAWSLocalSource(descriptor: profile)
        source.descriptor = profile
        if changed || forceRenewal { source.lastAttempt = 0; source.lastExpiry = 0; source.failed = false }
        document.sources[profile.id] = source
        do { try save() }
        catch { document.sources[profile.id] = previous; throw error }
        return changed
    }
    private func cancelRefresh(_ id: String) {
        // Detach before cancelling: cancelled process callbacks must not update
        // a newer alias, renewal, or removal for this persistent profile ID.
        let command = jobs.removeValue(forKey: "refresh:" + id)
        renewing.remove(id)
        pendingProbes.removeValue(forKey: id)
        command?.cancel()
        if let check = sourceChecks[id], check.state == .checking {
            // Cancelling a pending check must not leave a permanent spinner or
            // replace its own prior credential proof with a received expiry.
            if let expiry = check.expiresAt, expiry.isFinite, expiry > Date().timeIntervalSince1970 {
                sourceChecks[id] = SharedAWSAccessCheck(state: .ready, checkedAt: check.checkedAt, expiresAt: expiry)
                if document.sources[id] != nil { sourceStatus[id] = SharedAWSCheckState.ready.status }
            } else {
                sourceChecks.removeValue(forKey: id)
                sourceStatus.removeValue(forKey: id)
            }
        }
    }
    // Resolve only local, validated metadata. A shared account/role identity
    // does not imply that two aliases use the same local SSO login session.
    private func sessionKey(for profile: AWSProfileDescriptor) throws -> String? {
        guard profile.kind == "sso" else { return nil }
        let name = try configuration.resolvedSSOSessionName(for: profile) ?? ""
        let data = try JSONSerialization.data(withJSONObject: [profile.ssoStartURL, profile.ssoRegion, name])
        return AWSProfileDescriptor.hash(data)
    }
    private static func sessionKey(_ session: AWSSSOSessionReference) -> String? {
        (try? JSONSerialization.data(withJSONObject: [session.startURL, session.region, session.name])).map(AWSProfileDescriptor.hash)
    }
    // A pasted portal URL often ends in "#" or "#/". Neither is part of it.
    private static func normalizedStartURL(_ value: String) -> String {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in ["#/", "#"] where text.hasSuffix(suffix) { text = String(text.dropLast(suffix.count)) }
        return text
    }
    private func isSigningIn(_ profile: AWSProfileDescriptor) -> Bool {
        guard signInProfile != nil else { return false }
        if profile.id == signInProfile { return true }
        guard let signInSessionKey else { return false }
        return (try? sessionKey(for: profile)) == signInSessionKey
    }
    private func cancelSignIn() {
        guard let id = signInProfile else { return }
        // Detach first: a cancelled process may report termination after a
        // newer browser login starts. It must not clear that new operation.
        let command = jobs.removeValue(forKey: "signin:" + id)
        signInProfile = nil; signInAttempt = nil; signInSessionKey = nil
        if let pendingLogin { configuration.removePendingLoginConfig(pendingLogin.file) }
        pendingLogin = nil
        command?.cancel()
    }
    // One browser sign-in owns the SSO session, not just its selected
    // account/role. Fence every related renewal before authentication so old
    // exports cannot overwrite new access.
    private func fenceSignIn(profileID: String?, sessionKey: String?) throws -> UInt64 {
        signInRenewalGeneration &+= 1
        for candidate in try localProfiles() where candidate.id == profileID || (sessionKey != nil && (try? self.sessionKey(for: candidate)) == sessionKey) {
            cancelRefresh(candidate.id)
            // Browser progress is separate from credential proof.
            // Retain prior verified access and confirmed failures
            // until successful authentication or a real new check.
        }
        return signInRenewalGeneration
    }
    private func prepareSignIn(profile: AWSProfileDescriptor, enroll: Bool, restart: Bool) throws -> SharedAWSSignInContext {
        let enrolls = enroll || document.sources[profile.id] != nil
        guard !enrolls || document.sources[profile.id] != nil || document.sources.count < Self.maximumLocalSources else {
            throw PeerFailure("Share up to 16 AWS profiles from this Mac. Stop sharing one before adding another.")
        }
        let sessionKey = try self.sessionKey(for: profile)
        if restart {
            guard profile.kind == "sso", sessionKey != nil, try configuration.resolvedSSOSessionName(for: profile) != nil else {
                throw PeerFailure("Only an AWS SSO profile that uses a named sso-session can restart its session.")
            }
        }
        let renewalGeneration = try fenceSignIn(profileID: profile.id, sessionKey: sessionKey)
        makeRoomForSignIn()
        guard jobs.count < 4 else { throw PeerFailure("AWS is renewing other profiles. Try Sign In again in a moment.") }
        // New enrollment remains explicit and happens only after
        // authentication succeeds, never from a sibling profile.
        let config = try configuration.prepareBackingConfig(profile)
        let executable = try SharedAWSCLI.executable(root: root)
        let environment = try SharedAWSCLI.environment(root: root, config: config)
        let session = configuration.sessionReference(for: profile)
        // Evidence about the session before this sign-in decides
        // whether its completion starts a new, full-length session.
        var before = (ended: false, missing: false)
        if let sessionKey, let session { before = sessionEvidence(sessionKey, session: session, including: profile.id) }
        let cacheBefore = session.map { configuration.ssoSessionCacheStatus(for: $0) }
        return SharedAWSSignInContext(id: profile.id, profile: profile, session: session, refreshProfile: profile, enroll: enrolls,
                                      arguments: try configuration.loginArguments(for: profile), pendingLogin: nil,
                                      key: "signin:" + profile.id, attempt: UUID().uuidString, sessionKey: sessionKey,
                                      renewalGeneration: renewalGeneration, executable: executable, environment: environment,
                                      endedBefore: before.ended, missingBefore: before.missing,
                                      cacheWrittenBefore: cacheBefore?.modifiedAt, usableBefore: cacheBefore?.usable ?? false)
    }
    private func prepareSignIn(session: AWSSSOSessionReference, restart: Bool) throws -> SharedAWSSignInContext {
        guard let sessionKey = Self.sessionKey(session) else { throw PeerFailure("This AWS sign-in is no longer in your AWS configuration.") }
        let configured = try configuration.discover()
        let member = (sessionGroups(try localProfiles())[sessionKey] ?? []).first { configured.contains($0) }
        if restart {
            guard member != nil else { throw PeerFailure("Add a profile to this sign-in before restarting its session.") }
        }
        let renewalGeneration = try fenceSignIn(profileID: nil, sessionKey: sessionKey)
        makeRoomForSignIn()
        guard jobs.count < 4 else { throw PeerFailure("AWS is renewing other profiles. Try Sign In again in a moment.") }
        let config = try member.map { try configuration.prepareBackingConfig($0) } ?? configuration.prepareSessionBackingConfig(session)
        let executable = try SharedAWSCLI.executable(root: root)
        let environment = try SharedAWSCLI.environment(root: root, config: config)
        let before = sessionEvidence(sessionKey, session: session, including: nil)
        let cacheBefore = configuration.ssoSessionCacheStatus(for: session)
        return SharedAWSSignInContext(id: sessionKey, profile: nil, session: session, refreshProfile: member, enroll: false,
                                      arguments: ["sso", "login", "--sso-session", session.name], pendingLogin: nil,
                                      key: "signin:" + sessionKey, attempt: UUID().uuidString, sessionKey: sessionKey,
                                      renewalGeneration: renewalGeneration, executable: executable, environment: environment,
                                      endedBefore: before.ended, missingBefore: before.missing,
                                      cacheWrittenBefore: cacheBefore.modifiedAt, usableBefore: cacheBefore.usable)
    }
    private func beginSignIn(_ context: SharedAWSSignInContext, restart: Bool) throws {
        signInProfile = context.id; signInAttempt = context.attempt; signInSessionKey = context.sessionKey
        pendingLogin = context.pendingLogin
        if restart && !context.missingBefore {
            say(Self.restartPhase, attention: false)
            notify()
            beginRestart(context)
        } else {
            try launchLogin(context, fresh: context.endedBefore || context.missingBefore)
        }
    }
    private func refreshSignedInSources(_ ids: [String], generation: UInt64) {
        guard generation == signInRenewalGeneration, let id = ids.first else { return }
        // Run in bounded batches even when the SSO session has many profiles.
        // Every refresh rechecks source enrollment and the selected descriptor.
        if jobs.count >= 4 {
            queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.refreshSignedInSources(ids, generation: generation) }
            return
        }
        refresh(id, manual: true) { [weak self] in self?.refreshSignedInSources(Array(ids.dropFirst()), generation: generation) }
    }
    // What a failed or cancelled sign-in leaves usable: access already
    // issued to one of its profiles. A new sign-in has none to speak of.
    private func cachedAccessClause(profileID: String?, sessionKey: String?) -> String {
        let now = Date().timeIntervalSince1970
        let members = ((try? localProfiles()) ?? []).filter { $0.id == profileID || (sessionKey != nil && (try? self.sessionKey(for: $0)) == sessionKey) }
        let received = Set(((try? store.catalog()) ?? []).compactMap { entry -> String? in
            guard let id = entry["profileId"] as? String, let expires = entry["expires"] as? Double, expires > now else { return nil }
            return id
        })
        let kept = Set(members.map(\.id) + [profileID].compactMap { $0 }).contains { id in
            received.contains(id) || (sourceChecks[id]?.expiresAt).map { $0.isFinite && $0 > now } == true
        }
        return kept ? " Existing cached profile access is kept until it expires." : ""
    }
    // Launches the browser sign-in itself. `fresh` records that completing it
    // starts a new Identity Center session rather than reusing an active one.
    private func launchLogin(_ context: SharedAWSSignInContext, fresh: Bool) throws {
        let key = context.key
        let command = SharedAWSCommand(queue: queue)
        jobs[key] = command
        say(context.session != nil ? "Complete AWS sign-in in your browser. This signs in all profiles using this SSO session on this Mac." : "Complete AWS sign-in in your browser on this Mac.", attention: false)
        notify()
        do {
            try command.start(executable: context.executable, arguments: context.arguments,
                              environment: context.environment, timeout: 600, capture: false) { [weak self, weak command] result in
                guard let self, let command, self.jobs[key] === command else { return }
                self.jobs.removeValue(forKey: key); self.signInProfile = nil; self.signInAttempt = nil; self.signInSessionKey = nil
                self.pendingLogin = nil
                defer { if let pending = context.pendingLogin { self.configuration.removePendingLoginConfig(pending.file) } }
                switch result {
                case .success: self.finishSignIn(context, fresh: fresh)
                case .failure:
                    self.say("AWS sign-in did not finish. Try Sign In again." + self.cachedAccessClause(profileID: context.profile?.id, sessionKey: context.sessionKey), attention: true)
                }
                self.notify()
            }
        } catch {
            if jobs[key] === command { jobs.removeValue(forKey: key) }
            if signInAttempt == context.attempt {
                signInProfile = nil; signInAttempt = nil; signInSessionKey = nil; pendingLogin = nil
                if let pending = context.pendingLogin { configuration.removePendingLoginConfig(pending.file) }
            }
            command.cancel()
            throw error
        }
    }

    // Records what a completed browser sign-in established, renews the
    // sources that depend on it, and checks its other profiles once.
    private func finishSignIn(_ context: SharedAWSSignInContext, fresh: Bool) {
        let profile = context.profile, sessionKey = context.sessionKey
        if let pending = context.pendingLogin {
            do {
                let added = try configuration.completePendingLogin(pending.file, name: pending.name, region: pending.region)
                recordLoginStart(added.id)
                say("Signed in. The profile \(pending.name) was added.", attention: false)
                phaseSubject = added.id
                signInStates[added.id] = "signedIn"
                enqueueAccessChecks([added.id], force: true)
            } catch {
                say((error as? PeerFailure)?.message ?? "AWS sign-in finished, but the profile could not be added. Try again.", attention: true)
            }
            return
        }
        do {
            let authenticationState: String?
            if let profile { authenticationState = profile.kind == "sso" ? configuration.authenticationStatus(for: profile)["state"] as? String : nil }
            else if let session = context.session {
                let cache = configuration.ssoSessionCacheStatus(for: session)
                authenticationState = !cache.present ? "missing" : !cache.readable ? "unknown" : cache.accessTokenCurrent ? "current" : "expired"
            } else { authenticationState = nil }
            let signedIn = context.session == nil || authenticationState == "current"
            let members = try localProfiles().filter { $0.id == profile?.id || (sessionKey != nil && (try? self.sessionKey(for: $0)) == sessionKey) }
            if signedIn {
                for id in Set(members.map(\.id) + [profile?.id].compactMap { $0 }) where sourceChecks[id]?.state == .signInRequired { sourceChecks.removeValue(forKey: id) }
                if let sessionKey {
                    // A sign-in that wrote the token always leaves a start
                    // time. It is a new session when the one before had
                    // ended, was signed out, or was never this sign-in's own
                    // (the cache an edited sign-in leaves behind). Signing
                    // in during a live session reuses it, so a known start
                    // stays. When no start is known, or the estimated end of
                    // the known one has passed, the estimate runs from now,
                    // and nothing is learned from a start that may be late.
                    // A token this sign-in wrote is never evidence that the
                    // session before outlived its estimate.
                    var record = document.sessions?[sessionKey] ?? SharedAWSSessionRecord()
                    let written = context.session.flatMap { configuration.ssoSessionCacheStatus(for: $0).modifiedAt }
                    let rewritten = written != nil && written != context.cacheWrittenBefore
                    let new = fresh || (rewritten && !context.usableBefore)
                    let now = Date().timeIntervalSince1970
                    let passed = record.signedInAt.map { now >= $0 + record.duration } ?? true
                    if new || (rewritten && passed) {
                        record.signedInAt = now; record.fresh = new; record.endedAt = nil
                        setSession(sessionKey, record)
                    }
                }
                if let profile, profile.kind == "login" { recordLoginStart(profile.id) }
                signInStates[context.id] = "signedIn"
            }
            if let profile, context.enroll { _ = try saveSource(profile, forceRenewal: true) }
            let related = Array(document.sources.values).filter {
                $0.descriptor.id == profile?.id || (sessionKey != nil && (try? self.sessionKey(for: $0.descriptor)) == sessionKey)
            }.map { $0.descriptor.id }
            for id in related {
                document.sources[id]?.lastAttempt = 0
                document.sources[id]?.lastExpiry = 0
                document.sources[id]?.failed = false
            }
            try save()
            if context.session != nil {
                if authenticationState == "current" {
                    say("SSO session signed in. Its profiles can renew access on this Mac.", attention: false)
                } else if authenticationState == "expired" || authenticationState == "missing" {
                    say("AWS sign-in finished, but this SSO session still needs sign-in. Choose Sign In again." + cachedAccessClause(profileID: profile?.id, sessionKey: sessionKey), attention: true)
                } else {
                    say("AWS sign-in finished, but its SSO status could not be verified. Check the session status before relying on renewal.", attention: true)
                }
            } else {
                say(related.isEmpty ? "Signed in." : "Signed in. Your approved Macs receive renewed credentials when connected.", attention: false)
            }
            if signedIn { phaseSubject = sessionKey ?? profile?.id }
            refreshSignedInSources(related, generation: context.renewalGeneration)
            // Every other profile of this sign-in is checked once, without
            // sharing it. Sources were just renewed above.
            if signedIn { enqueueAccessChecks(members.map(\.id).filter { !related.contains($0) }, force: true) }
        } catch {
            say("AWS sign-in finished locally, but sharing could not be saved. Open AWS Access and try again.", attention: true)
        }
    }

    // Restart ends the current Identity Center session before signing in,
    // because `aws sso login` reuses an active session and keeps its end
    // time. AWS CLI's own `sso logout` is global, so it runs only in a
    // private HOME holding a copy of this one session's token cache.
    // Issued role credentials are never removed and keep working until
    // they expire.
    private func beginRestart(_ context: SharedAWSSignInContext) {
        let sandbox = root.appendingPathComponent("aws-restart-" + UUID().uuidString)
        let workQueue = queue
        let cleanup: () -> Void = {
            try? FileManager.default.removeItem(at: sandbox)
            // A terminated CLI may still be exiting. Sweep again after the
            // command's forced-kill window so nothing is left behind.
            workQueue.asyncAfter(deadline: .now() + 3) { try? FileManager.default.removeItem(at: sandbox) }
        }
        let key = context.key
        func current(_ command: SharedAWSCommand?) -> Bool {
            command != nil && jobs[key] === command && signInAttempt == context.attempt
        }
        func proceed(restarted: Bool, endedDuringRestart: Bool = false) {
            guard signInAttempt == context.attempt else { return }
            do { try launchLogin(context, fresh: restarted || endedDuringRestart || context.endedBefore || context.missingBefore) }
            catch {
                say("AWS sign-in did not finish. Try Sign In again." + cachedAccessClause(profileID: context.profile?.id, sessionKey: context.sessionKey), attention: true)
                notify()
            }
        }
        guard let session = context.session, let profile = context.refreshProfile else { proceed(restarted: false); return }
        var environment = context.environment
        let cache = sandbox.appendingPathComponent(".aws/sso/cache")
        do {
            try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for path in [".aws", ".aws/sso", ".aws/sso/cache"] {
                try FileManager.default.createDirectory(at: sandbox.appendingPathComponent(path), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
            guard try configuration.copySSOSessionCache(for: session, into: cache) else {
                cleanup(); proceed(restarted: false); return
            }
            environment["HOME"] = sandbox.path
            // Export without a role-credential cache forces GetRoleCredentials,
            // so the CLI refreshes an expired access token into the sandbox
            // copy. The credentials are discarded unread.
            let refresh = SharedAWSCommand(queue: queue)
            jobs[key] = refresh
            try refresh.start(executable: context.executable,
                              arguments: ["configure", "export-credentials", "--profile", profile.name, "--format", "process", "--no-cli-pager", "--cli-connect-timeout", "5", "--cli-read-timeout", "10"],
                              environment: environment, timeout: 30, capture: false) { [weak self, weak refresh] result in
                guard let self, current(refresh) else { cleanup(); return }
                if case .failure(let error) = result {
                    cleanup()
                    let failure = error as? SharedAWSCommandFailure
                    proceed(restarted: false, endedDuringRestart: failure?.state == .signInRequired && failure?.requiresReachabilityProbe == false)
                    return
                }
                let logout = SharedAWSCommand(queue: self.queue)
                self.jobs[key] = logout
                do {
                    try logout.start(executable: context.executable, arguments: ["sso", "logout", "--no-cli-pager", "--cli-connect-timeout", "5", "--cli-read-timeout", "10"],
                                     environment: environment, timeout: 30, capture: false) { [weak self, weak logout] result in
                        guard let self, current(logout) else { cleanup(); return }
                        cleanup()
                        guard case .success = result else { proceed(restarted: false); return }
                        // The server-side session is over. Remove only this
                        // session's stale local token so status cannot report
                        // it as signed in while the new sign-in is pending.
                        try? self.configuration.removeSSOSessionCache(for: session)
                        proceed(restarted: true)
                    }
                } catch { cleanup(); proceed(restarted: false) }
            }
        } catch { cleanup(); proceed(restarted: false) }
    }

    private static func isBoolean(_ value: Any?) -> Bool {
        guard let value else { return false }
        return CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
    }

    // Local SSO profiles grouped by the sign-in session they share.
    private func sessionGroups(_ profiles: [AWSProfileDescriptor]) -> [String: [AWSProfileDescriptor]] {
        var groups: [String: [AWSProfileDescriptor]] = [:]
        for profile in profiles where profile.kind == "sso" {
            guard let key = try? sessionKey(for: profile) else { continue }
            groups[key, default: []].append(profile)
        }
        return groups
    }
    private func setSession(_ key: String, _ record: SharedAWSSessionRecord) {
        var sessions = document.sessions ?? [:]
        if sessions[key] == nil, sessions.count >= Self.maximumSessionRecords,
           let oldest = sessions.min(by: { max($0.value.signedInAt ?? 0, $0.value.endedAt ?? 0) < max($1.value.signedInAt ?? 0, $1.value.endedAt ?? 0) })?.key {
            sessions.removeValue(forKey: oldest)
        }
        sessions[key] = record
        document.sessions = sessions
    }
    // A session is confirmed over when its record says so, or when any of its
    // profiles failed a check with sign-in required since it last started.
    private func confirmedEnded(_ key: String, profileIDs: Set<String>) -> Bool {
        let record = document.sessions?[key]
        if record?.ended == true { return true }
        let since = record?.signedInAt ?? 0
        return profileIDs.contains { id in
            sourceChecks[id].map { $0.state == .signInRequired && $0.checkedAt >= since } ?? false
        }
    }
    private func sessionEvidence(_ key: String, session: AWSSSOSessionReference, including id: String?) -> (ended: Bool, missing: Bool) {
        let members = (try? localProfiles()).map { sessionGroups($0)[key] ?? [] } ?? []
        let ids = Set(members.map(\.id) + [id].compactMap { $0 })
        return (confirmedEnded(key, profileIDs: ids), !configuration.ssoSessionCacheStatus(for: session).present)
    }
    // A console login has no session of its own to time. Its record only
    // notes when this Mac saw it start and when a check found it over.
    // The record of a console (`aws login`) sign-in, keyed by its profile id.
    // Until a length is learned or chosen, it lasts the console default.
    private func loginRecord(_ id: String) -> SharedAWSSessionRecord {
        var record = document.sessions?[id] ?? SharedAWSSessionRecord()
        if record.durationSource == "default" { record.duration = SharedAWSSessionRecord.consoleDefaultDuration }
        return record
    }
    private func recordLoginStart(_ id: String) {
        var record = loginRecord(id)
        record.signedInAt = Date().timeIntervalSince1970; record.fresh = true; record.endedAt = nil
        setSession(id, record)
        try? save()
    }
    private func recordLoginEnd(_ profile: AWSProfileDescriptor) {
        var record = loginRecord(profile.id)
        guard !record.ended else { return }
        let now = Date().timeIntervalSince1970
        record.endedAt = now
        // The same rules as an SSO session: only an AWS refusal of a sign-in
        // this Mac timed says anything about length. A removed login cache
        // (`aws logout`) does not, and a chosen length is never replaced.
        let rejectedByAWS = configuration.loginCacheStatus(for: profile).present
        if rejectedByAWS, record.fresh, let start = record.signedInAt { record.learn(observed: now - start) }
        setSession(profile.id, record)
        try? save()
    }
    // An observed end is an upper bound on the session length, so learning
    // only ever shortens the expected duration, in whole 15 minute steps.
    private func recordSessionEnd(_ profile: AWSProfileDescriptor) {
        guard let key = try? sessionKey(for: profile) else { return }
        var record = document.sessions?[key] ?? SharedAWSSessionRecord()
        guard !record.ended else { return }
        let now = Date().timeIntervalSince1970
        record.endedAt = now
        // A missing token cache means someone signed out deliberately (for
        // example `aws sso logout`). That says nothing about session length.
        let rejectedByAWS = configuration.ssoSessionCacheStatus(for: profile).present
        if rejectedByAWS, record.fresh, let start = record.signedInAt { record.learn(observed: now - start) }
        setSession(key, record)
        try? save()
    }
    // Notices a sign-in made outside TerminalDB, such as `aws sso login` in a
    // terminal: a current token written after the confirmed end belongs to a
    // new session that started when the cache file was written.
    private func reconcileSessions(_ groups: [String: [AWSProfileDescriptor]]) {
        var renew: Set<String> = []
        var changed = false
        for (key, profiles) in groups where key != signInSessionKey {
            guard var record = document.sessions?[key], record.ended, let endedAt = record.endedAt, let first = profiles.first else { continue }
            let cache = configuration.ssoSessionCacheStatus(for: first)
            guard cache.readable, cache.accessTokenCurrent, let modified = cache.modifiedAt, modified > endedAt else { continue }
            record.signedInAt = modified; record.fresh = true; record.endedAt = nil
            setSession(key, record); changed = true
            for id in Set(profiles.map(\.id)) where sourceChecks[id]?.state == .signInRequired { sourceChecks.removeValue(forKey: id) }
            for source in document.sources.values where (try? sessionKey(for: source.descriptor)) == key { renew.insert(source.descriptor.id) }
        }
        if changed { try? save() }
        guard !renew.isEmpty else { return }
        let generation = signInRenewalGeneration
        queue.async { [weak self] in self?.refreshSignedInSources(renew.sorted(), generation: generation) }
    }
    private func localProfiles() throws -> [AWSProfileDescriptor] {
        var profiles = try configuration.discover()
        for source in document.sources.values where !profiles.contains(where: { $0.id == source.descriptor.id }) { profiles.append(source.descriptor) }
        return profiles
    }
    private func profile(_ payload: [String: Any], allowingSignInDescriptor: Bool = false) throws -> AWSProfileDescriptor {
        guard let id = payload["profileId"] as? String, Self.validID(id) else { throw PeerFailure("Choose an AWS profile first.") }
        if let result = try localProfiles().first(where: { $0.id == id }) { return result }
        if let result = try configuration.installations().first(where: { $0.descriptor.id == id }) { return result.descriptor }
        if let result = try store.profiles().first(where: { $0.id == id }) { return result }
        if allowingSignInDescriptor, let fields = payload["descriptor"] as? [String: Any],
           JSONSerialization.isValidJSONObject(fields) {
            let bytes = try JSONSerialization.data(withJSONObject: fields)
            guard bytes.count <= 16_384 else { throw PeerFailure("This AWS profile description is too large.") }
            let descriptor = try JSONDecoder().decode(AWSProfileDescriptor.self, from: bytes)
            try descriptor.validate()
            guard descriptor.id == id, descriptor.kind == "sso" else {
                throw PeerFailure("Choose a valid SSO profile to sign in on this Mac.")
            }
            return descriptor
        }
        throw PeerFailure("This AWS profile is no longer available. Reconnect the Mac that shared it.")
    }
    private func catalog() throws -> [String: Any] {
        let local = try localProfiles()
        pruneChecks(keeping: Set(local.map(\.id) + (try configuration.installations()).map { $0.descriptor.id }))
        let profiles = try local.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
        let groups = sessionGroups(local)
        reconcileSessions(groups)
        reconcileLogins(local)
        var authentication: [String: [String: Any]] = [:]
        for profile in local where authentication[profile.id] == nil {
            var status = configuration.authenticationStatus(for: profile)
            if let key = try? sessionKey(for: profile) { status["sessionId"] = key }
            authentication[profile.id] = status
        }
        let signIns = self.signIns(local: local, groups: groups)
        noteSignInStates(signIns)
        let installed: [[String: Any]] = try configuration.installations().map {
            ["profileId": $0.descriptor.id, "targetName": $0.targetName, "source": document.sources[$0.descriptor.id] != nil,
             "descriptor": try JSONSerialization.jsonObject(with: JSONEncoder().encode($0.descriptor))]
        }
        let accounts = try store.catalog()
        // Reuse the catalog's already-resolved metadata; never read another
        // credential copy merely to discard an obsolete check. A newly arrived
        // copy resolves prior unavailability, and a changed expiration belongs
        // to a different access result. Same-expiry permission failures stay.
        let receivers = Set(installed.compactMap { item -> String? in
            guard let id = item["profileId"] as? String, document.sources[id] == nil else { return nil }
            return id
        })
        for account in accounts where account["available"] as? Bool == true {
            guard let id = account["profileId"] as? String, receivers.contains(id),
                  let check = sourceChecks[id], let expiry = account["expires"] as? Double else { continue }
            if check.needsSharedRenewal || check.expiresAt.map({ abs($0 - expiry) > 0.001 }) == true {
                sourceChecks.removeValue(forKey: id)
            }
        }
        let editability = configuration.editability()
        var result: [String: Any] = ["profiles": profiles, "accounts": accounts, "installed": installed,
                "configuredProfileIDs": Array(Set(try configuration.discover().map(\.id))).sorted(),
                "localProfileNames": try configuration.configuredNames(),
                "phase": phase, "phaseNeedsAttention": phaseNeedsAttention, "sourceStatus": sourceStatus, "signInProfile": signInProfile ?? "", "signInAttempt": signInAttempt ?? "",
                "signInProfiles": Array(Set(local.filter { isSigningIn($0) }.map(\.id))).sorted(),
                "authentication": authentication,
                "ssoSessions": ssoSessionCatalog(signIns),
                "signIns": signIns.map(\.entry),
                "configWritable": editability.writable, "configIssue": editability.issue,
                "sourceChecks": sourceChecks.mapValues(\.metadata),
                "sources": document.sources.keys.sorted()]
        // Where the copies kept before each edit are, for this Mac's own
        // windows to show in Finder. It is never sent to another Mac.
        if let backups = configuration.backupDirectory() { result["configBackupDirectory"] = backups.path }
        // A console-login profile being added has no profile yet. Its browser
        // sign-in is reported here so a window can show and cancel it.
        if let pendingLogin, let signInProfile, let signInAttempt {
            result["pendingSignIn"] = ["id": signInProfile, "kind": "console", "name": pendingLogin.name, "attempt": signInAttempt]
        }
        return result
    }

    // The sign-ins on this Mac: each SSO session (named, legacy, or named but
    // without profiles yet) and each console-login profile. Metadata only:
    // token values never leave AWSProfileConfiguration. Unknown times are
    // omitted, not null.
    private func signIns(local: [AWSProfileDescriptor], groups: [String: [AWSProfileDescriptor]]) -> [SharedAWSSignIn] {
        let native = Set(((try? configuration.configuredProfiles()) ?? []).compactMap { $0.descriptor?.id })
        let writable = configuration.editability().writable
        var named: [String: AWSSSOSessionReference] = [:]
        for session in (try? configuration.ssoSessions()) ?? [] {
            if let key = Self.sessionKey(session) { named[key] = session }
        }
        var files: [URL] = []
        var result: [SharedAWSSignIn] = []
        var lengthened = false
        let now = Date().timeIntervalSince1970
        var localEnds: [Double] = []
        for key in Set(groups.keys).union(named.keys) {
            let profiles = groups[key] ?? []
            guard let session = named[key] ?? profiles.first.flatMap({ configuration.sessionReference(for: $0) }) else { continue }
            let ids = Array(Set(profiles.map(\.id))).sorted()
            let cache = configuration.ssoSessionCacheStatus(for: session)
            files.append(configuration.ssoSessionCacheFile(for: session))
            var record = document.sessions?[key] ?? SharedAWSSessionRecord()
            if signInSessionKey != key, let longer = outlived(record, evidence: cache.readable && cache.accessTokenCurrent ? cache.modifiedAt : nil) {
                record = longer; setSession(key, record); lengthened = true
            }
            // A sign-in without profiles is never checked, so a new sign-in
            // made in a terminal after its end is noticed here.
            if signInSessionKey != key, profiles.isEmpty, record.ended, let endedAt = record.endedAt,
               cache.readable, cache.accessTokenCurrent, let modified = cache.modifiedAt, modified > endedAt {
                record.signedInAt = modified; record.fresh = true; record.endedAt = nil
                setSession(key, record); lengthened = true
            }
            // The token cache is a local signal: a token that has expired
            // and cannot be renewed means the session is over now, without
            // waiting for a check to hear it from AWS. A cache for another
            // start URL or Region is what an edited sign-in leaves behind,
            // and does not sign in the new one.
            let state: String
            if signInSessionKey == key { state = "signingIn" }
            else if !cache.present || cache.mismatched || confirmedEnded(key, profileIDs: Set(ids)) { state = "signedOut" }
            else if cache.usable { state = "signedIn"; if let end = cache.localEnd { localEnds.append(end) } }
            else if cache.readable {
                state = "signedOut"
                if let start = record.signedInAt, !record.ended { record.endedAt = max(start.nextUp, min(now, cache.localEnd ?? now)); setSession(key, record); lengthened = true }
            }
            else { state = "unknown" }
            let configured = named[key] != nil
            // A session in the user's configuration signs in by name and never
            // starts sharing a profile. Others sign in through a profile.
            let start: [String: Any]
            if configured { start = ["ssoSession": session.name] }
            else {
                let preferred = ids.first { document.sources[$0] != nil } ?? ids.first ?? ""
                start = document.sources[preferred] != nil ? ["profileId": preferred] : ["profileId": preferred, "enroll": false]
            }
            let restartable = !session.name.isEmpty && state == "signedIn" && (!configured || ids.contains(where: native.contains))
            let editable = writable && (configured || (session.name.isEmpty && !ids.isEmpty && ids.allSatisfy(native.contains)))
            var entry: [String: Any] = ["id": key, "kind": "sso", "name": session.name, "detail": URLComponents(string: session.startURL)?.host ?? "",
                                        "startURL": session.startURL, "region": session.region, "profileIds": ids, "state": state,
                                        "endIsEstimate": true, "duration": record.duration, "durationSource": record.durationSource,
                                        "canRestart": restartable, "canConfigure": true, "editable": editable, "start": start]
            if let start = record.signedInAt { entry["signedInAt"] = start; entry["expectedEnd"] = start + record.duration }
            if let ended = record.endedAt { entry["endedAt"] = ended }
            result.append(SharedAWSSignIn(id: key, kind: "sso", state: state, profiles: profiles, entry: entry))
        }
        var seen: Set<String> = []
        for profile in local where profile.kind == "login" && seen.insert(profile.id).inserted {
            let cache = configuration.loginCacheStatus(for: profile)
            if let file = configuration.loginCacheFile(for: profile) { files.append(file) }
            var record = loginRecord(profile.id)
            if signInProfile != profile.id, let longer = outlived(record, evidence: cache.readable && cache.refreshable && cache.credentialsCurrent ? cache.modifiedAt : nil) {
                record = longer; setSession(profile.id, record); lengthened = true
            }
            let state: String
            if signInProfile == profile.id { state = "signingIn" }
            else if !cache.present || confirmedEnded(profile.id, profileIDs: [profile.id]) { state = "signedOut" }
            else if cache.usable { state = "signedIn"; if let end = cache.localEnd { localEnds.append(end) } }
            else if cache.readable {
                state = "signedOut"
                if let start = record.signedInAt, !record.ended { record.endedAt = max(start.nextUp, min(now, cache.localEnd ?? now)); setSession(profile.id, record); lengthened = true }
            }
            else { state = "unknown" }
            let resource = profile.loginSession.split(separator: ":", maxSplits: 5, omittingEmptySubsequences: false).last.map(String.init) ?? ""
            let start: [String: Any] = document.sources[profile.id] != nil ? ["profileId": profile.id] : ["profileId": profile.id, "enroll": false]
            // AWS CLI stores only 15 minute credentials and refresh material
            // for a console login, not when the login itself ends. As with
            // SSO, the end is estimated from the last sign-in this Mac saw
            // and the sign-in session length, which the user can correct.
            var entry: [String: Any] = ["id": profile.id, "kind": "console", "name": profile.name,
                                        "detail": resource.split(separator: "/").last.map(String.init) ?? resource,
                                        "startURL": "", "region": "", "profileIds": [profile.id], "state": state, "endIsEstimate": true,
                                        "duration": record.duration, "durationSource": record.durationSource,
                                        "canRestart": false, "canConfigure": true, "editable": writable && native.contains(profile.id), "start": start]
            if let start = record.signedInAt { entry["signedInAt"] = start; entry["expectedEnd"] = start + record.duration }
            if let ended = record.endedAt { entry["endedAt"] = ended }
            result.append(SharedAWSSignIn(id: profile.id, kind: "console", state: state, profiles: local.filter { $0.id == profile.id }, entry: entry))
        }
        // A console-login profile being added has no profile yet. Its browser
        // sign-in is listed so every window can show and cancel it.
        if let pendingLogin, let signInProfile, !result.contains(where: { $0.id == signInProfile }) {
            let entry: [String: Any] = ["id": signInProfile, "kind": "console", "name": pendingLogin.name, "detail": "", "startURL": "", "region": "",
                                        "profileIds": [String](), "state": "signingIn", "endIsEstimate": true,
                                        "duration": SharedAWSSessionRecord.consoleDefaultDuration, "durationSource": "default",
                                        "canRestart": false, "canConfigure": false, "editable": false, "start": [String: Any]()]
            result.append(SharedAWSSignIn(id: signInProfile, kind: "console", state: "signingIn", profiles: [], entry: entry))
        }
        if lengthened { try? save() }
        watchLocalEnd(localEnds.filter { $0 > now }.min())
        statusWatchQueue.async { [weak self] in self?.watchedCacheFiles = files.sorted { $0.path < $1.path } }
        func title(_ item: SharedAWSSignIn) -> String {
            let name = item.entry["name"] as? String ?? ""
            return (name.isEmpty ? item.entry["detail"] as? String ?? "" : name).lowercased()
        }
        return result.sorted { title($0) == title($1) ? $0.id < $1.id : title($0) < title($1) }
    }
    // Rebuilds the status at the moment the earliest sign-in stops being
    // usable by its own cache file, so the end shows without a check.
    private func watchLocalEnd(_ end: Double?) {
        guard end != localEndWatched else { return }
        localEndWatched = end
        guard let end else { return }
        queue.asyncAfter(wallDeadline: .now() + max(0.05, end - Date().timeIntervalSince1970 + 0.05)) { [weak self] in
            guard let self, self.localEndWatched == end else { return }
            self.localEndWatched = nil
            self.notify()
        }
    }
    // AWS CLI can only renew a session's token while the session is alive.
    // A current token written after the estimated end therefore proves the
    // session outlived the estimate, which grows to cover that moment in
    // whole 15 minute steps. A length the user chose is never replaced.
    private func outlived(_ record: SharedAWSSessionRecord, evidence: Double?) -> SharedAWSSessionRecord? {
        guard let start = record.signedInAt, !record.ended, record.durationSource != "custom",
              let evidence, evidence.isFinite, evidence > start + record.duration else { return nil }
        let step = SharedAWSSessionRecord.minimumDuration
        var longer = record
        longer.duration = min(SharedAWSSessionRecord.maximumDuration, (floor((evidence - start) / step) + 1) * step)
        longer.durationSource = "learned"; longer.earlyEnd = nil
        return longer
    }
    // The older per-session view of the same sign-ins, kept for viewers that
    // predate `signIns`. It lists only SSO sessions that have profiles.
    private func ssoSessionCatalog(_ signIns: [SharedAWSSignIn]) -> [[String: Any]] {
        let entries: [[String: Any]] = signIns.filter { $0.kind == "sso" && !$0.profiles.isEmpty }.map { item in
            var entry = item.entry.filter { ["id", "name", "startURL", "profileIds", "state", "duration", "durationSource", "signedInAt", "expectedEnd", "endedAt"].contains($0.key) }
            entry["canRestart"] = !(item.entry["name"] as? String ?? "").isEmpty && item.state == "signedIn"
            return entry
        }
        return entries.sorted {
            let left = $0["name"] as? String ?? "", right = $1["name"] as? String ?? ""
            return left == right ? ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") : left < right
        }
    }
    // A sign-in made outside TerminalDB (`aws sso login`, `aws login`) shows
    // up as a sign-in that was signed out and now is not. Check its profiles.
    private func noteSignInStates(_ signIns: [SharedAWSSignIn]) {
        var states: [String: String] = [:]
        for item in signIns {
            states[item.id] = item.state
            guard item.state == "signedIn", let previous = signInStates[item.id], previous == "signedOut" || previous == "unknown" else { continue }
            enqueueAccessChecks(item.profiles.map(\.id), force: true)
        }
        signInStates = states
        if let phaseSubject, states[phaseSubject] != "signedIn" { say("", attention: false) }
    }
    // A console login refreshed after its confirmed end means the user ran
    // `aws login` again, as `reconcileSessions` notices `aws sso login`. The
    // cache file's write time stands in for the sign-in time. AWS CLI also
    // rewrites that file on each credential refresh, so the time can be late
    // and such a sign-in is not used to learn the session length.
    private func reconcileLogins(_ local: [AWSProfileDescriptor]) {
        var changed = false
        var renew: Set<String> = []
        for profile in local where profile.kind == "login" && profile.id != signInProfile {
            guard document.sessions?[profile.id] != nil else { continue }
            var record = loginRecord(profile.id)
            guard record.ended, let endedAt = record.endedAt else { continue }
            let cache = configuration.loginCacheStatus(for: profile)
            guard cache.readable, cache.refreshable || cache.credentialsCurrent, let modified = cache.modifiedAt, modified > endedAt else { continue }
            record.signedInAt = modified; record.fresh = false; record.endedAt = nil
            setSession(profile.id, record); changed = true
            if sourceChecks[profile.id]?.state == .signInRequired { sourceChecks.removeValue(forKey: profile.id) }
            if document.sources[profile.id] != nil { renew.insert(profile.id) }
        }
        if changed { try? save() }
        guard !renew.isEmpty else { return }
        let generation = signInRenewalGeneration
        queue.async { [weak self] in self?.refreshSignedInSources(renew.sorted(), generation: generation) }
    }

    // MARK: Automatic access checks

    // The profiles an automatic check may run for: ordinary profiles in the
    // user's configuration whose sign-in is not signed out. Sources renew
    // through their own publishing check; nothing else is ever enrolled.
    private func automaticCheckTargets() -> [String: AWSProfileDescriptor] {
        guard let local = try? localProfiles(), let configured = try? configuration.discover(),
              let installed = try? configuration.installations() else { return [:] }
        let managed = Set(installed.map { $0.descriptor.id })
        var targets: [String: AWSProfileDescriptor] = [:]
        for item in signIns(local: local, groups: sessionGroups(local)) where item.state == "signedIn" || item.state == "unknown" {
            for profile in item.profiles where targets[profile.id] == nil && !managed.contains(profile.id) && configured.contains(profile) {
                targets[profile.id] = document.sources[profile.id]?.descriptor ?? profile
            }
        }
        return targets
    }
    private func enqueueAccessChecks(_ ids: [String], force: Bool) {
        for id in ids {
            if let index = accessCheckQueue.firstIndex(where: { $0.id == id }) {
                if force { accessCheckQueue[index].force = true }
            } else { accessCheckQueue.append((id, force)) }
        }
        guard !accessCheckQueue.isEmpty else { return }
        queue.async { [weak self] in self?.drainAccessChecks() }
    }
    // Runs queued checks in bounded batches. One CLI job slot always stays
    // free for a sign-in the user starts.
    private func drainAccessChecks() {
        func available() -> Bool { accessChecksRunning < Self.maximumAutomaticChecks && jobs.count < Self.maximumJobs - 1 }
        guard !accessCheckQueue.isEmpty, available() else {
            if !accessCheckQueue.isEmpty, !accessCheckRetryScheduled {
                accessCheckRetryScheduled = true
                queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.accessCheckRetryScheduled = false; self?.drainAccessChecks()
                }
            }
            return
        }
        let targets = automaticCheckTargets()
        while !accessCheckQueue.isEmpty, available() {
            let next = accessCheckQueue.removeFirst()
            guard let profile = targets[next.id], !renewing.contains(next.id), !isSigningIn(profile) else { continue }
            let token = UUID()
            automaticChecks[next.id] = token
            accessChecksRunning += 1
            let id = next.id
            let finished: () -> Void = { [weak self] in
                self?.queue.async {
                    // A check that a sign-in took the place of was already counted out.
                    guard let self, self.automaticChecks[id] == token else { return }
                    self.automaticChecks.removeValue(forKey: id)
                    self.accessChecksRunning -= 1; self.drainAccessChecks()
                }
            }
            if document.sources[next.id] != nil { refresh(next.id, manual: true, completion: finished) }
            else if !checkLocal(profile, manual: next.force, completion: finished) { finished() }
        }
    }
    // A sign-in the user starts never waits behind automatic checks: when
    // every job slot is taken, running automatic checks are cancelled and
    // queued again for later.
    private func makeRoomForSignIn() {
        for id in automaticChecks.keys.sorted() where jobs.count >= Self.maximumJobs {
            cancelRefresh(id)
            automaticChecks.removeValue(forKey: id)
            accessChecksRunning -= 1
            if !accessCheckQueue.contains(where: { $0.id == id }) { accessCheckQueue.append((id, true)) }
        }
        if !accessCheckQueue.isEmpty { queue.async { [weak self] in self?.drainAccessChecks() } }
    }
    // While a sign-in is signed in, each of its profiles is checked again
    // once its last check is an hour old. A failed check that may recover on
    // its own (no connection) is retried sooner. A signed-out sign-in is
    // never checked: only a browser sign-in can change its answer.
    fileprivate func checkSignedInProfiles(now: Double = Date().timeIntervalSince1970) {
        guard (try? load()) != nil else { return }
        var due: [String] = []
        for id in automaticCheckTargets().keys.sorted() {
            guard let check = sourceChecks[id] else { due.append(id); continue }
            guard check.state != .checking else { continue }
            let interval: Double
            // Hourly, whatever the credentials' own expiry: console-login
            // credentials last 15 minutes and are renewed by AWS CLI on use.
            switch check.state {
            case .networkUnavailable, .checkFailed: interval = 300
            default: interval = Self.accessRecheckInterval
            }
            if now < check.checkedAt || now - check.checkedAt >= interval { due.append(id) }
        }
        enqueueAccessChecks(due, force: true)
    }

    // Runs the periodic pass as the timer would at `now`. For the fixture
    // flows below, which cannot wait an hour.
    fileprivate func runAccessCheckPass(now: Double) { queue.sync { checkSignedInProfiles(now: now) } }
    // One pass of the file watcher that the 5 second timer runs.
    fileprivate func watchStatusForTesting() { statusWatchQueue.sync { watchStatusMetadata() } }
    fileprivate func failConfigWritesForTesting(_ fails: Bool) { queue.sync { configuration.failsWritesForTesting = fails } }
    // Moves a sign-in's recorded start into the past, for the same reason.
    fileprivate func ageSignInForTesting(_ id: String, by seconds: Double) {
        queue.sync {
            guard var record = document.sessions?[id], let start = record.signedInAt else { return }
            record.signedInAt = start - seconds
            setSession(id, record); try? save()
        }
    }

    // MARK: Profile and sign-in management

    private func requireEditable() throws {
        let editability = configuration.editability()
        guard editability.writable else { throw PeerFailure(editability.issue) }
        guard signInProfile == nil else { throw PeerFailure("Complete or cancel the AWS sign-in in your browser before changing profiles.") }
    }
    // The SSO sign-in with this id: a named session in the configuration, or
    // the legacy start URL its profiles share.
    private func ssoSignIn(_ id: String) throws -> AWSSSOSessionReference? {
        if let named = try configuration.ssoSessions().first(where: { Self.sessionKey($0) == id }) { return named }
        guard let member = sessionGroups(try configuration.discover())[id]?.first,
              let session = configuration.sessionReference(for: member), session.name.isEmpty else { return nil }
        return session
    }
    // Stops sharing a profile from this Mac and restores its managed
    // mappings. Returns false when a mapping could not be restored safely.
    private func removeAccess(_ profile: AWSProfileDescriptor) throws -> Bool {
        if signInProfile == profile.id { cancelSignIn() }
        let previous = document.sources.removeValue(forKey: profile.id)
        do { try save() }
        catch { document.sources[profile.id] = previous; throw error }
        try store.withdraw(profile.id)
        sourceStatus.removeValue(forKey: profile.id)
        sourceChecks.removeValue(forKey: profile.id)
        cancelRefresh(profile.id)
        var complete = true
        for installation in try configuration.installations() where installation.descriptor.id == profile.id {
            do { try configuration.restore(installation) }
            catch { complete = false }
        }
        if signInProfile == nil { say("", attention: false) }
        return complete
    }
    // After the configuration changed, a source keeps publishing under a
    // name that still exists for the same account and role.
    private func resyncSources() {
        guard let discovered = try? configuration.discover() else { return }
        var changed = false
        for (id, source) in document.sources {
            let matches = discovered.filter { $0.id == id }
            guard !matches.isEmpty, !matches.contains(source.descriptor) else { continue }
            cancelRefresh(id)
            document.sources[id]?.descriptor = matches.first { $0.name == source.descriptor.name } ?? matches[0]
            changed = true
        }
        if changed { try? save() }
    }
    private func forget(_ ids: Set<String>) {
        let remaining = Set(((try? configuration.discover()) ?? []).map(\.id))
        for id in ids {
            cancelRefresh(id)
            guard !remaining.contains(id) else { continue }
            if document.sources[id] == nil { sourceChecks.removeValue(forKey: id); sourceStatus.removeValue(forKey: id) }
            // A console login's record is keyed by its profile.
            if document.sessions?[id] != nil { document.sessions?.removeValue(forKey: id) }
        }
        if document.sessions?.isEmpty == true { document.sessions = nil }
        try? save()
    }
    private static let restoreFailure = "A managed profile name for a shared profile could not be restored safely, so nothing was changed. Use Remove from This Mac on that profile, then try again."

    // An edit that makes shared profiles mean something else stops their
    // sharing, as Remove from This Mac does. The edit is first validated
    // without writing, so an edit that cannot succeed (a name in use, a
    // layout that cannot be edited, a configuration that changed) leaves
    // sharing untouched. If the write still fails afterwards, the sharing
    // that was stopped is started again.
    private func stoppingSharing(of ids: [String], validate: () throws -> Void, edit: () throws -> Void) throws {
        try validate()
        var stopped: [SharedAWSLocalSource] = []
        do {
            for id in ids {
                guard let source = document.sources[id] else { continue }
                stopped.append(source)
                guard try removeAccess(source.descriptor) else { throw PeerFailure(Self.restoreFailure) }
            }
            try edit()
        } catch {
            for var source in stopped {
                source.lastAttempt = 0; source.lastExpiry = 0; source.failed = false
                document.sources[source.descriptor.id] = source
            }
            if !stopped.isEmpty {
                try? save()
                let renew = stopped.map { $0.descriptor.id }, generation = signInRenewalGeneration
                queue.async { [weak self] in self?.refreshSignedInSources(renew, generation: generation) }
            }
            throw error
        }
    }

    private func editSignIn(_ id: String, to session: AWSSSOSessionReference, key: String) throws {
        guard let current = try ssoSignIn(id) else { throw PeerFailure("This sign-in is no longer in your AWS configuration.") }
        let members = sessionGroups(try localProfiles())[id] ?? []
        guard try configuration.managedProfiles(using: current).isEmpty else {
            throw PeerFailure("Some profiles of this sign-in use shared access managed by TerminalDB. Remove them from this Mac before editing the sign-in.")
        }
        let repointed = current.startURL != session.startURL || current.region != session.region
        func write(commit: Bool) throws {
            if current.name.isEmpty { try configuration.convertLegacySSO(startURL: current.startURL, region: current.region, to: session, commit: commit) }
            else { try configuration.updateSSOSession(named: current.name, to: session, commit: commit) }
        }
        // A different portal means different accounts, so what this Mac
        // shared from the old one stops.
        try stoppingSharing(of: repointed ? Array(Set(members.map(\.id))).sorted() : [], validate: { try write(commit: false) }, edit: { try write(commit: true) })
        if !repointed { configuration.moveSSOSessionCache(from: current, to: session) }
        if key != id, let record = document.sessions?[id] {
            document.sessions?.removeValue(forKey: id)
            // What was learned about the session's length still applies to
            // the same portal under a new name.
            if !repointed { setSession(key, record) }
        }
        signInStates[key] = signInStates.removeValue(forKey: id)
        forget(Set(members.map(\.id)))
        resyncSources()
    }
    private func deleteSignIn(_ id: String, deleteProfiles: Bool) throws {
        guard let session = try ssoSignIn(id) else { throw PeerFailure("This sign-in is no longer in your AWS configuration.") }
        let configured = try configuration.configuredProfiles()
        let users = configured.filter {
            session.name.isEmpty ? ($0.ssoSessionName.isEmpty && $0.ssoStartURL == session.startURL && $0.ssoRegion == session.region) : $0.ssoSessionName == session.name
        }
        let managed = try configuration.managedProfiles(using: session)
        let count = users.count + managed.count
        guard deleteProfiles || count == 0 else {
            throw PeerFailure("This sign-in still has \(count) \(count == 1 ? "profile" : "profiles"). Delete them too, or remove them first.")
        }
        if let unmanaged = users.first(where: { $0.descriptor == nil }) {
            throw PeerFailure("The profile \(unmanaged.name) uses this sign-in with settings TerminalDB does not manage. Remove it from your AWS configuration file first.")
        }
        let names = users.map(\.name)
        let ids = Set(users.compactMap { $0.descriptor?.id } + managed.map { $0.descriptor.id })
        // A profile keeps its sharing only while another name for the same
        // account and role stays in the configuration.
        let stopping = ids.filter { id in !configured.contains(where: { $0.descriptor?.id == id && !names.contains($0.name) }) }.sorted()
        try stoppingSharing(of: stopping, validate: {
            try configuration.remove(profiles: names, ssoSession: managed.isEmpty && !session.name.isEmpty ? session.name : nil, commit: false)
        }, edit: {
            for installation in try configuration.installations() where managed.contains(where: { $0.targetName == installation.targetName }) {
                try configuration.restore(installation)
            }
            try configuration.remove(profiles: names + managed.map(\.targetName), ssoSession: session.name.isEmpty ? nil : session.name)
        })
        document.sessions?.removeValue(forKey: id)
        signInStates.removeValue(forKey: id)
        forget(ids)
        resyncSources()
    }
    private func updateProfile(id: String, name: String, changes: [String: String]) throws {
        let configured = try configuration.configuredProfiles()
        guard let current = configured.first(where: { $0.name == name })?.descriptor, current.id == id else {
            if try configuration.installations().contains(where: { $0.targetName == name }) {
                throw PeerFailure("This profile uses shared access managed by TerminalDB. Remove it from this Mac before editing it.")
            }
            throw PeerFailure("This profile changed in your AWS configuration. Review it and try again.")
        }
        let changesIdentity = (changes["accountId"].map { $0 != current.accountID } ?? false) || (changes["roleName"].map { $0 != current.roleName } ?? false)
        let alias = configured.contains { $0.name != name && $0.descriptor?.id == id }
        func write(commit: Bool) throws -> AWSProfileDescriptor {
            try configuration.updateProfile(name: name, expectedID: id, newName: changes["name"], region: changes["region"]?.lowercased(),
                                            accountID: changes["accountId"], roleName: changes["roleName"], commit: commit)
        }
        // A profile that comes to mean a different account or role stops
        // sharing what it shared before.
        var written: AWSProfileDescriptor?
        try stoppingSharing(of: changesIdentity && !alias ? [id] : [], validate: { _ = try write(commit: false) }, edit: { written = try write(commit: true) })
        guard let updated = written else { throw PeerFailure("This profile changed in your AWS configuration. Review it and try again.") }
        forget([id])
        resyncSources()
        enqueueAccessChecks([updated.id], force: true)
    }
    private func deleteProfile(id: String, name: String) throws {
        let configured = try configuration.configuredProfiles()
        let managed = try configuration.installations().first { $0.targetName == name && $0.descriptor.id == id }
        guard managed != nil || configured.first(where: { $0.name == name })?.descriptor?.id == id else {
            throw PeerFailure("This profile changed in your AWS configuration. Review it and try again.")
        }
        let alias = configured.contains { $0.name != name && $0.descriptor?.id == id }
        try stoppingSharing(of: alias ? [] : [id], validate: {
            if managed == nil { try configuration.remove(profiles: [name], commit: false) }
        }, edit: {
            if let managed, try configuration.installations().contains(where: { $0.targetName == managed.targetName }) { try configuration.restore(managed) }
            // A restored mapping leaves the profile it replaced, which is the
            // profile being deleted.
            if try configuration.configuredProfiles().contains(where: { $0.name == name }) { try configuration.remove(profiles: [name]) }
        })
        forget([id])
        resyncSources()
    }

    // MARK: Accounts and roles of a sign-in

    // Lists what the signed-in user can access. When the cached access token
    // has expired, it is renewed first with the session's refresh token, the
    // way AWS CLI renews it. (Asking AWS CLI to do it by exporting a profile's
    // credentials does not work: with role credentials cached, the CLI
    // answers from that cache and never touches the SSO token.) Token values
    // stay inside AWSProfileConfiguration and the requests to AWS.
    private func listDirectory(_ session: AWSSSOSessionReference, key: String, refreshed: Bool = false,
                               completion: @escaping (Result<SharedAWSDirectoryRequest.Listing, SharedAWSDirectoryRequest.Failure>) -> Void) {
        let cache = configuration.ssoSessionCacheStatus(for: session, now: Date().addingTimeInterval(60))
        guard cache.readable, cache.accessTokenCurrent else {
            guard !refreshed, cache.readable, cache.hasRefreshToken else { completion(.failure(.signInRequired)); return }
            let token = UUID()
            tokenRefreshes.insert(token)
            SharedAWSTokenRefresh.run(configuration: configuration, session: session, queue: queue) { [weak self] outcome in
                guard let self else { return }
                self.tokenRefreshes.remove(token)
                switch outcome {
                case .refreshed: self.notify(); self.listDirectory(session, key: key, refreshed: true, completion: completion)
                case .signInRequired: completion(.failure(.signInRequired))
                case .network: completion(.failure(.network))
                case .failed: completion(.failure(.failed))
                }
            }
            return
        }
        let configuration = self.configuration
        let request = SharedAWSDirectoryRequest(queue: queue) { operation, nextToken in
            configuration.portalRequest(operation, session: session, nextToken: nextToken, timeout: 10)
        }
        let token = UUID()
        directoryRequests[token] = request
        request.start { [weak self] result in
            self?.directoryRequests.removeValue(forKey: token)
            completion(result)
        }
    }

    private func snapshotCatalog() throws -> [String: Any] {
        let ticket = statusCache.ticket()
        do {
            let result = try catalog()
            _ = statusCache.replace(result, ticket: ticket)
            // Building the catalog can save this service's own records and
            // change which cache files are watched. Neither is a change to
            // report. Files others write keep what the watcher last saw.
            let own = [root.appendingPathComponent("aws-service.json").path, root.appendingPathComponent("shared-aws.json").path]
            statusWatchQueue.async { [weak self] in
                guard let self, let seen = self.watchedMetadata else { return }
                let current = self.statusMetadata()
                var merged: [String: String] = [:]
                for (path, value) in current { merged[path] = own.contains(path) ? value : seen[path] ?? value }
                self.watchedMetadata = merged
            }
            return result
        } catch { statusCache.unavailable(ticket: ticket); throw error }
    }
    private func scheduleStatusRefresh() {
        guard !statusRefreshScheduled else { return }
        statusRefreshScheduled = true
        let delay = max(0.1, 2 - (ProcessInfo.processInfo.systemUptime - lastStatusRefresh))
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.statusRefreshScheduled = false; self.lastStatusRefresh = ProcessInfo.processInfo.systemUptime
            do { try self.load(); _ = try self.snapshotCatalog() }
            catch { self.statusCache.unavailable(ticket: self.statusCache.ticket()) }
            DispatchQueue.main.async { self.changed?() }
        }
    }
    // What the watcher compares: identity, size, times and permissions of
    // the files the status depends on.
    private func statusMetadata() -> [String: String] {
        let config = SharedAccountCodeIdentity.fixture ? root.appendingPathComponent("aws-fixture/config")
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aws/config")
        // A linked configuration changes when the file it leads to does, and
        // whether it can be edited depends on the folders around both.
        let target = config.resolvingSymlinksInPath()
        var paths = [config, config.deletingLastPathComponent(), root.appendingPathComponent("aws-service.json"), root.appendingPathComponent("shared-aws.json")]
        if target.path != config.path { paths += [target, target.deletingLastPathComponent()] }
        var metadata: [String: String] = [:]
        for path in paths + watchedCacheFiles {
            let attributes = try? FileManager.default.attributesOfItem(atPath: path.path)
            let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
            let directory = attributes?[.type] as? FileAttributeType == .typeDirectory
            // A folder's own times change with every file in it. Only who
            // may write to it matters here.
            metadata[path.path] = "\(attributes?[.systemFileNumber] ?? "missing"):\(directory ? 0 : attributes?[.size] ?? 0):\(directory ? 0 : modified)"
                + ":\(attributes?[.posixPermissions] ?? 0):\(attributes?[.ownerAccountID] ?? 0):\(attributes?[.referenceCount] ?? 0)"
        }
        return metadata
    }
    private func watchStatusMetadata() {
        let metadata = statusMetadata()
        guard metadata != watchedMetadata else { return }
        watchedMetadata = metadata; statusCache.invalidate()
        queue.async { [weak self] in self?.scheduleStatusRefresh() }
    }
    private func notify() {
        // What this service just wrote is not news to the watcher. Without
        // this, its next pass would mark the status stale again seconds
        // after a reply that already carried the rebuilt status.
        statusWatchQueue.sync { watchedMetadata = statusMetadata() }
        statusCache.invalidate(); scheduleStatusRefresh()
        DispatchQueue.main.async { self.changed?() }
    }

    private func refreshEligible(manual: Bool = false) {
        do {
            try load()
            for id in document.sources.keys.sorted(by: { (document.sources[$0]?.lastAttempt ?? 0) < (document.sources[$1]?.lastAttempt ?? 0) }) { refresh(id, manual: manual) }
        } catch { /* The native catalog reports recoverable configuration failures. */ }
    }
    private func refresh(_ id: String, manual: Bool, completion: (() -> Void)? = nil) {
        guard let source = document.sources[id], !renewing.contains(id), !isSigningIn(source.descriptor), jobs.count < 4 else { completion?(); return }
        let now = Date().timeIntervalSince1970
        guard manual || source.lastExpiry <= now + 300 else { completion?(); return }
        guard manual || !source.failed || now < source.lastAttempt || now - source.lastAttempt >= 300 else { completion?(); return }
        document.sources[id]?.lastAttempt = now
        try? save()
        performCheck(source.descriptor, publish: true, completion: completion)
    }
    // An ordinary local profile can be checked without enrolling it, creating
    // a provider mapping, publishing access, or starting a browser sign-in.
    // First-open callers reuse recent outcomes before consuming a CLI job slot.
    private func checkLocal(_ profile: AWSProfileDescriptor, manual: Bool, receiving: Bool = false, completion: (() -> Void)? = nil) -> Bool {
        let now = Date().timeIntervalSince1970
        if !manual, let previous = sourceChecks[profile.id], previous.checkedAt <= now {
            let ttl: Double = previous.state == .ready ? 60 : 300
            if now - previous.checkedAt < ttl { completion?(); return true }
        }
        if renewing.contains(profile.id) { completion?(); return true }
        guard !isSigningIn(profile), jobs.count < 4 else { return false }
        if sourceChecks.count >= 256,
           let oldest = sourceChecks.filter({ document.sources[$0.key] == nil && !renewing.contains($0.key) }).min(by: { $0.value.checkedAt < $1.value.checkedAt })?.key {
            sourceChecks.removeValue(forKey: oldest)
        }
        if receiving { performReceiverCheck(profile); completion?() }
        else { performCheck(profile, publish: false, completion: completion) }
        return true
    }
    private func pruneChecks(keeping ids: Set<String>) {
        sourceChecks = sourceChecks.filter { ids.contains($0.key) || renewing.contains($0.key) }
    }
    private func performReceiverCheck(_ profile: AWSProfileDescriptor) {
        let id = profile.id
        renewing.insert(id)
        let knownExpiry = (try? store.catalog().first { $0["profileId"] as? String == id }?["expires"] as? Double) ?? sourceChecks[id]?.expiresAt
        sourceChecks[id] = SharedAWSAccessCheck(state: .checking, checkedAt: Date().timeIntervalSince1970, expiresAt: knownExpiry)
        notify()
        let credentials: AWSRoleCredentials
        do { credentials = try store.credentials(forProfile: id) }
        catch { finishRefresh(id, expiry: nil, needsSharedRenewal: true); return }
        do {
            let config = root.appendingPathComponent("aws-access-check.config")
            // This STS request uses only the received copy. It must never fall
            // through to a preserved native SSO profile or browser-login cache.
            try Data().write(to: config, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
            verifyAndPublish(profile, credentials: credentials, executable: try SharedAWSCLI.executable(root: root),
                             config: config, publish: false, receiving: true, completion: nil)
        } catch { finishRefresh(id, expiry: nil) }
    }
    private func performCheck(_ profile: AWSProfileDescriptor, publish: Bool, completion: (() -> Void)? = nil) {
        let id = profile.id
        renewing.insert(id)
        sourceChecks[id] = SharedAWSAccessCheck(state: .checking, checkedAt: Date().timeIntervalSince1970,
                                                expiresAt: sourceChecks[id]?.expiresAt)
        if publish { sourceStatus[id] = SharedAWSCheckState.checking.status }
        notify()
        do {
            let config = try configuration.prepareBackingConfig(profile)
            let executable = try SharedAWSCLI.executable(root: root)
            let environment = try SharedAWSCLI.environment(root: root, config: config)
            let key = "refresh:" + id
            let command = SharedAWSCommand(queue: queue); jobs[key] = command
            try command.start(executable: executable,
                              arguments: ["configure", "export-credentials", "--profile", profile.name, "--format", "process", "--no-cli-pager", "--cli-connect-timeout", "5", "--cli-read-timeout", "10"],
                                      environment: environment, timeout: 25, capture: true) { [weak self, weak command] result in
                guard let self else { return }
                guard let command, self.jobs[key] === command else { completion?(); return }
                self.jobs.removeValue(forKey: key)
                do {
                    var data = try result.get()
                    defer { data.resetBytes(in: 0..<data.count) }
                    guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw PeerFailure("AWS returned an invalid credential response.") }
                    let credentials = try AWSRoleCredentials(process: value)
                    try credentials.validate(now: Date().timeIntervalSince1970, syntheticOnly: SharedAccountCodeIdentity.fixture)
                    self.verifyAndPublish(profile, credentials: credentials, executable: executable, config: config, publish: publish, completion: completion)
                } catch {
                    guard let failure = error as? SharedAWSCommandFailure, failure.requiresReachabilityProbe else {
                        self.finishRefresh(id, expiry: nil, failure: (error as? SharedAWSCommandFailure)?.state ?? .checkFailed, profile: profile); completion?(); return
                    }
                    self.resolveAmbiguousRefresh(profile, failure) { state in
                        if let state { self.finishRefresh(id, expiry: nil, failure: state, profile: profile) }
                        completion?()
                    }
                }
            }
        } catch { jobs.removeValue(forKey: "refresh:" + id); finishRefresh(id, expiry: nil, failure: (error as? SharedAWSCommandFailure)?.state ?? .checkFailed, profile: profile); completion?() }
    }
    // Resolves a bare "token has expired and refresh failed" by probing the
    // session's OIDC endpoint. A nil state means the check was cancelled or
    // superseded while the probe ran and must not report.
    private func resolveAmbiguousRefresh(_ profile: AWSProfileDescriptor, _ failure: SharedAWSCommandFailure,
                                         completion: @escaping (SharedAWSCheckState?) -> Void) {
        let token = UUID()
        pendingProbes[profile.id] = token
        SharedAWSReachability.probe(region: profile.ssoRegion, root: root, queue: queue) { [weak self] reachable in
            guard let self, self.pendingProbes[profile.id] == token else { completion(nil); return }
            self.pendingProbes.removeValue(forKey: profile.id)
            completion(failure.resolved(reachable: reachable))
        }
    }
    private func verifyAndPublish(_ profile: AWSProfileDescriptor, credentials: AWSRoleCredentials, executable: URL,
                                  config: URL, publish: Bool, receiving: Bool = false, completion: (() -> Void)?) {
        do {
            let key = "refresh:" + profile.id
            let environment = try SharedAWSCLI.environment(root: root, config: config, credentials: credentials,
                                                          region: profile.region.isEmpty ? profile.ssoRegion : profile.region)
            let command = SharedAWSCommand(queue: queue); jobs[key] = command
            try command.start(executable: executable,
                              arguments: ["sts", "get-caller-identity", "--output", "json", "--no-cli-pager", "--cli-connect-timeout", "5", "--cli-read-timeout", "10"],
                              environment: environment, timeout: 20, capture: true) { [weak self, weak command] result in
                guard let self else { return }
                guard let command, self.jobs[key] === command else { completion?(); return }
                self.jobs.removeValue(forKey: key)
                do {
                    if publish {
                        guard self.document.sources[profile.id]?.descriptor == profile else { throw PeerFailure("The AWS source selection changed.") }
                    } else if receiving {
                        guard self.document.sources[profile.id] == nil,
                              try self.configuration.installations().contains(where: { $0.descriptor.id == profile.id }) else {
                            throw PeerFailure("The receiving AWS profile changed.")
                        }
                    } else {
                        guard self.document.sources[profile.id] == nil,
                              try self.configuration.discover().contains(where: { $0 == profile }),
                              try !self.configuration.installations().contains(where: { $0.descriptor.id == profile.id }) else {
                            throw PeerFailure("The local AWS profile changed.")
                        }
                    }
                    var data = try result.get()
                    defer { data.resetBytes(in: 0..<data.count) }
                    guard let identity = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw PeerFailure("AWS returned an invalid account identity.") }
                    let arn = try SharedAWSPrincipal.verify(identity, profile: profile)
                    if publish {
                        _ = try self.store.publish(profile: profile, principalARN: arn, credentials: credentials,
                                                   sourceName: PeerProtocol.displayName(Host.current().localizedName ?? "This Mac"))
                    }
                    self.finishRefresh(profile.id, expiry: credentials.expiration)
                } catch {
                    // STS runs with issued role credentials, never an SSO
                    // token, so an ambiguous refresh message is not sign-in.
                    let failure = error as? SharedAWSCommandFailure
                    let outcome = failure.map { $0.requiresReachabilityProbe ? .checkFailed : $0.state } ?? .checkFailed
                    self.finishRefresh(profile.id, expiry: nil, failure: receiving && outcome == .signInRequired ? .checkFailed : outcome,
                                       profile: receiving ? nil : profile)
                }
                completion?()
            }
        } catch { jobs.removeValue(forKey: "refresh:" + profile.id); finishRefresh(profile.id, expiry: nil, failure: (error as? SharedAWSCommandFailure)?.state ?? .checkFailed); completion?() }
    }
    private func finishRefresh(_ id: String, expiry: Double?, failure: SharedAWSCheckState = .checkFailed,
                               needsSharedRenewal: Bool = false, profile: AWSProfileDescriptor? = nil) {
        renewing.remove(id)
        let state: SharedAWSCheckState = expiry == nil ? failure : .ready
        sourceChecks[id] = SharedAWSAccessCheck(state: state, checkedAt: Date().timeIntervalSince1970,
                                                expiresAt: expiry ?? sourceChecks[id]?.expiresAt,
                                                needsSharedRenewal: needsSharedRenewal)
        // A confirmed sign-in requirement on a local SSO profile is the only
        // evidence this Mac gets that its Identity Center session ended.
        if state == .signInRequired, let profile {
            if profile.kind == "sso" { recordSessionEnd(profile) } else { recordLoginEnd(profile) }
        }
        guard document.sources[id] != nil else { notify(); return }
        document.sources[id]?.failed = expiry == nil
        if let expiry { document.sources[id]?.lastExpiry = expiry }
        sourceStatus[id] = state.status
        try? save(); notify()
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refreshEligible() }
    }
}

@objc public final class TDBSharedAWS: NSObject {
    @objc public static var launcherPath: String {
        if Bundle.main.bundleIdentifier == "com.terminaldb.session-host" { return Bundle.main.executablePath ?? "" }
        var app = Bundle.main.bundleURL
        if app.lastPathComponent == "TerminalDBPeerAgent.app" { for _ in 0..<4 { app.deleteLastPathComponent() } }
        return app.appendingPathComponent("Contents/Library/LoginItems/TerminalDBSessionHost.app/Contents/MacOS/TerminalDBSessionHost").path
    }
    // This mode runs before AppKit. stdout belongs exclusively to AWS's
    // documented credential_process protocol; diagnostics are fixed text.
    @objc public static func runLauncherIfRequested() -> Int32 {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.count > 1, arguments[1] == "--aws-credentials" else { return -1 }
        guard arguments.count == 3, arguments[2].count == 64, arguments[2].allSatisfy(\.isHexDigit) else { return 64 }
        do {
            let response = try SharedAWSCredentialRPC.request(profileID: arguments[2])
            guard let payload = response["credentials"] as? [String: Any] else { throw PeerFailure("AWS credentials are unavailable.") }
            let credential = try AWSRoleCredentials(process: payload)
            let output = try JSONSerialization.data(withJSONObject: credential.processOutput(), options: [.sortedKeys]) + Data([10])
            _ = signal(SIGPIPE, SIG_IGN)
            var written = 0
            try output.withUnsafeBytes { bytes in
                while written < bytes.count {
                    let count = Darwin.write(STDOUT_FILENO, bytes.baseAddress!.advanced(by: written), bytes.count - written)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw PeerFailure("The AWS consumer disconnected.") }
                    written += count
                }
            }
            return 0
        } catch {
            fputs("TerminalDB: AWS credentials are unavailable or expired. Open AWS Access, reconnect your LAN or VPN, or sign in on this Mac.\n", stderr)
            return 1
        }
    }
}

private enum SharedAWSCredentialRPC {
    static func request(profileID: String) throws -> [String: Any] {
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw PeerFailure("The AWS credential service is unavailable.") }
        defer { Darwin.close(descriptor) }
        let deadline = ProcessInfo.processInfo.systemUptime + 50
        guard fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK) == 0 else {
            throw PeerFailure("The AWS credential service is unavailable.")
        }
        var noSignal: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(PeerPaths.file("host.sock").path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw PeerFailure("The AWS credential service is unavailable.") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if connected != 0 {
            guard errno == EINPROGRESS else { throw PeerFailure("The AWS credential service is unavailable.") }
            try wait(descriptor, events: Int16(POLLOUT), deadline: deadline)
            var error: Int32 = 0; var length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else {
                throw PeerFailure("The AWS credential service is unavailable.")
            }
        }
        let secret = try Data(contentsOf: PeerPaths.file("host.secret"))
        guard secret.count <= 4096, let key = String(data: secret, encoding: .utf8) else { throw PeerFailure("The AWS credential service is unavailable.") }
        try send(["type": "hello", "version": PeerProtocol.version, "clientId": UUID().uuidString, "secret": key], descriptor: descriptor, deadline: deadline)
        guard try read(descriptor, deadline: deadline)["type"] as? String == "ready" else { throw PeerFailure("The AWS credential service is unavailable.") }
        let id = UUID().uuidString
        try send(["type": "request", "requestId": id, "operation": "aws.credentials", "profileId": profileID], descriptor: descriptor, deadline: deadline)
        for _ in 0..<16 {
            let response = try read(descriptor, deadline: deadline)
            if response["requestId"] as? String == id { return response }
        }
        throw PeerFailure("The AWS credential service is unavailable.")
    }
    private static func wait(_ descriptor: Int32, events: Int16, deadline: Double) throws {
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw PeerFailure("The AWS credential service did not finish in time.") }
            var fd = pollfd(fd: descriptor, events: events, revents: 0)
            let ready = poll(&fd, 1, Int32(min(50_000, ceil(remaining * 1000))))
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0, fd.revents & events != 0 else { throw PeerFailure("The AWS credential service is unavailable.") }
            return
        }
    }
    private static func send(_ value: [String: Any], descriptor: Int32, deadline: Double) throws {
        var body = try JSONSerialization.data(withJSONObject: value)
        guard body.count <= 16_384 else { throw PeerFailure("The AWS credential request is invalid.") }
        var length = UInt32(body.count).bigEndian
        var frame = Data(bytes: &length, count: 4); frame.append(body)
        defer { body.resetBytes(in: 0..<body.count) }
        var offset = 0
        try frame.withUnsafeBytes { bytes in
            while offset < bytes.count {
                try wait(descriptor, events: Int16(POLLOUT), deadline: deadline)
                let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && [EINTR, EAGAIN, EWOULDBLOCK].contains(errno) { continue }
                guard count > 0 else { throw PeerFailure("The AWS credential service is unavailable.") }
                offset += count
            }
        }
    }
    private static func read(_ descriptor: Int32, deadline: Double) throws -> [String: Any] {
        func exact(_ length: Int) throws -> Data {
            var result = Data(count: length), offset = 0
            try result.withUnsafeMutableBytes { bytes in
                while offset < bytes.count {
                    try wait(descriptor, events: Int16(POLLIN), deadline: deadline)
                    let count = Darwin.read(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                    if count < 0 && [EINTR, EAGAIN, EWOULDBLOCK].contains(errno) { continue }
                    guard count > 0 else { throw PeerFailure("The AWS credential service is unavailable.") }
                    offset += count
                }
            }
            return result
        }
        let length = try exact(4).reduce(0) { ($0 << 8) | Int($1) }
        guard length > 1, length <= 65_536 else { throw PeerFailure("The AWS credential response is invalid.") }
        var bytes = try exact(length)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        guard let result = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw PeerFailure("The AWS credential response is invalid.")
        }
        return result
    }
}

// Exercises the provider boundary using temporary files and synthetic process
// data. No AWS service, user configuration, Keychain or browser is involved.
enum SharedAWSServiceTests {
    static func run(root: URL) throws -> Int {
        var checks = try SharedAWSChecksTests.run() + AWSStatusTests.run() + SharedAWSDirectoryTests.run()
        func check(_ result: @autoclosure () throws -> Bool) throws {
            guard try result() else { throw PeerFailure("An AWS provider boundary regression failed after \(checks) checks.") }
            checks += 1
        }
        func rejected(_ action: () throws -> Void) -> Bool { do { try action(); return false } catch { return true } }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let profile = AWSProfileDescriptor(name: "Synthetic AWS", kind: "sso", region: "us-east-1", ssoStartURL: "https://example.awsapps.com/start", ssoRegion: "us-east-1", accountID: "123456789012", roleName: "ReadOnly", ssoSessionName: "synthetic")
        let arn = "arn:aws:sts::123456789012:assumed-role/AWSReservedSSO_ReadOnly_0123456789abcdef/synthetic"
        try check(try SharedAWSPrincipal.verify(["Account": "123456789012", "Arn": arn], profile: profile) == arn)
        try check(rejected { _ = try SharedAWSPrincipal.verify(["Account": "210987654321", "Arn": arn], profile: profile) })
        try check(rejected { _ = try SharedAWSPrincipal.verify(["Account": "123456789012", "Arn": "arn:aws:sts::123456789012:assumed-role/AWSReservedSSO_Admin_0123456789abcdef/synthetic"], profile: profile) })
        try check(rejected { _ = try SharedAWSPrincipal.verify(["Account": "123456789012", "Arn": "arn:aws:sts::123456789012:assumed-role/ReadOnly/synthetic"], profile: profile) })
        try check(rejected { _ = try SharedAWSPrincipal.verify(["Account": "123456789012", "Arn": "arn:aws:iam::123456789012:user/synthetic"], profile: profile) })
        let login = AWSProfileDescriptor(name: "Synthetic Login", kind: "login", region: "us-east-1", accountID: "123456789012", loginSession: "arn:aws:iam::123456789012:role/path/Example")
        let loginARN = "arn:aws:sts::123456789012:assumed-role/Example/synthetic"
        try check(try SharedAWSPrincipal.verify(["Account": "123456789012", "Arn": loginARN], profile: login) == loginARN)
        try check(rejected { _ = try SharedAWSPrincipal.verify(["Account": "123456789012", "Arn": "arn:aws:sts::123456789012:assumed-role/Other/synthetic"], profile: login) })
        let previous = ProcessInfo.processInfo.environment["AWS_ENDPOINT_URL"]
        setenv("AWS_ENDPOINT_URL", "https://example.invalid", 1)
        defer { if let previous { setenv("AWS_ENDPOINT_URL", previous, 1) } else { unsetenv("AWS_ENDPOINT_URL") } }
        let environment = try SharedAWSCLI.environment(root: root, config: root.appendingPathComponent("empty.config"))
        try check(environment["AWS_ENDPOINT_URL"] == nil)
        try check(environment["AWS_ACCESS_KEY_ID"] == nil && environment["AWS_SECRET_ACCESS_KEY"] == nil && environment["AWS_SESSION_TOKEN"] == nil)
        try check(environment["AWS_PROFILE"] == nil && environment["PYTHONPATH"] == nil && environment["DYLD_INSERT_LIBRARIES"] == nil)
        try check(environment["AWS_EC2_METADATA_DISABLED"] == "true" && environment["AWS_CLI_AUTO_PROMPT"] == "off")
        try check(try Data(contentsOf: root.appendingPathComponent("aws-empty-credentials")).isEmpty)
        let fixture = AWSRoleCredentials(accessKeyId: "tdb-test-access-key", secretAccessKey: "tdb-test-secret-key", sessionToken: "tdb-test-session-token", expiration: Date().addingTimeInterval(600).timeIntervalSince1970)
        let scoped = try SharedAWSCLI.environment(root: root, config: root.appendingPathComponent("empty.config"), credentials: fixture, region: "us-east-1")
        try check(scoped["AWS_ACCESS_KEY_ID"] == fixture.accessKeyId && scoped["AWS_DEFAULT_REGION"] == "us-east-1")
        let runner = root.appendingPathComponent("synthetic-process")
        func process(_ script: String, timeout: Double = 3, expectSuccess: Bool,
                     failureState: SharedAWSCheckState = .checkFailed) throws -> Bool {
            try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: runner, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runner.path)
            let queue = DispatchQueue(label: "com.terminaldb.aws.boundary-test")
            let command = SharedAWSCommand(queue: queue)
            let complete = DispatchSemaphore(value: 0)
            final class ResultBox { var succeeded = false }
            let result = ResultBox()
            queue.async {
                do {
                    try command.start(executable: runner, arguments: [], environment: ["PATH": "/usr/bin:/bin"], timeout: timeout, capture: true) { response in
                        switch response {
                        case .success: result.succeeded = expectSuccess
                        case .failure(let error): result.succeeded = !expectSuccess && (error as? SharedAWSCommandFailure)?.state == failureState
                        }
                        complete.signal()
                    }
                } catch { result.succeeded = !expectSuccess; complete.signal() }
            }
            guard complete.wait(timeout: .now() + 5) == .success else { queue.async { command.cancel() }; return false }
            return result.succeeded
        }
        try check(try process("printf '%s' 'synthetic response'", expectSuccess: true))
        try check(try process("exit 1", expectSuccess: false))
        try check(try process("/usr/bin/yes synthetic | /usr/bin/head -c 70000", expectSuccess: false))
        try check(try process("/bin/sleep 2", timeout: 0.05, expectSuccess: false, failureState: .networkUnavailable))
        try check(try process("printf '%s' \"Your session has expired or credentials have changed. Please reauthenticate using 'aws login'.\" >&2; exit 1", expectSuccess: false, failureState: .signInRequired))
        try check(try process("printf '%s' 'Could not connect to the endpoint URL: synthetic' >&2; exit 1", expectSuccess: false, failureState: .networkUnavailable))
        try check(try process("printf '%s' 'AccessDeniedException' >&2; exit 1", expectSuccess: false, failureState: .accessDenied))
        try check(try process("/usr/bin/yes synthetic | /usr/bin/head -c 20000 >&2; exit 1", expectSuccess: false))
        checks += try flow(root: root.appendingPathComponent("flow"))
        return checks
    }

    private static func flow(root: URL) throws -> Int {
        let variables = ["TERMINALDB_PEER_QA", "TERMINALDB_PEER_EPHEMERAL_IDENTITY", "TERMINALDB_PEER_STATE_DIR", "TERMINALDB_AWS_QA_EXECUTABLE"]
        let previous = ProcessInfo.processInfo.environment
        defer {
            for key in variables {
                if let value = previous[key] { setenv(key, value, 1) } else { unsetenv(key) }
            }
        }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("aws-fixture"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fake = root.appendingPathComponent("aws")
        setenv("TERMINALDB_PEER_QA", "1", 1); setenv("TERMINALDB_PEER_EPHEMERAL_IDENTITY", "1", 1)
        setenv("TERMINALDB_PEER_STATE_DIR", root.path, 1); setenv("TERMINALDB_AWS_QA_EXECUTABLE", fake.path, 1)
        let program = """
        #!/usr/bin/python3
        import sys,json,datetime,os,time,configparser,hashlib,fcntl
        from pathlib import Path
        args=sys.argv[1:]
        # A HOME other than the fixture root is a restart sandbox. Record what
        # it holds, mimic botocore's in-place token refresh and AWS CLI's
        # global sso logout, and never touch the fixture's real HOME.
        control=Path(sys.argv[0]).resolve().parent
        home=Path(os.environ['HOME']).resolve()
        if home!=control:
            cache=home/'.aws/sso/cache'
            def record(entry):
                with (control/'restart-calls.jsonl').open('a') as output: output.write(json.dumps(entry)+'\\n')
            record({'operation':' '.join(args[:2]),'home':str(home),'files':sorted(p.name for p in cache.iterdir()) if cache.exists() else []})
            if args[:2]==['configure','export-credentials']:
                if (control/'restart-delay').exists():
                    (control/'restart-started').write_text('ready'); time.sleep(5)
                if (control/'restart-refresh-fail').exists():
                    print('aws: [ERROR]: Error when retrieving token from sso: Token has expired and refresh failed',file=sys.stderr);sys.exit(255)
                for token in cache.iterdir():
                    value=json.loads(token.read_text()); value['accessToken']='tdb-test-refreshed-token'
                    value['expiresAt']=(datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(hours=1)).strftime('%Y-%m-%dT%H:%M:%SZ')
                    token.write_text(json.dumps(value))
                print(json.dumps({'Version':1,'AccessKeyId':'tdb-test-sandbox-key','SecretAccessKey':'tdb-test-sandbox-secret','SessionToken':'tdb-test-sandbox-session','Expiration':(datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(minutes=10)).isoformat()}))
                sys.exit(0)
            if args[:2]==['sso','logout']:
                if (control/'restart-logout-fail').exists(): sys.exit(255)
                record({'operation':'logout-api','refreshed':[json.loads(p.read_text()).get('accessToken')=='tdb-test-refreshed-token' for p in cache.iterdir()] if cache.exists() else []})
                for p in (list(cache.iterdir()) if cache.exists() else []): p.unlink()
                roles=home/'.aws/cli/cache'
                for p in (list(roles.iterdir()) if roles.exists() else []): p.unlink()
                sys.exit(0)
            sys.exit(1)
        mode=(Path(os.environ['HOME'])/'check-failure').read_text().strip() if (Path(os.environ['HOME'])/'check-failure').exists() else ''
        if args[:2]==['configure','export-credentials']:
            messages={
                'refresh': 'aws: [ERROR]: Error when retrieving token from sso: Token has expired and refresh failed',
                'auth': 'The SSO session associated with this profile has expired or is otherwise invalid. To refresh this SSO session run aws sso login with the corresponding profile.',
                'network': 'Token has expired and refresh failed: Could not connect to the endpoint URL: synthetic',
                'denied': 'An error occurred (AccessDeniedException) when calling GetRoleCredentials',
                'config': 'Synthetic configuration is unavailable; tdb-test-private-diagnostic'
            }
            if mode in messages:
                print(messages[mode],file=sys.stderr);sys.exit(1)
        if (Path(os.environ['HOME'])/'capture-config').exists():
            profile=args[args.index('--profile')+1] if '--profile' in args else ''
            call={'operation':args[0], 'profile':profile, 'session':args[args.index('--sso-session')+1] if '--sso-session' in args else '', 'config':Path(os.environ['AWS_CONFIG_FILE']).read_text()}
            with (Path(os.environ['HOME'])/'fixture-calls.jsonl').open('a') as output: output.write(json.dumps(call)+'\\n')
        if args[:2]==['configure','export-credentials']:
            if (Path(os.environ['HOME'])/'export-delay').exists():
                (Path(os.environ['HOME'])/'export-started').write_text('ready')
                delay=(Path(os.environ['HOME'])/'export-delay').read_text().strip()
                time.sleep(float(delay) if delay else 8)
            generation=('-'+(Path(os.environ['HOME'])/'generation').read_text()) if (Path(os.environ['HOME'])/'generation').exists() else ''
            expiry=Path(os.environ['HOME'])/('expiration'+generation)
            # Parallel role exports share one stable, fully written expiry per generation.
            with (Path(os.environ['HOME'])/'expiration.lock').open('a') as lock:
                fcntl.flock(lock.fileno(),fcntl.LOCK_EX)
                if not expiry.exists(): expiry.write_text((datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(minutes=10)).isoformat())
                expiration=expiry.read_text()
            print(json.dumps({'Version':1,'AccessKeyId':'tdb-test-access-key'+generation,'SecretAccessKey':'tdb-test-secret-key'+generation,'SessionToken':'tdb-test-session-token'+generation,'Expiration':expiration}))
        elif args[:2]==['sts','get-caller-identity']:
            if mode=='sts-denied': print('AccessDeniedException',file=sys.stderr);sys.exit(1)
            if mode=='sts-auth': print("Your session has expired or credentials have changed. Please reauthenticate using 'aws login'.",file=sys.stderr);sys.exit(1)
            if os.environ.get('AWS_ACCESS_KEY_ID','').startswith('tdb-test-other'):
                account='123456789012';role='ReadOnly'
            else:
                config=configparser.RawConfigParser(); config.read(os.environ['AWS_CONFIG_FILE'])
                section=next(s for s in config.sections() if s.startswith('profile ') or s=='default')
                if config.has_option(section,'login_session'):
                    session=config.get(section,'login_session')
                    print(json.dumps({'Account':session.split(':')[4],'Arn':session})); sys.exit(0)
                account=config.get(section,'sso_account_id'); role=config.get(section,'sso_role_name')
            if mode=='identity': account='210987654321'
            print(json.dumps({'Account':account,'Arn':'arn:aws:sts::'+account+':assumed-role/AWSReservedSSO_'+role+'_0123456789abcdef/synthetic'}))
        elif args[:2]==['sso','login']:
            if (Path(os.environ['HOME'])/'signin-delay').exists():
                (Path(os.environ['HOME'])/'signin-started').write_text('ready')
                time.sleep(0.8)
            if (Path(os.environ['HOME'])/'signin-fail').exists(): sys.exit(int((Path(os.environ['HOME'])/'signin-fail').read_text().strip() or '1'))
            if '--sso-session' in args:
                session=args[args.index('--sso-session')+1]
                config=configparser.RawConfigParser(); config.read(os.environ['AWS_CONFIG_FILE'])
                section='sso-session '+session
                cache=Path(os.environ['HOME'])/'.aws/sso/cache'; cache.mkdir(parents=True,exist_ok=True)
                token=cache/(hashlib.sha1(session.encode()).hexdigest()+'.json')
                token.write_text(json.dumps({'accessToken':'tdb-test-sso-token','refreshToken':'tdb-test-refresh-token','startUrl':config.get(section,'sso_start_url'),'region':config.get(section,'sso_region'),'expiresAt':(datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(hours=1)).strftime('%Y-%m-%dT%H:%M:%SZ')}))
                token.chmod(0o600)
        elif args[:1]==['login']:
            # Mimics `aws login`: records the signed-in identity in the profile
            # it was asked to sign in and caches refreshable credentials.
            if (Path(os.environ['HOME'])/'signin-delay').exists():
                (Path(os.environ['HOME'])/'signin-started').write_text('ready')
                time.sleep(0.8)
            if (Path(os.environ['HOME'])/'signin-fail').exists(): sys.exit(int((Path(os.environ['HOME'])/'signin-fail').read_text().strip() or '1'))
            name=args[args.index('--profile')+1]
            header='[default]' if name=='default' else '[profile '+name+']'
            path=Path(os.environ['AWS_CONFIG_FILE'])
            existing=configparser.RawConfigParser(); existing.read(path)
            section=header[1:-1]
            identity=existing.get(section,'login_session') if existing.has_option(section,'login_session') else 'arn:aws:iam::123456789012:user/synthetic-console'
            output=[];inside=False;written=False
            for line in path.read_text().splitlines():
                if line.startswith('['):
                    if inside and not written: output.append('login_session = '+identity); written=True
                    inside=line.strip()==header
                if inside and line.startswith('login_session'): line='login_session = '+identity; written=True
                output.append(line)
            if inside and not written: output.append('login_session = '+identity)
            path.write_text('\\n'.join(output)+'\\n')
            cache=Path(os.environ['HOME'])/'.aws/login/cache'; cache.mkdir(parents=True,exist_ok=True)
            token=cache/(hashlib.sha256(identity.encode()).hexdigest()+'.json')
            token.write_text(json.dumps({'accessToken':{'accessKeyId':'tdb-test-login-key','secretAccessKey':'tdb-test-login-secret','sessionToken':'tdb-test-login-session','accountId':identity.split(':')[4],'expiresAt':(datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(minutes=15)).strftime('%Y-%m-%dT%H:%M:%SZ')},'tokenType':'aws_sigv4','clientId':'tdb-test-login-client','refreshToken':'tdb-test-login-refresh','idToken':'tdb-test-login-id-token','dpopKey':'tdb-test-login-dpop'}))
            token.chmod(0o600)
        else: sys.exit(1)
        """
        try Data(program.utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let config = root.appendingPathComponent("aws-fixture/config")
        let original = Data("[profile test]\nsso_start_url = https://example.awsapps.com/start\nsso_region = us-east-1\nsso_account_id = 123456789012\nsso_role_name = ReadOnly\n\n[profile static-fixture]\naws_access_key_id = tdb-test-static-access\naws_secret_access_key = tdb-test-static-secret\n".utf8)
        try original.write(to: config)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        let service = SharedAWSService(root: root)
        func request(_ operation: String, _ payload: [String: Any] = [:], authenticate: Bool = false) throws -> [String: Any] {
            var response: [String: Any]?
            service.handle(operation, payload: payload, authenticate: authenticate) { response = $0 }
            let deadline = Date().addingTimeInterval(10)
            while response == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            guard let response else { throw PeerFailure("The synthetic AWS service did not finish.") }
            return response
        }
        var count = 0
        func check(_ result: @autoclosure () throws -> Bool, line: UInt = #line) throws {
            guard try result() else { throw PeerFailure("An AWS service flow regression failed after \(count) checks at source line \(line).") }; count += 1
        }
        let before = try request("aws.catalog")
        guard let descriptor = (before["profiles"] as? [[String: Any]])?.first,
              let id = descriptor["id"] as? String else { throw PeerFailure("The synthetic AWS profile was not discovered.") }
        // Queue-time authorization, rather than receipt-time UI state, fences
        // an AWS mutation. Status must still respond while that queue is held.
        let authorizationEntered = DispatchSemaphore(value: 0), releaseAuthorization = DispatchSemaphore(value: 0)
        var fencedReply: [String: Any]?
        service.handle("aws.source.enable", payload: ["profileId": id], queuedAuthorization: {
            authorizationEntered.signal(); _ = releaseAuthorization.wait(timeout: .now() + 3); return false
        }) { fencedReply = $0 }
        try check(authorizationEntered.wait(timeout: .now() + 2) == .success)
        let independentStatus = service.status()
        try check(independentStatus["catalog"] is [String: Any] && fencedReply == nil)
        releaseAuthorization.signal()
        let fenceDeadline = Date().addingTimeInterval(5)
        while fencedReply == nil && Date() < fenceDeadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        try check(fencedReply?["code"] as? String == "control-required")
        try check((try request("aws.catalog")["sources"] as? [String])?.isEmpty == true)
        try check(try Data(contentsOf: config) == original)
        func waitCheck(_ id: String, _ expected: String, line: UInt = #line) throws -> [String: Any] {
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline {
                let catalog = try request("aws.catalog")
                if (catalog["sourceChecks"] as? [String: [String: Any]])?[id]?["state"] as? String == expected { return catalog }
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            throw PeerFailure("A synthetic AWS check did not reach its expected safe outcome (source line \(line)).")
        }
        // Checking native access is not permission to enroll or publish it.
        try Data().write(to: root.appendingPathComponent("capture-config"))
        try check(try request("aws.check", ["profileId": id], authenticate: true)["error"] != nil)
        try check(try request("aws.check", ["profileId": id])["accepted"] as? Bool == true)
        let checkedLocal = try waitCheck(id, "ready")
        let localCheck = (checkedLocal["sourceChecks"] as! [String: [String: Any]])[id]!
        let localExpiry = localCheck["expiresAt"] as! Double
        try check(localExpiry > Date().timeIntervalSince1970)
        try check((checkedLocal["sources"] as? [String])?.isEmpty == true)
        try check((checkedLocal["accounts"] as? [[String: Any]])?.isEmpty == true)
        try check((checkedLocal["installed"] as? [[String: Any]])?.isEmpty == true)
        try check(try request("aws.credentials", ["profileId": id])["credentials"] == nil)
        try check(try Data(contentsOf: config) == original)
        let callPath = root.appendingPathComponent("fixture-calls.jsonl")
        let priorCalls = try Data(contentsOf: callPath)
        try check(try request("aws.check", ["profileId": id])["accepted"] as? Bool == true)
        try check(try Data(contentsOf: callPath) == priorCalls)
        // Classified failures never leak private provider output or turn a
        // network/permission/configuration error into a browser-login prompt.
        let failurePath = root.appendingPathComponent("check-failure")
        for (mode, expected) in [("auth", "signInRequired"), ("refresh", "signInRequired"), ("network", "networkUnavailable"), ("denied", "accessDenied"), ("config", "checkFailed"), ("identity", "checkFailed")] {
            try Data(mode.utf8).write(to: failurePath)
            try check(try request("aws.check", ["profileId": id, "manual": true])["accepted"] as? Bool == true)
            let failed = try waitCheck(id, expected)
            try check((failed["sources"] as? [String])?.isEmpty == true && (failed["accounts"] as? [[String: Any]])?.isEmpty == true)
            try check(!String(decoding: JSONSerialization.data(withJSONObject: failed), as: UTF8.self).contains("tdb-test-private-diagnostic"))
            try check(try Data(contentsOf: config) == original)
            let unchangedCalls = try Data(contentsOf: callPath)
            try check(try request("aws.check", ["profileId": id])["accepted"] as? Bool == true)
            try check(try Data(contentsOf: callPath) == unchangedCalls)
        }
        try FileManager.default.removeItem(at: failurePath)
        try check(try request("aws.check", ["profileId": id, "manual": true])["accepted"] as? Bool == true)
        let checkedAgain = try waitCheck(id, "ready")
        try check((checkedAgain["sourceChecks"] as? [String: [String: Any]])?[id]?["expiresAt"] as? Double == localExpiry)
        try check(!String(decoding: Data(contentsOf: callPath), as: UTF8.self).contains("\"operation\": \"sso\""))
        try FileManager.default.removeItem(at: root.appendingPathComponent("capture-config"))
        // A native source can publish its existing login without replacing
        // the profile or changing ordinary aws sso login commands.
        try check(try request("aws.source.enable", ["profileId": id], authenticate: true)["error"] != nil)
        try check((try request("aws.catalog")["sources"] as? [String])?.isEmpty == true)
        let unsupported = AWSProfileDescriptor(name: "static-fixture", kind: "login", loginSession: "arn:aws:iam::123456789012:user/synthetic-static")
        try check(try request("aws.source.enable", ["profileId": unsupported.id])["error"] != nil)
        try check(try Data(contentsOf: config) == original)
        let enabled = try request("aws.source.enable", ["profileId": id])
        try check(enabled["error"] == nil)
        try check((enabled["sources"] as? [String]) == [id])
        try check((enabled["installed"] as? [[String: Any]])?.isEmpty == true)
        try check(try Data(contentsOf: config) == original)
        let nativeDeadline = Date().addingTimeInterval(10)
        var nativeReady = false
        while !nativeReady && Date() < nativeDeadline {
            nativeReady = (try request("aws.credentials", ["profileId": id])["credentials"] as? [String: Any]) != nil
            if !nativeReady { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        }
        try check(nativeReady)
        try check(try Data(contentsOf: config) == original)
        // Hold exactly four CLI jobs. A repeated source check coalesces;
        // different manual checks report busy instead of claiming success.
        var capacityBytes = original
        for number in 1...5 {
            capacityBytes.append(Data("\n[profile capacity-\(number)]\nsso_start_url = https://example.awsapps.com/start\nsso_region = us-east-1\nsso_account_id = 123456789012\nsso_role_name = Capacity\(number)\n".utf8))
        }
        try capacityBytes.write(to: config)
        let capacityProfiles = try request("aws.catalog")["profiles"] as! [[String: Any]]
        let capacityIDs = Dictionary(uniqueKeysWithValues: capacityProfiles.map { ($0["name"] as! String, $0["id"] as! String) })
        let capacitySource = capacityIDs["capacity-4"]!
        try check(try request("aws.source.enable", ["profileId": capacitySource])["error"] == nil)
        _ = try waitCheck(capacitySource, "ready")
        try Data("2".utf8).write(to: root.appendingPathComponent("export-delay"))
        try check(try request("aws.refresh", ["profileId": id])["accepted"] as? Bool == true)
        for number in 1...3 { try check(try request("aws.check", ["profileId": capacityIDs["capacity-\(number)"]!, "manual": true])["accepted"] as? Bool == true) }
        try check(try request("aws.refresh", ["profileId": id])["accepted"] as? Bool == true)
        try check(try request("aws.refresh", ["profileId": capacitySource])["error"] != nil)
        try check(try request("aws.check", ["profileId": capacityIDs["capacity-5"]!, "manual": true])["error"] != nil)
        try check(try request("aws.check", ["profileId": capacityIDs["capacity-5"]!, "manual": false])["accepted"] as? Bool == false)
        _ = try waitCheck(id, "ready")
        for number in 1...3 { _ = try waitCheck(capacityIDs["capacity-\(number)"]!, "ready") }
        try FileManager.default.removeItem(at: root.appendingPathComponent("export-delay"))
        try check(try request("aws.remove", ["profileId": capacitySource])["error"] == nil)
        try original.write(to: config)
        try check((try request("aws.catalog")["sources"] as? [String]) == [id])
        let nativeRemoved = try request("aws.remove", ["profileId": id])
        try check(nativeRemoved["error"] == nil)
        try check((nativeRemoved["sources"] as? [String])?.isEmpty == true)
        try check(try Data(contentsOf: config) == original)
        // Sharing a profile again after Stop Sharing publishes it again:
        // with the credentials AWS CLI still has cached (the same keys and
        // the same expiry), and with newly issued ones.
        func reshare(_ expected: String, key: String?, line: UInt = #line) throws {
            // The unshared profile reads Ready first, as it does in the window.
            try check(try request("aws.check", ["profileId": id, "manual": true])["accepted"] as? Bool == true, line: line)
            _ = try waitCheck(id, "ready", line: line)
            let again = try request("aws.source.enable", ["profileId": id])
            try check(again["error"] == nil && (again["sources"] as? [String]) == [id], line: line)
            let deadline = Date().addingTimeInterval(8)
            var state = "checking", issued: String?
            while state == "checking" && Date() < deadline {
                state = (try request("aws.catalog")["sourceChecks"] as? [String: [String: Any]])?[id]?["state"] as? String ?? "checking"
                if state == "checking" { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
            }
            try check(state == expected, line: line)
            issued = (try request("aws.credentials", ["profileId": id])["credentials"] as? [String: Any])?["AccessKeyId"] as? String
            try check(issued == key, line: line)
            try check((try request("aws.catalog")["accounts"] as? [[String: Any]])?.isEmpty == (key == nil), line: line)
        }
        func stopSharing(line: UInt = #line) throws {
            let stopped = try request("aws.remove", ["profileId": id])
            try check(stopped["error"] == nil && (stopped["sources"] as? [String])?.isEmpty == true, line: line)
            try check(try request("aws.credentials", ["profileId": id])["error"] != nil && (try Data(contentsOf: config)) == original, line: line)
        }
        try reshare("ready", key: "tdb-test-access-key")
        try stopSharing()
        try reshare("ready", key: "tdb-test-access-key")
        try stopSharing()
        // Temporary credentials have one fixed expiry. The same keys coming
        // back with a later one are refused, shared before or not. AWS CLI
        // returns a cached credential unchanged and gets new keys whenever
        // it asks AWS again, so only a stand-in CLI can produce this.
        let expiryFile = root.appendingPathComponent("expiration")
        let issuedExpiry = try Data(contentsOf: expiryFile)
        try Data(ISO8601DateFormatter().string(from: Date().addingTimeInterval(1200)).utf8).write(to: expiryFile)
        try reshare("checkFailed", key: nil)
        try check(try request("aws.refresh", ["profileId": id])["accepted"] as? Bool == true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        _ = try waitCheck(id, "checkFailed")
        try stopSharing()
        // Newly issued keys share again at once, whatever came before.
        try Data("reshared".utf8).write(to: root.appendingPathComponent("generation"))
        try reshare("ready", key: "tdb-test-access-key-reshared")
        try stopSharing()
        try FileManager.default.removeItem(at: root.appendingPathComponent("generation"))
        try issuedExpiry.write(to: expiryFile)
        try reshare("ready", key: "tdb-test-access-key")
        try stopSharing()
        try check(try request("aws.share", ["profileId": id, "targetName": "test"])["error"] != nil)
        try check(try Data(contentsOf: config) == original)
        let shared = try request("aws.share", ["profileId": id, "targetName": "test", "replaceSource": true])
        try check(shared["error"] == nil)
        try check((shared["installed"] as? [[String: Any]])?.count == 1)
        let deadline = Date().addingTimeInterval(10)
        var ready = false
        while !ready && Date() < deadline {
            let state = try request("aws.catalog")
            ready = (state["accounts"] as? [[String: Any]])?.first?["available"] as? Bool == true
            if !ready { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        }
        try check(ready)
        try check(try request("aws.credentials", ["profileId": id])["credentials"] is [String: Any])
        // Sign In supersedes an in-flight automatic renewal. A stale renewing
        // marker must not prevent the newly authenticated export from running.
        try Data("renewed".utf8).write(to: root.appendingPathComponent("generation"))
        try Data().write(to: root.appendingPathComponent("export-delay"))
        try check(try request("aws.refresh", ["profileId": id])["accepted"] as? Bool == true)
        let exportDeadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("export-started").path) && Date() < exportDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        try check(FileManager.default.fileExists(atPath: root.appendingPathComponent("export-started").path))
        try FileManager.default.removeItem(at: root.appendingPathComponent("export-delay"))
        try check(try request("aws.signIn.start", ["profileId": id])["accepted"] as? Bool == true)
        let renewedDeadline = Date().addingTimeInterval(5)
        var renewed = false
        while !renewed && Date() < renewedDeadline {
            let response = try request("aws.credentials", ["profileId": id])
            renewed = (response["credentials"] as? [String: Any])?["AccessKeyId"] as? String == "tdb-test-access-key-renewed"
            if !renewed { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        }
        try check(renewed)
        try Data().write(to: root.appendingPathComponent("signin-delay"))
        try check(try request("aws.signIn.start", ["profileId": id])["accepted"] as? Bool == true)
        let signInDeadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("signin-started").path) && Date() < signInDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        try check(FileManager.default.fileExists(atPath: root.appendingPathComponent("signin-started").path))
        try check(try request("aws.signIn.cancel")["accepted"] as? Bool == true)
        let cancelledSource = try request("aws.catalog")
        try check((cancelledSource["installed"] as? [[String: Any]])?.first?["source"] as? Bool == true)
        try check(try request("aws.signIn.start", ["profileId": id])["accepted"] as? Bool == true)
        try check(try request("aws.remove", ["profileId": id])["error"] == nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.9))
        try check(try Data(contentsOf: config) == original)
        try check(try request("aws.credentials", ["profileId": id])["error"] != nil)
        let afterRemoval = try request("aws.catalog")
        try check((afterRemoval["accounts"] as? [[String: Any]])?.isEmpty == true)
        try check(afterRemoval["phase"] as? String == "")

        // A receiving profile remains manageable after the originating Mac
        // withdraws it, even though no credential catalog entry remains.
        let otherProfile = AWSProfileDescriptor(name: "Other", kind: "sso", region: "us-east-1", ssoStartURL: "https://other.awsapps.com/start", ssoRegion: "us-east-1", accountID: "123456789012", roleName: "ReadOnly")
        let origin = SharedAWSStore(root: root.appendingPathComponent("other-source"))
        let local = SharedAWSStore(root: root)
        let credentials = AWSRoleCredentials(accessKeyId: "tdb-test-other-access", secretAccessKey: "tdb-test-other-secret", sessionToken: "tdb-test-other-session", expiration: Date().addingTimeInterval(600).timeIntervalSince1970)
        _ = try origin.publish(profile: otherProfile, principalARN: "arn:aws:sts::123456789012:assumed-role/AWSReservedSSO_ReadOnly_0123456789abcdef/synthetic", credentials: credentials, sourceName: "Synthetic source")
        try local.importBundle(origin.exportBundle())
        try check(try request("aws.use", ["profileId": otherProfile.id, "targetName": "fresh-receiver"])["error"] == nil)
        try check(try request("aws.source.enable", ["profileId": otherProfile.id])["error"] != nil)
        let freshReceiverConfig = try Data(contentsOf: config)
        try check(try request("aws.share", ["profileId": otherProfile.id, "targetName": "should-not-install"])["error"] != nil)
        try check(try Data(contentsOf: config) == freshReceiverConfig)
        try check(try request("aws.remove", ["profileId": otherProfile.id])["error"] == nil)
        try check(try Data(contentsOf: config) == original)
        let receiverOriginal = original + Data("\n[profile received]\nsso_start_url = https://other.awsapps.com/start\nsso_region = us-east-1\nsso_account_id = 123456789012\nsso_role_name = ReadOnly\n".utf8)
        try receiverOriginal.write(to: config)
        let cacheWriter = Process(); cacheWriter.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        cacheWriter.arguments = ["-c", "import pathlib,hashlib,json,sys; d=pathlib.Path(sys.argv[1])/'.aws/sso/cache'; d.mkdir(parents=True,exist_ok=True); p=d/(hashlib.sha1(b'https://other.awsapps.com/start').hexdigest()+'.json'); p.write_text(json.dumps({'accessToken':'tdb-test-expired-token','startUrl':'https://other.awsapps.com/start','region':'us-east-1','expiresAt':'2020-01-01T00:00:00Z'})); p.chmod(0o600)", root.path]
        cacheWriter.standardInput = FileHandle.nullDevice; cacheWriter.standardOutput = FileHandle.nullDevice; cacheWriter.standardError = FileHandle.nullDevice
        try cacheWriter.run(); cacheWriter.waitUntilExit(); try check(cacheWriter.terminationStatus == 0)
        // A prior original-profile failure must not contaminate its newly
        // installed shared provider, whose preserved SSO cache is expired.
        try Data("auth".utf8).write(to: failurePath)
        try check(try request("aws.check", ["profileId": otherProfile.id, "manual": true])["accepted"] as? Bool == true)
        _ = try waitCheck(otherProfile.id, "signInRequired")
        try check(try request("aws.use", ["profileId": otherProfile.id, "targetName": "received", "replaceSource": true])["error"] == nil)
        let receiverConfig = try Data(contentsOf: config)
        try check((try request("aws.catalog")["sourceChecks"] as? [String: [String: Any]])?[otherProfile.id] == nil)
        try Data().write(to: root.appendingPathComponent("capture-config"))
        let receiverPriorCalls = try Data(contentsOf: callPath)
        try check(try request("aws.check", ["profileId": otherProfile.id, "manual": true])["accepted"] as? Bool == true)
        let receiverChecked = try waitCheck(otherProfile.id, "ready")
        try check((receiverChecked["authentication"] as? [String: [String: Any]])?[otherProfile.id]?["state"] as? String == "expired")
        try check((receiverChecked["sources"] as? [String])?.isEmpty == true)
        let receiverCalls = try Data(contentsOf: callPath).dropFirst(receiverPriorCalls.count)
        let receiverCall = try JSONSerialization.jsonObject(with: Data(receiverCalls).dropLast()) as! [String: Any]
        try check(receiverCall["operation"] as? String == "sts" && receiverCall["config"] as? String == "")
        try check(try Data(contentsOf: config) == receiverConfig)
        for (mode, expected) in [("sts-denied", "accessDenied"), ("sts-auth", "checkFailed")] {
            try Data(mode.utf8).write(to: failurePath)
            try check(try request("aws.check", ["profileId": otherProfile.id, "manual": true])["accepted"] as? Bool == true)
            let checked = try waitCheck(otherProfile.id, expected)
            try check((checked["sources"] as? [String])?.isEmpty == true)
            try check((checked["accounts"] as? [[String: Any]])?.first?["available"] as? Bool == true)
            try check(try request("aws.sync.import", ["bundle": origin.exportBundle()])["accepted"] as? Bool == true)
            try check((try request("aws.catalog")["sourceChecks"] as? [String: [String: Any]])?[otherProfile.id]?["state"] as? String == expected)
        }
        let renewedReceiverCredentials = AWSRoleCredentials(accessKeyId: "tdb-test-other-access-renewed", secretAccessKey: "tdb-test-other-secret-renewed", sessionToken: "tdb-test-other-session-renewed", expiration: credentials.expiration + 60)
        _ = try origin.publish(profile: otherProfile, principalARN: "arn:aws:sts::123456789012:assumed-role/AWSReservedSSO_ReadOnly_0123456789abcdef/synthetic", credentials: renewedReceiverCredentials, sourceName: "Synthetic source")
        try check(try request("aws.sync.import", ["bundle": origin.exportBundle()])["accepted"] as? Bool == true)
        let renewedReceiver = try request("aws.catalog")
        try check((renewedReceiver["sourceChecks"] as? [String: [String: Any]])?[otherProfile.id] == nil)
        try check((renewedReceiver["accounts"] as? [[String: Any]])?.first?["expires"] as? Double == renewedReceiverCredentials.expiration)
        try FileManager.default.removeItem(at: failurePath)
        try FileManager.default.removeItem(at: root.appendingPathComponent("capture-config"))
        try check((try request("aws.catalog")["sources"] as? [String])?.isEmpty == true)
        try check(try Data(contentsOf: config) == receiverConfig)
        try? FileManager.default.removeItem(at: root.appendingPathComponent("signin-started"))
        try check(try request("aws.signIn.start", ["profileId": otherProfile.id])["accepted"] as? Bool == true)
        let receiverSignInDeadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("signin-started").path) && Date() < receiverSignInDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        try check(FileManager.default.fileExists(atPath: root.appendingPathComponent("signin-started").path))
        try check(try request("aws.signIn.cancel")["accepted"] as? Bool == true)
        let cancelledReceiver = try request("aws.catalog")
        try check((cancelledReceiver["installed"] as? [[String: Any]])?.first?["source"] as? Bool == false)
        let localSourceData = try Data(contentsOf: root.appendingPathComponent("aws-service.json"))
        try check(try JSONDecoder().decode(SharedAWSLocalDocument.self, from: localSourceData).sources[otherProfile.id] == nil)
        service.start()
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let afterCancel = try request("aws.catalog")
        try check((afterCancel["accounts"] as? [[String: Any]])?.first?["local"] as? Bool == false)
        try check(afterCancel["signInProfile"] as? String == "")
        try check((afterCancel["sources"] as? [String])?.isEmpty == true)
        try check(try Data(contentsOf: config) == receiverConfig)
        try origin.withdraw(otherProfile.id); try local.importBundle(origin.exportBundle())
        let withdrawn = try request("aws.catalog")
        try check((withdrawn["accounts"] as? [[String: Any]])?.isEmpty == true)
        try check((withdrawn["installed"] as? [[String: Any]])?.first?["descriptor"] is [String: Any])
        try check(try request("aws.check", ["profileId": otherProfile.id, "manual": true])["accepted"] as? Bool == true)
        let withdrawnCheck = try waitCheck(otherProfile.id, "checkFailed")
        try check((withdrawnCheck["sources"] as? [String])?.isEmpty == true)
        try check((withdrawnCheck["sourceChecks"] as? [String: [String: Any]])?[otherProfile.id]?["needsSharedRenewal"] as? Bool == true)
        // Reconnected peer delivery repairs missing access without a manual
        // check or local browser sign-in, even when its expiry is unchanged.
        _ = try origin.publish(profile: otherProfile, principalARN: "arn:aws:sts::123456789012:assumed-role/AWSReservedSSO_ReadOnly_0123456789abcdef/synthetic", credentials: credentials, sourceName: "Synthetic source")
        try check(try request("aws.sync.import", ["bundle": origin.exportBundle()])["accepted"] as? Bool == true)
        let reconnectedReceiver = try request("aws.catalog")
        try check((reconnectedReceiver["accounts"] as? [[String: Any]])?.first?["available"] as? Bool == true)
        try check((reconnectedReceiver["sourceChecks"] as? [String: [String: Any]])?[otherProfile.id] == nil)
        try check((reconnectedReceiver["sources"] as? [String])?.isEmpty == true)
        try check((reconnectedReceiver["signInProfile"] as? String)?.isEmpty == true)
        try check(try request("aws.remove", ["profileId": otherProfile.id])["error"] == nil)
        try check(try Data(contentsOf: config) == receiverOriginal)
        try original.write(to: config)

        // Same-identity aliases can use different local SSO token caches. A
        // new explicit sign-in/share choice must drive the following export,
        // even when this persistent profile ID was already a local source.
        let aliasRoot = root.appendingPathComponent("alias-cache")
        try FileManager.default.createDirectory(at: aliasRoot.appendingPathComponent("aws-fixture"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let aliasCLI = aliasRoot.appendingPathComponent("aws")
        try FileManager.default.copyItem(at: fake, to: aliasCLI)
        setenv("TERMINALDB_AWS_QA_EXECUTABLE", aliasCLI.path, 1)
        try Data().write(to: aliasRoot.appendingPathComponent("capture-config"))
        let aliasConfig = aliasRoot.appendingPathComponent("aws-fixture/config")
        func aliasSection(_ name: String, session: String) -> String {
            "[profile \(name)]\nsso_session = \(session)\nsso_account_id = 123456789012\nsso_role_name = ReadOnly\n\n[sso-session \(session)]\nsso_start_url = https://example.awsapps.com/start\nsso_region = us-east-1\n\n"
        }
        var nativeAliases = aliasSection("z-original", session: "cache-original")
        try Data(nativeAliases.utf8).write(to: aliasConfig)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: aliasConfig.path)
        let aliasService = SharedAWSService(root: aliasRoot)
        func aliasRequest(_ operation: String, _ payload: [String: Any] = [:]) throws -> [String: Any] {
            var response: [String: Any]?
            aliasService.handle(operation, payload: payload) { response = $0 }
            let deadline = Date().addingTimeInterval(10)
            while response == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            guard let response else { throw PeerFailure("The synthetic AWS alias operation did not finish.") }
            return response
        }
        let aliasDescriptor = (try aliasRequest("aws.catalog")["profiles"] as! [[String: Any]])[0]
        let aliasID = aliasDescriptor["id"] as! String
        func lastCall(_ operation: String) throws -> [String: Any]? {
            let path = aliasRoot.appendingPathComponent("fixture-calls.jsonl")
            guard FileManager.default.fileExists(atPath: path.path) else { return nil }
            return try String(contentsOf: path, encoding: .utf8).split(separator: "\n").compactMap { line in
                let value = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                return value?["operation"] as? String == operation ? value : nil
            }.last
        }
        func waitReady(_ name: String, session: String) throws -> Bool {
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline {
                let state = try aliasRequest("aws.catalog")
                if state["signInProfile"] as? String == "", (state["sourceStatus"] as? [String: String])?[aliasID] == "Ready to share",
                   let call = try lastCall("configure"), call["profile"] as? String == name,
                   (call["config"] as? String)?.contains("sso_session = " + session + "\n") == true { return true }
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            return false
        }
        try check(try aliasRequest("aws.source.enable", ["profileId": aliasID])["error"] == nil)
        try check(try waitReady("z-original", session: "cache-original"))
        nativeAliases += aliasSection("a-current", session: "cache-current")
        try Data(nativeAliases.utf8).write(to: aliasConfig)
        var alternateDescriptor = aliasDescriptor
        alternateDescriptor["ssoSessionName"] = "viewer-must-not-replace-local-cache"
        try check(try aliasRequest("aws.signIn.start", ["profileId": aliasID, "descriptor": alternateDescriptor])["accepted"] as? Bool == true)
        try check(try waitReady("a-current", session: "cache-current"))
        let signedInCall = try lastCall("sso")
        try check(signedInCall?["session"] as? String == "cache-current" && (signedInCall?["config"] as? String)?.contains("sso_session = cache-current\n") == true)
        let sourcePath = aliasRoot.appendingPathComponent("aws-service.json")
        func selectedAlias() throws -> String? { try JSONDecoder().decode(SharedAWSLocalDocument.self, from: Data(contentsOf: sourcePath)).sources[aliasID]?.descriptor.name }
        try check(try selectedAlias() == "a-current")

        // Switching a current source also fences an older in-flight export.
        try Data().write(to: aliasRoot.appendingPathComponent("export-delay"))
        try check(try aliasRequest("aws.refresh", ["profileId": aliasID])["accepted"] as? Bool == true)
        let stalledDeadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: aliasRoot.appendingPathComponent("export-started").path) && Date() < stalledDeadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        try check(FileManager.default.fileExists(atPath: aliasRoot.appendingPathComponent("export-started").path))
        nativeAliases += aliasSection("0-shared", session: "cache-shared")
        try Data(nativeAliases.utf8).write(to: aliasConfig)
        try FileManager.default.removeItem(at: aliasRoot.appendingPathComponent("export-delay"))
        try check(try aliasRequest("aws.source.enable", ["profileId": aliasID])["error"] == nil)
        try check(try waitReady("0-shared", session: "cache-shared"))
        try check(try selectedAlias() == "0-shared")

        // A failed metadata save must preserve the old source selection in
        // memory as well as on disk, without running the new alias export.
        nativeAliases += aliasSection("0-before", session: "cache-unsaved")
        try Data(nativeAliases.utf8).write(to: aliasConfig)
        try check((try aliasRequest("aws.catalog")["profiles"] as? [[String: Any]])?.first?["name"] as? String == "0-before")
        let previousSource = try Data(contentsOf: sourcePath)
        try FileManager.default.removeItem(at: sourcePath)
        try FileManager.default.createDirectory(at: sourcePath, withIntermediateDirectories: false)
        try check(try aliasRequest("aws.source.enable", ["profileId": aliasID])["error"] != nil)
        try FileManager.default.removeItem(at: sourcePath)
        try previousSource.write(to: sourcePath)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sourcePath.path)
        try check(try aliasRequest("aws.refresh", ["profileId": aliasID])["accepted"] as? Bool == true)
        try check(try waitReady("0-shared", session: "cache-shared"))
        try check(try selectedAlias() == "0-shared")
        try check(try Data(contentsOf: aliasConfig) == Data(nativeAliases.utf8))

        // Removal restores all safe aliases even if one was edited outside
        // TerminalDB. The conflicted recovery record and user edits survive.
        try check(try aliasRequest("aws.use", ["profileId": aliasID, "targetName": "mapped-one"])["error"] == nil)
        try check((try aliasRequest("aws.catalog")["sources"] as? [String]) == [aliasID])
        try check(try aliasRequest("aws.use", ["profileId": aliasID, "targetName": "mapped-two"])["error"] == nil)
        let beforeEdit = try String(contentsOf: aliasConfig, encoding: .utf8)
        let edited = beforeEdit.replacingOccurrences(of: "[profile mapped-one]\n", with: "[profile mapped-one]\n# Edited outside TerminalDB\n")
        try Data(edited.utf8).write(to: aliasConfig)
        let partialRemoval = try aliasRequest("aws.remove", ["profileId": aliasID])
        try check(partialRemoval["error"] != nil)
        let afterPartial = try String(contentsOf: aliasConfig, encoding: .utf8)
        try check(afterPartial.contains("# Edited outside TerminalDB") && afterPartial.contains("[profile mapped-one]"))
        try check(!afterPartial.contains("[profile mapped-two]"))
        let partialCatalog = try aliasRequest("aws.catalog")
        try check((partialCatalog["sources"] as? [String])?.isEmpty == true)
        try check((partialCatalog["sourceStatus"] as? [String: String])?[aliasID] == nil)
        try check((partialCatalog["installed"] as? [[String: Any]])?.count == 1)
        try Data(afterPartial.replacingOccurrences(of: "# Edited outside TerminalDB\n", with: "").utf8).write(to: aliasConfig)
        try check(try aliasRequest("aws.remove", ["profileId": aliasID])["error"] == nil)
        try check(try Data(contentsOf: aliasConfig) == Data(nativeAliases.utf8))
        // A browser login renews one named SSO session across account/role
        // profiles, while credential publication stays explicitly selected.
        let sessionRoot = root.appendingPathComponent("shared-session")
        try FileManager.default.createDirectory(at: sessionRoot.appendingPathComponent("aws-fixture"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let sessionCLI = sessionRoot.appendingPathComponent("aws")
        try FileManager.default.copyItem(at: fake, to: sessionCLI)
        setenv("TERMINALDB_AWS_QA_EXECUTABLE", sessionCLI.path, 1)
        try Data().write(to: sessionRoot.appendingPathComponent("capture-config"))
        func sessionProfile(_ name: String, role: String, session: String = "team") -> String {
            "[profile \(name)]\nsso_session = \(session)\nsso_account_id = 123456789012\nsso_role_name = \(role)\nregion = us-east-1\n\n"
        }
        let sessionConfig = sessionRoot.appendingPathComponent("aws-fixture/config")
        let sessionBytes = Data((sessionProfile("alpha", role: "ReadOnly") + sessionProfile("beta", role: "Developer") + sessionProfile("unshared", role: "Analyst") + sessionProfile("other", role: "Audit", session: "other-team") +
            "[sso-session team]\nsso_start_url = https://example.awsapps.com/start\nsso_region = us-east-1\n\n[sso-session other-team]\nsso_start_url = https://example.awsapps.com/start\nsso_region = us-east-1\n").utf8)
        try sessionBytes.write(to: sessionConfig)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sessionConfig.path)
        let cache = sessionRoot.appendingPathComponent(".aws/sso/cache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // SHA-1 filenames are AWS CLI's documented cache convention. These are
        // disposable metadata fixtures; no real token is read or generated.
        func expiredSession(_ name: String) throws {
            let command = Process(); command.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            command.arguments = ["-c", "import pathlib,hashlib,json,sys; p=pathlib.Path(sys.argv[1])/(hashlib.sha1(sys.argv[2].encode()).hexdigest()+'.json'); p.write_text(json.dumps({'accessToken':'tdb-test-expired-token','startUrl':'https://example.awsapps.com/start','region':'us-east-1','expiresAt':'2020-01-01T00:00:00Z'})); p.chmod(0o600)", cache.path, name]
            command.standardInput = FileHandle.nullDevice; command.standardOutput = FileHandle.nullDevice; command.standardError = FileHandle.nullDevice
            try command.run(); command.waitUntilExit()
            guard command.terminationStatus == 0 else { throw PeerFailure("The synthetic SSO cache could not be prepared.") }
        }
        try expiredSession("team"); try expiredSession("other-team")
        let sessionService = SharedAWSService(root: sessionRoot)
        func sessionRequest(_ operation: String, _ payload: [String: Any] = [:], authorize: (() -> Bool)? = nil) throws -> [String: Any] {
            var response: [String: Any]?
            sessionService.handle(operation, payload: payload, queuedAuthorization: authorize) { response = $0 }
            let deadline = Date().addingTimeInterval(10)
            while response == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            guard let response else { throw PeerFailure("The synthetic shared SSO operation did not finish.") }
            return response
        }
        let discovered = try sessionRequest("aws.catalog")["profiles"] as! [[String: Any]]
        let ids = Dictionary(uniqueKeysWithValues: discovered.map { ($0["name"] as! String, $0["id"] as! String) })
        let alpha = ids["alpha"]!, beta = ids["beta"]!, unshared = ids["unshared"]!, other = ids["other"]!
        func authState(_ catalog: [String: Any], _ id: String) -> String? {
            (catalog["authentication"] as? [String: [String: Any]])?[id]?["state"] as? String
        }
        func waitSessionReady(_ expected: String, _ expectedSources: [String]) throws -> Bool {
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline {
                let state = try sessionRequest("aws.catalog")
                let statuses = state["sourceStatus"] as? [String: String] ?? [:]
                if state["signInProfile"] as? String == "", expectedSources.allSatisfy({ statuses[$0] == "Ready to share" }) {
                    var matches = true
                    for id in expectedSources {
                        let value = try sessionRequest("aws.credentials", ["profileId": id])
                        if (value["credentials"] as? [String: Any])?["AccessKeyId"] as? String != expected { matches = false }
                    }
                    if matches { return true }
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            return false
        }
        for id in [alpha, beta, other] { try check(try sessionRequest("aws.source.enable", ["profileId": id])["error"] == nil) }
        try check(try waitSessionReady("tdb-test-access-key", [alpha, beta, other]))
        let cachedButExpired = try sessionRequest("aws.catalog")
        try check(authState(cachedButExpired, alpha) == "expired" && authState(cachedButExpired, beta) == "expired")
        try check((cachedButExpired["accounts"] as? [[String: Any]])?.filter { $0["available"] as? Bool == true }.count == 3)
        try check((cachedButExpired["sourceChecks"] as? [String: [String: Any]])?[alpha]?["state"] as? String == "ready")
        try check((cachedButExpired["sourceChecks"] as? [String: [String: Any]])?[beta]?["state"] as? String == "ready")
        // A browser-renewable/expired token cache does not itself produce an
        // authentication-required outcome when AWS credential checks succeed.
        try check((cachedButExpired["signInProfile"] as? String)?.isEmpty == true)
        let roleExpiryBeforeCheck = (cachedButExpired["accounts"] as? [[String: Any]])?.first { $0["profileId"] as? String == alpha }?["expires"] as? Double
        try check(try sessionRequest("aws.refresh", ["profileId": alpha])["accepted"] as? Bool == true)
        try check(try waitSessionReady("tdb-test-access-key", [alpha, beta, other]))
        let unchangedAccess = try sessionRequest("aws.catalog")
        try check((unchangedAccess["accounts"] as? [[String: Any]])?.first { $0["profileId"] as? String == alpha }?["expires"] as? Double == roleExpiryBeforeCheck)
        try Data("session-renewed".utf8).write(to: sessionRoot.appendingPathComponent("generation"))
        try Data().write(to: sessionRoot.appendingPathComponent("signin-delay"))
        try check(try sessionRequest("aws.signIn.start", ["profileId": alpha])["accepted"] as? Bool == true)
        let signingIn = try sessionRequest("aws.catalog")
        try check(Set(signingIn["signInProfiles"] as? [String] ?? []) == Set([alpha, beta, unshared]))
        try check(try sessionRequest("aws.source.enable", ["profileId": unshared])["error"] != nil)
        try check(try waitSessionReady("tdb-test-access-key-session-renewed", [alpha, beta]))
        let signedIn = try sessionRequest("aws.catalog")
        try check(authState(signedIn, alpha) == "current" && authState(signedIn, beta) == "current" && authState(signedIn, unshared) == "current")
        try check(authState(signedIn, other) == "expired")
        try check(Set(signedIn["sources"] as? [String] ?? []) == Set([alpha, beta, other]))
        let unrelated = try sessionRequest("aws.credentials", ["profileId": other])
        try check((unrelated["credentials"] as? [String: Any])?["AccessKeyId"] as? String == "tdb-test-access-key")
        let sessionCalls = try String(contentsOf: sessionRoot.appendingPathComponent("fixture-calls.jsonl"), encoding: .utf8).split(separator: "\n").compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        try check(sessionCalls.filter { $0["operation"] as? String == "sso" }.count == 1)
        try check(sessionCalls.first { $0["operation"] as? String == "sso" }?["session"] as? String == "team")
        try check(try Data(contentsOf: sessionConfig) == sessionBytes)
        // Cancellation and failure retain cached access but never turn an
        // expired shared SSO login into a successful authentication state.
        try expiredSession("team")
        let sessionFailurePath = sessionRoot.appendingPathComponent("check-failure")
        try Data("auth".utf8).write(to: sessionFailurePath)
        for id in [alpha, beta] { try check(try sessionRequest("aws.refresh", ["profileId": id])["accepted"] as? Bool == true) }
        let requiredDeadline = Date().addingTimeInterval(8)
        var requiredCatalog: [String: Any] = [:]
        repeat {
            requiredCatalog = try sessionRequest("aws.catalog")
            let outcomes = requiredCatalog["sourceChecks"] as? [String: [String: Any]] ?? [:]
            if [alpha, beta].allSatisfy({ outcomes[$0]?["state"] as? String == "signInRequired" }) { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        } while Date() < requiredDeadline
        try check([alpha, beta].allSatisfy { (requiredCatalog["sourceChecks"] as? [String: [String: Any]])?[$0]?["state"] as? String == "signInRequired" })
        try check(TDBAWSStatusModel.summary(requiredCatalog, now: Date())["title"] as? String == "AWS · Sign-in needed")
        try check(try sessionRequest("aws.signIn.start", ["profileId": beta])["accepted"] as? Bool == true)
        let pendingAuth = try sessionRequest("aws.catalog")
        try check([alpha, beta].allSatisfy { (pendingAuth["sourceChecks"] as? [String: [String: Any]])?[$0]?["state"] as? String == "signInRequired" })
        try check(try sessionRequest("aws.signIn.cancel", ["profileId": alpha])["error"] != nil)
        try check(try sessionRequest("aws.catalog")["signInProfile"] as? String == beta)
        try check(try sessionRequest("aws.signIn.cancel", ["profileId": beta])["accepted"] as? Bool == true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.9))
        let cancelledSession = try sessionRequest("aws.catalog")
        try check(cancelledSession["signInProfile"] as? String == "" && authState(cancelledSession, alpha) == "expired")
        try check([alpha, beta].allSatisfy { (cancelledSession["sourceChecks"] as? [String: [String: Any]])?[$0]?["state"] as? String == "signInRequired" })
        try check(TDBAWSStatusModel.summary(cancelledSession, now: Date())["title"] as? String == "AWS · Sign-in needed")
        try check((try sessionRequest("aws.credentials", ["profileId": alpha])["credentials"] as? [String: Any])?["AccessKeyId"] as? String == "tdb-test-access-key-session-renewed")
        try Data("64".utf8).write(to: sessionRoot.appendingPathComponent("signin-fail"))
        try check(try sessionRequest("aws.signIn.start", ["profileId": alpha])["accepted"] as? Bool == true)
        let failedDeadline = Date().addingTimeInterval(5)
        var failedSession: [String: Any] = [:]
        repeat {
            failedSession = try sessionRequest("aws.catalog")
            if failedSession["signInProfile"] as? String == "" { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        } while Date() < failedDeadline
        try check(failedSession["signInProfile"] as? String == "" && authState(failedSession, beta) == "expired")
        try check([alpha, beta].allSatisfy { (failedSession["sourceChecks"] as? [String: [String: Any]])?[$0]?["state"] as? String == "signInRequired" })
        try check(TDBAWSStatusModel.summary(failedSession, now: Date())["title"] as? String == "AWS · Sign-in needed")
        try check((failedSession["accounts"] as? [[String: Any]])?.filter { $0["available"] as? Bool == true }.count == 3)
        try check((try sessionRequest("aws.credentials", ["profileId": beta])["credentials"] as? [String: Any])?["AccessKeyId"] as? String == "tdb-test-access-key-session-renewed")
        try check(Set(failedSession["sources"] as? [String] ?? []) == Set([alpha, beta, other]))
        try FileManager.default.removeItem(at: sessionRoot.appendingPathComponent("signin-fail"))
        try FileManager.default.removeItem(at: sessionFailurePath)
        // A fresh successful credential check can supersede the confirmed
        // requirement too, without treating cached-token expiry as authority.
        try check(try sessionRequest("aws.refresh", ["profileId": beta])["accepted"] as? Bool == true)
        let checkedDeadline = Date().addingTimeInterval(8)
        var checkedAfterFailure: [String: Any] = [:]
        repeat {
            checkedAfterFailure = try sessionRequest("aws.catalog")
            if (checkedAfterFailure["sourceChecks"] as? [String: [String: Any]])?[beta]?["state"] as? String == "ready" { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        } while Date() < checkedDeadline
        try check((checkedAfterFailure["sourceChecks"] as? [String: [String: Any]])?[beta]?["state"] as? String == "ready")
        try check((checkedAfterFailure["sourceChecks"] as? [String: [String: Any]])?[alpha]?["state"] as? String == "signInRequired")
        try check(authState(checkedAfterFailure, beta) == "expired")
        let healthySiblingExpiry = (checkedAfterFailure["sourceChecks"] as? [String: [String: Any]])?[beta]?["expiresAt"] as? Double
        try Data("2".utf8).write(to: sessionRoot.appendingPathComponent("export-delay"))
        try check(try sessionRequest("aws.refresh", ["profileId": beta])["accepted"] as? Bool == true)
        try check(try sessionRequest("aws.check", ["profileId": unshared, "manual": true])["accepted"] as? Bool == true)
        let earlierAttempt = try sessionRequest("aws.signIn.start", ["profileId": alpha])
        try FileManager.default.removeItem(at: sessionRoot.appendingPathComponent("export-delay"))
        let earlierAttemptID = earlierAttempt["signInAttempt"] as? String ?? ""
        try check(earlierAttempt["accepted"] as? Bool == true && UUID(uuidString: earlierAttemptID) != nil)
        let cancelledSiblingCheck = try sessionRequest("aws.catalog")
        try check((cancelledSiblingCheck["sourceChecks"] as? [String: [String: Any]])?[beta]?["state"] as? String == "ready")
        try check((cancelledSiblingCheck["sourceChecks"] as? [String: [String: Any]])?[beta]?["expiresAt"] as? Double == healthySiblingExpiry)
        // The cancelled check of an unshared profile falls back to the result
        // of its automatic check after the earlier sign-in, never a spinner.
        try check((cancelledSiblingCheck["sourceChecks"] as? [String: [String: Any]])?[unshared]?["state"] as? String == "ready")
        try check(Set(cancelledSiblingCheck["sources"] as? [String] ?? []) == Set([alpha, beta, other]))
        try check(try sessionRequest("aws.signIn.cancel", ["profileId": alpha, "signInAttempt": earlierAttemptID])["accepted"] as? Bool == true)
        try check((try sessionRequest("aws.catalog")["sourceChecks"] as? [String: [String: Any]])?[beta]?["state"] as? String == "ready")
        let newerAttempt = try sessionRequest("aws.signIn.start", ["profileId": alpha])
        let newerAttemptID = newerAttempt["signInAttempt"] as? String ?? ""
        try check(newerAttempt["accepted"] as? Bool == true && newerAttemptID != earlierAttemptID)
        try check(try sessionRequest("aws.signIn.cancel", ["profileId": alpha, "signInAttempt": earlierAttemptID])["error"] != nil)
        try check(try sessionRequest("aws.catalog")["signInAttempt"] as? String == newerAttemptID)
        try check(try sessionRequest("aws.signIn.cancel", ["profileId": alpha, "signInAttempt": newerAttemptID])["accepted"] as? Bool == true)
        try Data("64".utf8).write(to: sessionRoot.appendingPathComponent("signin-fail"))
        try check(try sessionRequest("aws.signIn.start", ["profileId": alpha])["accepted"] as? Bool == true)
        let siblingFailureDeadline = Date().addingTimeInterval(5)
        var siblingAfterFailure: [String: Any] = [:]
        repeat {
            siblingAfterFailure = try sessionRequest("aws.catalog")
            if siblingAfterFailure["signInProfile"] as? String == "" { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        } while Date() < siblingFailureDeadline
        try check(siblingAfterFailure["signInProfile"] as? String == "")
        try check((siblingAfterFailure["sourceChecks"] as? [String: [String: Any]])?[beta]?["state"] as? String == "ready")
        try check((siblingAfterFailure["sourceChecks"] as? [String: [String: Any]])?[beta]?["expiresAt"] as? Double == healthySiblingExpiry)
        try check(AWSProfilePresentation.rows(catalog: siblingAfterFailure).first { $0.id == beta }?.rowState(isSource: true, sourceStatus: nil, isSigningIn: false).primaryAction == .ready)
        try FileManager.default.removeItem(at: sessionRoot.appendingPathComponent("signin-fail"))
        try check(try sessionRequest("aws.signIn.start", ["profileId": beta])["accepted"] as? Bool == true)
        try check(try waitSessionReady("tdb-test-access-key-session-renewed", [alpha, beta]))
        let successfullyRetried = try sessionRequest("aws.catalog")
        try check([alpha, beta].allSatisfy { (successfullyRetried["sourceChecks"] as? [String: [String: Any]])?[$0]?["state"] as? String == "ready" })
        try check(TDBAWSStatusModel.summary(successfullyRetried, now: Date())["state"] as? String == "ready")
        try check(authState(try sessionRequest("aws.catalog"), alpha) == "current")
        try check(try Data(contentsOf: sessionConfig) == sessionBytes)

        // New shared credentials do not change the native source's CLI
        // provider. Switching requires explicit confirmation and a usable
        // non-local copy; it stops only the obsolete local publisher.
        let recoveryProfile = try JSONDecoder().decode(AWSProfileDescriptor.self, from: JSONSerialization.data(withJSONObject: discovered.first { $0["id"] as? String == alpha }!))
        let incomingOrigin = SharedAWSStore(root: sessionRoot.appendingPathComponent("incoming-source"))
        let ownRecoveryExpiry = (try sessionRequest("aws.catalog")["accounts"] as! [[String: Any]]).first { $0["profileId"] as? String == alpha }!["expires"] as! Double
        let incomingCredentials = AWSRoleCredentials(accessKeyId: "tdb-test-other-recovery", secretAccessKey: "tdb-test-other-recovery-secret", sessionToken: "tdb-test-other-recovery-session", expiration: ownRecoveryExpiry - 60)
        let recoveryARN = "arn:aws:sts::123456789012:assumed-role/AWSReservedSSO_ReadOnly_0123456789abcdef/synthetic"
        _ = try incomingOrigin.publish(profile: recoveryProfile, principalARN: recoveryARN, credentials: incomingCredentials, sourceName: "Incoming fixture Mac")
        try check(try sessionRequest("aws.sync.import", ["bundle": incomingOrigin.exportBundle()])["accepted"] as? Bool == true)
        let recoveryCatalog = try sessionRequest("aws.catalog")
        try check((recoveryCatalog["accounts"] as? [[String: Any]])?.first { $0["profileId"] as? String == alpha }?["incomingAvailable"] as? Bool == true)
        try check((recoveryCatalog["accounts"] as? [[String: Any]])?.first { $0["profileId"] as? String == alpha }?["expires"] as? Double == ownRecoveryExpiry)
        try check((recoveryCatalog["accounts"] as? [[String: Any]])?.first { $0["profileId"] as? String == alpha }?["incomingExpires"] as? Double == incomingCredentials.expiration)
        try check(try Data(contentsOf: sessionConfig) == sessionBytes)
        try check(try sessionRequest("aws.use", ["profileId": alpha, "targetName": "alpha", "stopSource": true])["error"] != nil)
        try incomingOrigin.withdraw(alpha)
        try check(try sessionRequest("aws.sync.import", ["bundle": incomingOrigin.exportBundle()])["accepted"] as? Bool == true)
        let switchPayload: [String: Any] = ["profileId": alpha, "targetName": "alpha", "stopSource": true, "replaceSource": true]
        try check(try sessionRequest("aws.use", switchPayload)["error"] != nil)
        try check(try Data(contentsOf: sessionConfig) == sessionBytes)
        _ = try incomingOrigin.publish(profile: recoveryProfile, principalARN: recoveryARN, credentials: incomingCredentials, sourceName: "Incoming fixture Mac")
        try check(try sessionRequest("aws.sync.import", ["bundle": incomingOrigin.exportBundle()])["accepted"] as? Bool == true)
        let lostController = try sessionRequest("aws.use", switchPayload, authorize: {
            guard let current = try? String(contentsOf: sessionConfig, encoding: .utf8) else { return false }
            return !current.contains("credential_process")
        })
        try check(lostController["code"] as? String == "control-required")
        try check(try Data(contentsOf: sessionConfig) == sessionBytes)
        let recoveryServiceFile = sessionRoot.appendingPathComponent("aws-service.json")
        let savedService = try Data(contentsOf: recoveryServiceFile)
        try FileManager.default.removeItem(at: recoveryServiceFile)
        try FileManager.default.createDirectory(at: recoveryServiceFile, withIntermediateDirectories: false)
        try check(try sessionRequest("aws.use", switchPayload)["error"] != nil)
        try check(try Data(contentsOf: sessionConfig) == sessionBytes)
        try check(Set(try sessionRequest("aws.catalog")["sources"] as? [String] ?? []) == Set([alpha, beta, other]))
        try FileManager.default.removeItem(at: recoveryServiceFile)
        try savedService.write(to: recoveryServiceFile); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: recoveryServiceFile.path)
        try check(try sessionRequest("aws.use", switchPayload)["error"] == nil)
        let switched = try sessionRequest("aws.catalog")
        try check(Set(switched["sources"] as? [String] ?? []) == Set([beta, other]))
        try check((switched["accounts"] as? [[String: Any]])?.first { $0["profileId"] as? String == alpha }?["available"] as? Bool == true)
        try check((switched["accounts"] as? [[String: Any]])?.first { $0["profileId"] as? String == alpha }?["local"] as? Bool == false)
        try check((switched["accounts"] as? [[String: Any]])?.first { $0["profileId"] as? String == alpha }?["expires"] as? Double == incomingCredentials.expiration)
        try check((switched["installed"] as? [[String: Any]])?.first { $0["profileId"] as? String == alpha }?["source"] as? Bool == false)
        try Data("auth".utf8).write(to: sessionFailurePath)
        try check(try sessionRequest("aws.check", ["profileId": alpha, "manual": true])["accepted"] as? Bool == true)
        let receiverReadyDeadline = Date().addingTimeInterval(8)
        var switchedCheck: [String: Any] = [:]
        repeat {
            switchedCheck = try sessionRequest("aws.catalog")
            if (switchedCheck["sourceChecks"] as? [String: [String: Any]])?[alpha]?["state"] as? String == "ready" { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        } while Date() < receiverReadyDeadline
        try check((switchedCheck["sourceChecks"] as? [String: [String: Any]])?[alpha]?["state"] as? String == "ready")
        try check(Set(switchedCheck["sources"] as? [String] ?? []) == Set([beta, other]))
        try FileManager.default.removeItem(at: sessionFailurePath)
        try check(try sessionRequest("aws.remove", ["profileId": alpha])["error"] == nil)
        try check(try Data(contentsOf: sessionConfig) == sessionBytes)
        try check(Set(try sessionRequest("aws.catalog")["sources"] as? [String] ?? []) == Set([beta, other]))

        // A remote catalog can offer SSO metadata for an explicit sign-in on
        // the viewing Mac. No user config or source enrollment precedes auth.
        let viewerRoot = root.appendingPathComponent("viewing-sign-in")
        try FileManager.default.createDirectory(at: viewerRoot.appendingPathComponent("aws-fixture"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let viewerCLI = viewerRoot.appendingPathComponent("aws")
        try FileManager.default.copyItem(at: fake, to: viewerCLI)
        setenv("TERMINALDB_AWS_QA_EXECUTABLE", viewerCLI.path, 1)
        let viewerConfig = viewerRoot.appendingPathComponent("aws-fixture/config")
        try Data().write(to: viewerConfig); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: viewerConfig.path)
        let viewer = SharedAWSService(root: viewerRoot)
        func viewerRequest(_ operation: String, _ payload: [String: Any] = [:]) throws -> [String: Any] {
            var response: [String: Any]?
            viewer.handle(operation, payload: payload) { response = $0 }
            let deadline = Date().addingTimeInterval(10)
            while response == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            guard let response else { throw PeerFailure("The synthetic viewing-Mac AWS operation did not finish.") }
            return response
        }
        let offered = AWSProfileDescriptor(name: "offered-sso", kind: "sso", region: "us-east-1", ssoStartURL: "https://example.awsapps.com/start", ssoRegion: "us-east-1", accountID: "123456789012", roleName: "ReadOnly", ssoSessionName: "offered-session")
        let offeredFields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(offered)) as! [String: Any]
        let offeredLogin = AWSProfileDescriptor(name: "offered-login", kind: "login", loginSession: "arn:aws:iam::123456789012:user/synthetic")
        let loginFields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(offeredLogin)) as! [String: Any]
        try check(try viewerRequest("aws.signIn.start", ["profileId": offeredLogin.id, "descriptor": loginFields])["error"] != nil)
        try check(try viewerRequest("aws.signIn.start", ["profileId": String(repeating: "f", count: 64), "descriptor": offeredFields])["error"] != nil)
        try check((try viewerRequest("aws.catalog")["sources"] as? [String])?.isEmpty == true)
        try check(try Data(contentsOf: viewerConfig).isEmpty)
        try Data().write(to: viewerRoot.appendingPathComponent("signin-delay"))
        try check(try viewerRequest("aws.signIn.start", ["profileId": offered.id, "descriptor": offeredFields])["accepted"] as? Bool == true)
        try check((try viewerRequest("aws.catalog")["sources"] as? [String])?.isEmpty == true)
        let viewerDeadline = Date().addingTimeInterval(8)
        var viewerReady = false
        while !viewerReady && Date() < viewerDeadline {
            let catalog = try viewerRequest("aws.catalog")
            viewerReady = (catalog["sourceChecks"] as? [String: [String: Any]])?[offered.id]?["state"] as? String == "ready"
            if !viewerReady { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        }
        try check(viewerReady)
        let viewerResult = try viewerRequest("aws.catalog")
        try check(viewerResult["sources"] as? [String] == [offered.id])
        try check((viewerResult["installed"] as? [[String: Any]])?.isEmpty == true)
        try check(try Data(contentsOf: viewerConfig).isEmpty)
        count += try sessionLifecycle(root: root.appendingPathComponent("session-lifecycle"), fake: fake)
        count += try management(root: root.appendingPathComponent("management"), fake: fake)
        return count
    }

    // Session timing, ambiguous refresh failures, external sign-in detection
    // and the sandboxed restart, using only disposable fixture files.
    private static func sessionLifecycle(root: URL, fake: URL) throws -> Int {
        var count = 0
        func check(_ result: @autoclosure () throws -> Bool, line: UInt = #line) throws {
            guard try result() else { throw PeerFailure("An AWS session lifecycle regression failed after \(count) checks at source line \(line).") }; count += 1
        }
        let files = FileManager.default
        try files.createDirectory(at: root.appendingPathComponent("aws-fixture"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let cli = root.appendingPathComponent("aws")
        try files.copyItem(at: fake, to: cli)
        setenv("TERMINALDB_AWS_QA_EXECUTABLE", cli.path, 1)
        try Data().write(to: root.appendingPathComponent("capture-config"))
        func section(_ name: String, role: String, session: String) -> String {
            "[profile \(name)]\nsso_session = \(session)\nsso_account_id = 123456789012\nsso_role_name = \(role)\nregion = us-east-1\n\n"
        }
        let config = root.appendingPathComponent("aws-fixture/config")
        try Data((section("alpha", role: "ReadOnly", session: "team") + section("beta", role: "Developer", session: "team") + section("other", role: "Audit", session: "other-team") +
            "[profile legacy]\nsso_start_url = https://legacy.awsapps.com/start\nsso_region = us-east-1\nsso_account_id = 123456789012\nsso_role_name = Legacy\n\n" +
            "[sso-session team]\nsso_start_url = https://example.awsapps.com/start\nsso_region = us-east-1\n\n[sso-session other-team]\nsso_start_url = https://example.awsapps.com/start\nsso_region = us-east-1\n").utf8).write(to: config)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        let cache = root.appendingPathComponent(".aws/sso/cache")
        try files.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        func cacheFile(_ session: String) -> URL {
            cache.appendingPathComponent(Insecure.SHA1.hash(data: Data(session.utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
        }
        func writeToken(_ session: String) throws {
            let value: [String: Any] = ["accessToken": "tdb-test-sso-token", "refreshToken": "tdb-test-refresh-token", "startUrl": "https://example.awsapps.com/start",
                                        "region": "us-east-1", "expiresAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))]
            try JSONSerialization.data(withJSONObject: value).write(to: cacheFile(session))
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cacheFile(session).path)
        }
        try writeToken("team"); try writeToken("other-team")
        // Issued role credentials cached by AWS CLI must survive a restart.
        let roleCache = root.appendingPathComponent(".aws/cli/cache")
        try files.createDirectory(at: roleCache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let roleFile = roleCache.appendingPathComponent("synthetic-role.json")
        let roleBytes = Data(#"{"ProviderType":"sso","Credentials":{"AccessKeyId":"tdb-test-role-cache"}}"#.utf8)
        try roleBytes.write(to: roleFile)
        var service = SharedAWSService(root: root)
        func request(_ operation: String, _ payload: [String: Any] = [:]) throws -> [String: Any] {
            var response: [String: Any]?
            service.handle(operation, payload: payload) { response = $0 }
            let deadline = Date().addingTimeInterval(10)
            while response == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            guard let response else { throw PeerFailure("The synthetic AWS session operation did not finish.") }
            return response
        }
        func waitFor(_ condition: ([String: Any]) -> Bool) throws -> [String: Any] {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                let catalog = try request("aws.catalog")
                if condition(catalog) { return catalog }
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            throw PeerFailure("A synthetic AWS session did not reach its expected state.")
        }
        func waitForFile(_ url: URL) throws -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while !files.fileExists(atPath: url.path) && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            return files.fileExists(atPath: url.path)
        }
        func sessions(_ catalog: [String: Any]) -> [[String: Any]] { catalog["ssoSessions"] as? [[String: Any]] ?? [] }
        func team(_ catalog: [String: Any]) -> [String: Any] { sessions(catalog).first { $0["name"] as? String == "team" } ?? [:] }
        func state(_ catalog: [String: Any], _ id: String) -> String? { (catalog["sourceChecks"] as? [String: [String: Any]])?[id]?["state"] as? String }
        func secretFree(_ catalog: [String: Any]) throws -> Bool {
            let text = String(decoding: try JSONSerialization.data(withJSONObject: catalog), as: UTF8.self)
            return !["tdb-test-sso-token", "tdb-test-refresh", "accessToken", "refreshToken", "tdb-test-role-cache", "tdb-test-sandbox", "tdb-test-secret", "tdb-test-session"].contains { text.contains($0) }
        }
        func sandboxes() throws -> [String] { try files.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("aws-restart-") } }
        let discovered = try request("aws.catalog")["profiles"] as! [[String: Any]]
        let ids = Dictionary(uniqueKeysWithValues: discovered.map { ($0["name"] as! String, $0["id"] as! String) })
        let alpha = ids["alpha"]!, beta = ids["beta"]!, other = ids["other"]!, legacy = ids["legacy"]!

        // Catalog contract: one entry per session, sorted by name, metadata only.
        let initial = try request("aws.catalog")
        try check(sessions(initial).map { $0["name"] as? String ?? "?" } == ["", "other-team", "team"])
        let teamID = team(initial)["id"] as? String ?? ""
        try check(teamID.count == 64 && team(initial)["profileIds"] as? [String] == [alpha, beta].sorted())
        try check(team(initial)["state"] as? String == "signedIn" && team(initial)["canRestart"] as? Bool == true)
        try check(team(initial)["startURL"] as? String == "https://example.awsapps.com/start")
        try check(team(initial)["duration"] as? Double == SharedAWSSessionRecord.defaultDuration && team(initial)["durationSource"] as? String == "default")
        try check(team(initial)["signedInAt"] == nil && team(initial)["expectedEnd"] == nil && team(initial)["endedAt"] == nil)
        let legacyEntry = sessions(initial).first { $0["name"] as? String == "" } ?? [:]
        try check(legacyEntry["state"] as? String == "signedOut" && legacyEntry["canRestart"] as? Bool == false && legacyEntry["profileIds"] as? [String] == [legacy])
        let authentication = initial["authentication"] as? [String: [String: Any]] ?? [:]
        try check(authentication[alpha]?["sessionId"] as? String == teamID && authentication[beta]?["sessionId"] as? String == teamID)
        try check(authentication[other]?["sessionId"] as? String != nil && authentication[other]?["sessionId"] as? String != teamID)
        try check(try secretFree(initial))
        try check(try request("aws.source.enable", ["profileId": alpha])["error"] == nil)
        _ = try waitFor { state($0, alpha) == "ready" }

        // A bare refresh failure is a network failure when OIDC is
        // unreachable, and a confirmed session end when it is reachable.
        let failure = root.appendingPathComponent("check-failure")
        let unreachable = root.appendingPathComponent("aws-fixture/sso-unreachable")
        try Data("refresh".utf8).write(to: failure); try Data().write(to: unreachable)
        try check(try request("aws.check", ["profileId": beta, "manual": true])["accepted"] as? Bool == true)
        let offline = try waitFor { state($0, beta) == "networkUnavailable" }
        try check(team(offline)["state"] as? String == "signedIn" && team(offline)["endedAt"] == nil)
        try files.removeItem(at: unreachable)
        try check(try request("aws.check", ["profileId": beta, "manual": true])["accepted"] as? Bool == true)
        let ended = try waitFor { state($0, beta) == "signInRequired" }
        try check(team(ended)["state"] as? String == "signedOut" && team(ended)["endedAt"] is Double && team(ended)["canRestart"] as? Bool == false)
        // Without a known fresh start, an observed end teaches nothing.
        try check(team(ended)["durationSource"] as? String == "default")
        try files.removeItem(at: failure)

        // Signing in after a confirmed end starts a fresh, full session.
        let beforeSignIn = Date().timeIntervalSince1970
        try check(try request("aws.signIn.start", ["profileId": beta])["accepted"] as? Bool == true)
        let fresh = try waitFor { $0["signInProfile"] as? String == "" && state($0, alpha) == "ready" && state($0, beta) == "ready" }
        var firstStart = team(fresh)["signedInAt"] as? Double ?? 0
        try check(firstStart >= beforeSignIn && team(fresh)["expectedEnd"] as? Double == firstStart + SharedAWSSessionRecord.defaultDuration)
        try check(team(fresh)["endedAt"] == nil && team(fresh)["state"] as? String == "signedIn")
        // Signing in while that session is active reuses it, so its start
        // and expected end do not move.
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        try check(try request("aws.signIn.start", ["profileId": beta])["accepted"] as? Bool == true)
        let reused = try waitFor { $0["signInProfile"] as? String == "" && state($0, alpha) == "ready" && state($0, beta) == "ready" }
        try check(team(reused)["signedInAt"] as? Double == firstStart && team(reused)["state"] as? String == "signedIn")
        // A deliberate sign-out removes the token cache. Ending that way says
        // nothing about the session length, so nothing is learned.
        try files.removeItem(at: cacheFile("team"))
        try Data("auth".utf8).write(to: failure)
        try check(try request("aws.refresh", ["profileId": beta])["accepted"] as? Bool == true)
        let signedOutByUser = try waitFor { state($0, beta) == "signInRequired" }
        try check(team(signedOutByUser)["durationSource"] as? String == "default" && team(signedOutByUser)["duration"] as? Double == SharedAWSSessionRecord.defaultDuration && team(signedOutByUser)["state"] as? String == "signedOut")
        try files.removeItem(at: failure)
        try check(try request("aws.signIn.start", ["profileId": beta])["accepted"] as? Bool == true)
        let resumed = try waitFor { $0["signInProfile"] as? String == "" && state($0, alpha) == "ready" && state($0, beta) == "ready" && team($0)["state"] as? String == "signedIn" }
        firstStart = team(resumed)["signedInAt"] as? Double ?? 0
        try check(firstStart > 0 && team(resumed)["endedAt"] == nil)

        // AWS refusing a session this Mac timed says how long it lasted.
        func refuse() throws -> [String: Any] {
            try Data("auth".utf8).write(to: failure)
            defer { try? files.removeItem(at: failure) }
            try check(try request("aws.refresh", ["profileId": beta])["accepted"] as? Bool == true)
            return team(try waitFor { state($0, beta) == "signInRequired" })
        }
        // Signs in and makes the session look `age` seconds old.
        func timed(_ age: Double) throws -> Double {
            try check(try request("aws.signIn.start", ["profileId": beta])["accepted"] as? Bool == true)
            _ = try waitFor { $0["signInProfile"] as? String == "" && state($0, alpha) == "ready" && state($0, beta) == "ready" && team($0)["state"] as? String == "signedIn" }
            service.ageSignInForTesting(teamID, by: age)
            return team(try request("aws.catalog"))["signedInAt"] as? Double ?? 0
        }
        // An end within AWS's 15 minute minimum is a revocation or a
        // failure, not a session length. Nothing is learned from it.
        let revoked = try refuse()
        try check(revoked["duration"] as? Double == SharedAWSSessionRecord.defaultDuration && revoked["durationSource"] as? String == "default")
        try check(revoked["state"] as? String == "signedOut" && (revoked["endedAt"] as? Double ?? 0) >= firstStart)
        var almost = try timed(600)
        let almostEnded = try refuse()
        try check(almostEnded["duration"] as? Double == SharedAWSSessionRecord.defaultDuration && almostEnded["durationSource"] as? String == "default" && almostEnded["signedInAt"] as? Double == almost)
        // A session that ended at half the estimate or later shortens it to
        // the observed length, in whole 15 minute steps.
        almost = try timed(18_100)
        let shorter = try refuse()
        try check(shorter["duration"] as? Double == 18_000 && shorter["durationSource"] as? String == "learned" && shorter["expectedEnd"] as? Double == almost + 18_000)
        // One end at under half the estimate is treated as a one-off.
        _ = try timed(3_000)
        let oneOff = try refuse()
        try check(oneOff["duration"] as? Double == 18_000 && oneOff["durationSource"] as? String == "learned" && oneOff["state"] as? String == "signedOut")
        // A full-length session in between forgets it.
        _ = try timed(17_990)
        try check(try refuse()["duration"] as? Double == 18_000)
        _ = try timed(3_000)
        try check(try refuse()["duration"] as? Double == 18_000)
        // A second one in a row is a pattern: the estimate becomes the
        // longer of the two observed lengths.
        firstStart = try timed(4_600)
        let learned = try refuse()
        let learnedLength: Double = 4_500
        try check(learned["duration"] as? Double == learnedLength && learned["durationSource"] as? String == "learned")
        try check(learned["expectedEnd"] as? Double == firstStart + learnedLength)
        let endedAt = learned["endedAt"] as? Double ?? 0
        try check(endedAt >= firstStart && learned["state"] as? String == "signedOut")

        // A current token written after the end, as by `aws sso login` in a
        // terminal, is a new session. Enrolled profiles renew from it.
        try Data("external".utf8).write(to: root.appendingPathComponent("generation"))
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        try writeToken("team")
        let external = try waitFor { team($0)["state"] as? String == "signedIn" }
        let modified = ((try files.attributesOfItem(atPath: cacheFile("team").path)[.modificationDate] as? Date)?.timeIntervalSince1970) ?? 0
        let externalStart = team(external)["signedInAt"] as? Double ?? 0
        try check(abs(externalStart - modified) < 0.01 && externalStart > endedAt)
        try check(team(external)["endedAt"] == nil && state(external, beta) != "signInRequired")
        try check(team(external)["expectedEnd"] as? Double == externalStart + learnedLength)
        func renewed(_ id: String, _ key: String) throws -> Bool {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                if (try request("aws.credentials", ["profileId": id])["credentials"] as? [String: Any])?["AccessKeyId"] as? String == key { return true }
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            return false
        }
        try check(try renewed(alpha, "tdb-test-access-key-external") && renewed(beta, "tdb-test-access-key-external"))
        _ = try waitFor { state($0, alpha) == "ready" && state($0, beta) == "ready" }

        // A custom duration is authoritative. Evidence never overrides it,
        // and resetting returns to the AWS default.
        try check(try request("aws.session.configure", ["sessionId": teamID, "duration": 3600])["error"] == nil)
        let custom = try request("aws.catalog")
        try check(team(custom)["duration"] as? Double == 3600 && team(custom)["durationSource"] as? String == "custom")
        try check(team(custom)["expectedEnd"] as? Double == externalStart + 3600)
        try Data("auth".utf8).write(to: failure)
        try check(try request("aws.refresh", ["profileId": beta])["accepted"] as? Bool == true)
        let customEnded = try waitFor { state($0, beta) == "signInRequired" }
        try check(team(customEnded)["duration"] as? Double == 3600 && team(customEnded)["durationSource"] as? String == "custom" && team(customEnded)["endedAt"] is Double)
        try files.removeItem(at: failure)
        let invalid: [[String: Any]] = [["sessionId": teamID, "duration": 899], ["sessionId": teamID, "duration": 7_776_001], ["sessionId": teamID, "duration": "3600"],
                                        ["sessionId": teamID, "duration": true], ["sessionId": teamID, "duration": -900], ["sessionId": "team", "duration": 3600],
                                        ["duration": 3600], ["sessionId": String(repeating: "a", count: 64), "duration": 3600]]
        for payload in invalid { try check(try request("aws.session.configure", payload)["error"] != nil) }
        try check(team(try request("aws.catalog"))["duration"] as? Double == 3600)
        try check(try request("aws.session.configure", ["ssoSessionId": teamID, "duration": 7_776_000])["error"] == nil)
        try check(team(try request("aws.catalog"))["duration"] as? Double == 7_776_000)
        try check(try request("aws.session.configure", ["sessionId": teamID, "duration": 0])["error"] == nil)
        let reset = try request("aws.catalog")
        try check(team(reset)["duration"] as? Double == SharedAWSSessionRecord.defaultDuration && team(reset)["durationSource"] as? String == "default")
        try check(try request("aws.session.configure", ["sessionId": teamID, "duration": 5400])["error"] == nil)
        try check(try request("aws.session.configure", ["sessionId": teamID])["error"] == nil)
        try check(team(try request("aws.catalog"))["durationSource"] as? String == "default")
        // Records persist, and documents from before session tracking decode.
        let serviceFile = root.appendingPathComponent("aws-service.json")
        let saved = try JSONDecoder().decode(SharedAWSLocalDocument.self, from: Data(contentsOf: serviceFile))
        try check(saved.sessions?[teamID]?.signedInAt == externalStart && saved.sessions?[teamID]?.durationSource == "default")
        try check(try JSONDecoder().decode(SharedAWSLocalDocument.self, from: Data(#"{"sources":{}}"#.utf8)).sessions == nil)
        try check(try JSONDecoder().decode(SharedAWSSessionRecord.self, from: Data(#"{"signedInAt":5}"#.utf8)) == { var r = SharedAWSSessionRecord(); r.signedInAt = 5; return r }())
        try check(!String(decoding: try Data(contentsOf: serviceFile), as: UTF8.self).contains("tdb-test-sso-token"))
        service = SharedAWSService(root: root)
        try check(team(try request("aws.catalog"))["signedInAt"] as? Double == externalStart)

        // Restart: reach signed in again, then validate restart inputs.
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        try writeToken("team")
        let ready = try waitFor { team($0)["state"] as? String == "signedIn" }
        let readyStart = team(ready)["signedInAt"] as? Double ?? 0
        try check(team(ready)["canRestart"] as? Bool == true)
        for payload: [String: Any] in [["profileId": beta, "restart": "yes"], ["profileId": beta, "restart": 1], ["profileId": legacy, "restart": true]] {
            try check(try request("aws.signIn.start", payload)["error"] != nil)
        }
        try check(try request("aws.catalog")["signInProfile"] as? String == "")
        let restartCalls = root.appendingPathComponent("restart-calls.jsonl")
        func calls() throws -> [[String: Any]] {
            guard files.fileExists(atPath: restartCalls.path) else { return [] }
            return try String(contentsOf: restartCalls, encoding: .utf8).split(separator: "\n").compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }
        let otherBytes = try Data(contentsOf: cacheFile("other-team"))
        let teamName = cacheFile("team").lastPathComponent
        // Foundation's symlink resolution drops /private, unlike Python's.
        let resolvedRoot = realpath(root.path, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) } ?? root.path

        // Cancel while the restart is ending the old session: the sandbox is
        // removed, logout never runs, and the real token cache is untouched.
        let restartDelay = root.appendingPathComponent("restart-delay")
        try Data().write(to: restartDelay)
        let teamBytes = try Data(contentsOf: cacheFile("team"))
        try check(try request("aws.signIn.start", ["profileId": beta, "restart": true])["accepted"] as? Bool == true)
        try check(try waitForFile(root.appendingPathComponent("restart-started")))
        let restarting = try request("aws.catalog")
        try check(restarting["phase"] as? String == SharedAWSService.restartPhase)
        try check(team(restarting)["state"] as? String == "signingIn" && team(restarting)["canRestart"] as? Bool == false)
        let pending = try sandboxes()
        try check(pending.count == 1)
        let sandbox = root.appendingPathComponent(pending.first ?? "missing")
        try check((try files.attributesOfItem(atPath: sandbox.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        try check(try files.contentsOfDirectory(atPath: sandbox.appendingPathComponent(".aws/sso/cache").path) == [teamName])
        try check((try files.attributesOfItem(atPath: sandbox.appendingPathComponent(".aws/sso/cache/" + teamName).path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try check(try request("aws.signIn.cancel", ["profileId": beta])["accepted"] as? Bool == true)
        try check(!files.fileExists(atPath: sandbox.path))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        try check(try sandboxes().isEmpty && !files.fileExists(atPath: sandbox.path))
        try check(try calls().map { $0["operation"] as? String ?? "" } == ["configure export-credentials"])
        try check(try Data(contentsOf: cacheFile("team")) == teamBytes)
        let cancelled = try request("aws.catalog")
        try check(cancelled["signInProfile"] as? String == "" && team(cancelled)["state"] as? String == "signedIn" && team(cancelled)["signedInAt"] as? Double == readyStart)
        try files.removeItem(at: restartDelay)
        try files.removeItem(at: root.appendingPathComponent("restart-started"))
        try files.removeItem(at: restartCalls)

        // A completed restart logs out only this session from a sandbox,
        // then signs in with the real HOME, so the new session is fresh.
        let fixtureCalls = root.appendingPathComponent("fixture-calls.jsonl")
        func loginCalls() throws -> [[String: Any]] {
            try String(contentsOf: fixtureCalls, encoding: .utf8).split(separator: "\n").compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }.filter { $0["operation"] as? String == "sso" }
        }
        let loginsBefore = try loginCalls().count
        let beforeRestart = Date().timeIntervalSince1970
        try check(try request("aws.signIn.start", ["profileId": beta, "restart": true])["accepted"] as? Bool == true)
        let restarted = try waitFor { $0["signInProfile"] as? String == "" && team($0)["state"] as? String == "signedIn" }
        let steps = try calls()
        try check(steps.map { $0["operation"] as? String ?? "" } == ["configure export-credentials", "sso logout", "logout-api"])
        let sandboxHome = steps.first?["home"] as? String ?? ""
        try check(sandboxHome.hasPrefix(resolvedRoot + "/aws-restart-") && steps[1]["home"] as? String == sandboxHome)
        try check(steps[0]["files"] as? [String] == [teamName] && steps[1]["files"] as? [String] == [teamName])
        try check(steps[2]["refreshed"] as? [Bool] == [true])
        try check(try sandboxes().isEmpty)
        try check(try Data(contentsOf: cacheFile("other-team")) == otherBytes)
        try check(try Data(contentsOf: roleFile) == roleBytes)
        try check(files.fileExists(atPath: cacheFile("team").path) && (try Data(contentsOf: cacheFile("team"))) != teamBytes)
        let logins = try loginCalls()
        try check(logins.count == loginsBefore + 1 && logins.last?["session"] as? String == "team")
        let restartStart = team(restarted)["signedInAt"] as? Double ?? 0
        try check(restartStart >= beforeRestart && restartStart > readyStart && team(restarted)["endedAt"] == nil)
        try check(try request("aws.credentials", ["profileId": alpha])["credentials"] is [String: Any])
        try check(try secretFree(restarted))
        _ = try waitFor { state($0, alpha) == "ready" && state($0, beta) == "ready" }
        try files.removeItem(at: restartCalls)

        // When the old session cannot be ended, sign-in still proceeds but
        // reuses it, so its known start time is kept.
        try Data().write(to: root.appendingPathComponent("restart-refresh-fail"))
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        try check(try request("aws.signIn.start", ["profileId": beta, "restart": true])["accepted"] as? Bool == true)
        let unended = try waitFor { $0["signInProfile"] as? String == "" && team($0)["state"] as? String == "signedIn" }
        try check(try calls().map { $0["operation"] as? String ?? "" } == ["configure export-credentials"])
        try check(team(unended)["signedInAt"] as? Double == restartStart && (try sandboxes()).isEmpty)
        try check(try Data(contentsOf: cacheFile("other-team")) == otherBytes && (try Data(contentsOf: roleFile)) == roleBytes)
        try files.removeItem(at: root.appendingPathComponent("restart-refresh-fail"))
        try files.removeItem(at: restartCalls)
        _ = try waitFor { state($0, alpha) == "ready" && state($0, beta) == "ready" }

        // A failed logout also falls back to an ordinary, reused sign-in.
        try Data().write(to: root.appendingPathComponent("restart-logout-fail"))
        try check(try request("aws.signIn.start", ["profileId": beta, "restart": true])["accepted"] as? Bool == true)
        let notLoggedOut = try waitFor { $0["signInProfile"] as? String == "" && team($0)["state"] as? String == "signedIn" }
        try check(try calls().map { $0["operation"] as? String ?? "" } == ["configure export-credentials", "sso logout"])
        try check(team(notLoggedOut)["signedInAt"] as? Double == restartStart && (try sandboxes()).isEmpty)
        try files.removeItem(at: root.appendingPathComponent("restart-logout-fail"))
        return count
    }

    // The sign-ins catalog, signing in to a session with no profiles, adding
    // and editing sign-ins and profiles, listing accounts and roles, and the
    // automatic access checks, using only disposable fixture files, the fake
    // AWS CLI and a loopback stand-in for the access portal.
    private static func management(root: URL, fake: URL) throws -> Int {
        var count = 0
        func check(_ result: @autoclosure () throws -> Bool, line: UInt = #line) throws {
            guard try result() else { throw PeerFailure("An AWS profile management flow regression failed after \(count) checks at source line \(line).") }; count += 1
        }
        let files = FileManager.default
        try files.createDirectory(at: root.appendingPathComponent("aws-fixture"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let cli = root.appendingPathComponent("aws")
        try files.copyItem(at: fake, to: cli)
        setenv("TERMINALDB_AWS_QA_EXECUTABLE", cli.path, 1)
        try Data().write(to: root.appendingPathComponent("capture-config"))
        let config = root.appendingPathComponent("aws-fixture/config")
        let untouched = "# Kept comment.\n[profile static-fixture]\naws_access_key_id = tdb-test-static-access\naws_secret_access_key = tdb-test-static-secret\nunknown_setting = kept\n\n"
        let original = untouched +
            "[profile alpha]\nsso_session = team\nsso_account_id = 123456789012\nsso_role_name = ReadOnly\nregion = us-east-1\n\n" +
            "[profile legacy]\nsso_start_url = https://legacy.awsapps.com/start\nsso_region = us-east-1\nsso_account_id = 123456789012\nsso_role_name = Legacy\n\n" +
            "[profile web]\nlogin_session = arn:aws:iam::123456789012:user/synthetic-web\nregion = us-east-1\n\n" +
            "[sso-session team]\nsso_start_url = https://example.awsapps.com/start\nsso_region = us-east-1\n\n" +
            "[sso-session empty]\nsso_start_url = https://empty.awsapps.com/start\nsso_region = us-west-2\n"
        try Data(original.utf8).write(to: config)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        func text() throws -> String { try String(contentsOf: config, encoding: .utf8) }
        let service = SharedAWSService(root: root)
        func request(_ operation: String, _ payload: [String: Any] = [:]) throws -> [String: Any] {
            var response: [String: Any]?
            service.handle(operation, payload: payload) { response = $0 }
            let deadline = Date().addingTimeInterval(15)
            while response == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            guard let response else { throw PeerFailure("The synthetic AWS management operation did not finish.") }
            return response
        }
        func waitFor(_ condition: ([String: Any]) -> Bool, line: UInt = #line) throws -> [String: Any] {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                let catalog = try request("aws.catalog")
                if condition(catalog) { return catalog }
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            throw PeerFailure("A synthetic AWS sign-in did not reach its expected state (source line \(line)).")
        }
        func waitForFile(_ url: URL) throws -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while !files.fileExists(atPath: url.path) && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            return files.fileExists(atPath: url.path)
        }
        func settle(_ seconds: Double = 0.5) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
        func signIns(_ catalog: [String: Any]) -> [[String: Any]] { catalog["signIns"] as? [[String: Any]] ?? [] }
        func titles(_ catalog: [String: Any]) -> [String] {
            signIns(catalog).map { ($0["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? ($0["detail"] as? String ?? "?") }
        }
        func signIn(_ catalog: [String: Any], _ title: String) -> [String: Any] {
            signIns(catalog).first { ($0["name"] as? String == title) || ($0["name"] as? String == "" && $0["detail"] as? String == title) } ?? [:]
        }
        func profileIDs(_ catalog: [String: Any]) -> [String: String] {
            var result: [String: String] = [:]
            for profile in catalog["profiles"] as? [[String: Any]] ?? [] { result[profile["name"] as? String ?? ""] = profile["id"] as? String }
            return result
        }
        func state(_ catalog: [String: Any], _ id: String) -> String? { (catalog["sourceChecks"] as? [String: [String: Any]])?[id]?["state"] as? String }
        func checkedAt(_ catalog: [String: Any], _ id: String) -> Double? { (catalog["sourceChecks"] as? [String: [String: Any]])?[id]?["checkedAt"] as? Double }
        func same(_ value: Any?, _ expected: [String: Any]) -> Bool { (value as? [String: Any]).map { NSDictionary(dictionary: $0).isEqual(to: expected) } ?? false }
        func secretFree(_ value: [String: Any]) throws -> Bool {
            let text = String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
            return !["tdb-test-sso-token", "tdb-test-refresh", "tdb-test-login", "accessToken", "refreshToken", "dpopKey", "idToken", "tdb-test-secret", "tdb-test-session", "tdb-test-static", "tdb-test-client", "tdb-test-expired", "clientSecret"].contains { text.contains($0) }
        }
        let callPath = root.appendingPathComponent("fixture-calls.jsonl")
        func calls() -> [[String: Any]] {
            guard let data = try? Data(contentsOf: callPath) else { return [] }
            return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        }
        func exports(_ profile: String) -> Int { calls().filter { $0["operation"] as? String == "configure" && $0["profile"] as? String == profile }.count }
        func pendingFiles() throws -> [String] {
            ((try? files.contentsOfDirectory(atPath: root.appendingPathComponent("aws-profiles").path)) ?? []).filter { $0.hasPrefix("pending-login-") }
        }

        // The catalog lists every sign-in: named, legacy, named with no
        // profiles yet, and console login. Sorted by what a list shows.
        let initial = try request("aws.catalog")
        let ids = profileIDs(initial)
        guard let alpha = ids["alpha"], let legacy = ids["legacy"], let web = ids["web"] else { throw PeerFailure("The synthetic AWS profiles were not discovered.") }
        try check(titles(initial) == ["empty", "legacy.awsapps.com", "team", "web"])
        let emptyEntry = signIn(initial, "empty"), legacyEntry = signIn(initial, "legacy.awsapps.com"), teamEntry = signIn(initial, "team"), webEntry = signIn(initial, "web")
        let emptyID = emptyEntry["id"] as? String ?? "", legacyID = legacyEntry["id"] as? String ?? "", teamID = teamEntry["id"] as? String ?? ""
        try check(Set([emptyID, legacyID, teamID, web]).count == 4 && [emptyID, legacyID, teamID].allSatisfy { $0.count == 64 })
        try check(emptyEntry["kind"] as? String == "sso" && (emptyEntry["profileIds"] as? [String])?.isEmpty == true && emptyEntry["state"] as? String == "signedOut")
        try check(emptyEntry["detail"] as? String == "empty.awsapps.com" && emptyEntry["startURL"] as? String == "https://empty.awsapps.com/start" && emptyEntry["region"] as? String == "us-west-2")
        try check(same(emptyEntry["start"], ["ssoSession": "empty"]) && emptyEntry["canRestart"] as? Bool == false && emptyEntry["canConfigure"] as? Bool == true && emptyEntry["editable"] as? Bool == true)
        try check(emptyEntry["endIsEstimate"] as? Bool == true && emptyEntry["duration"] as? Double == SharedAWSSessionRecord.defaultDuration && emptyEntry["durationSource"] as? String == "default")
        try check(emptyEntry["signedInAt"] == nil && emptyEntry["expectedEnd"] == nil && emptyEntry["endedAt"] == nil)
        try check(legacyEntry["name"] as? String == "" && legacyEntry["profileIds"] as? [String] == [legacy] && legacyEntry["state"] as? String == "signedOut")
        try check(same(legacyEntry["start"], ["profileId": legacy, "enroll": false]) && legacyEntry["canRestart"] as? Bool == false && legacyEntry["editable"] as? Bool == true)
        try check(teamEntry["profileIds"] as? [String] == [alpha] && same(teamEntry["start"], ["ssoSession": "team"]) && teamEntry["state"] as? String == "signedOut")
        try check(webEntry["id"] as? String == web && webEntry["kind"] as? String == "console" && webEntry["detail"] as? String == "synthetic-web" && webEntry["profileIds"] as? [String] == [web])
        // A console sign-in's end is an estimate too: 12 hours unless the
        // user says otherwise, and no end at all before a sign-in is seen.
        try check(webEntry["state"] as? String == "signedOut" && webEntry["endIsEstimate"] as? Bool == true && webEntry["expectedEnd"] == nil && webEntry["signedInAt"] == nil && webEntry["endedAt"] == nil)
        try check(webEntry["canRestart"] as? Bool == false && webEntry["canConfigure"] as? Bool == true && webEntry["editable"] as? Bool == true)
        try check(webEntry["durationSource"] as? String == "default" && webEntry["duration"] as? Double == 43_200 && SharedAWSSessionRecord.consoleDefaultDuration == 43_200)
        try check(same(webEntry["start"], ["profileId": web, "enroll": false]))
        try check(initial["configWritable"] as? Bool == true && initial["configIssue"] as? String == "" && initial["pendingSignIn"] == nil)
        try check(initial["phase"] as? String == "" && initial["phaseNeedsAttention"] as? Bool == false)
        // The folder of copies kept before each edit is named, and is there
        // to be shown before any edit has been made.
        let backupFolder = root.appendingPathComponent("aws-profiles/backups")
        var isFolder: ObjCBool = false
        try check(initial["configBackupDirectory"] as? String == backupFolder.path && files.fileExists(atPath: backupFolder.path, isDirectory: &isFolder) && isFolder.boolValue)
        try check((try files.attributesOfItem(atPath: backupFolder.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700 && (try files.contentsOfDirectory(atPath: backupFolder.path)).isEmpty)
        try check((try files.attributesOfItem(atPath: root.appendingPathComponent("aws-profiles").path)[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        var statusBackups: String?
        let statusBackupsDeadline = Date().addingTimeInterval(5)
        while statusBackups == nil && Date() < statusBackupsDeadline {
            statusBackups = (service.status()["catalog"] as? [String: Any])?["configBackupDirectory"] as? String
            if statusBackups == nil { settle(0.05) }
        }
        try check(statusBackups == backupFolder.path)
        // A paired Mac is never told a path on this one.
        try check(SharedAWSRemotePolicy.reply(initial, local: false)["configBackupDirectory"] == nil && SharedAWSRemotePolicy.reply(initial, local: true)["configBackupDirectory"] as? String == backupFolder.path)
        try check((SharedAWSRemotePolicy.reply(service.status(), local: false)["catalog"] as? [String: Any])?["configBackupDirectory"] == nil && (SharedAWSRemotePolicy.reply(service.status(), local: false)["catalog"] as? [String: Any])?["configWritable"] as? Bool == true)
        // Removed, it is made again the next time it is asked for.
        try files.removeItem(at: backupFolder)
        try check(try request("aws.catalog")["configBackupDirectory"] as? String == backupFolder.path && files.fileExists(atPath: backupFolder.path))
        // The older per-session view still lists sessions that have profiles.
        try check((initial["ssoSessions"] as? [[String: Any]])?.map { $0["name"] as? String ?? "?" } == ["", "team"])
        try check(try secretFree(initial))
        // The status cache every window reads carries the same sign-ins.
        var statusSignIns: [[String: Any]] = []
        let statusDeadline = Date().addingTimeInterval(5)
        while statusSignIns.count != 4 && Date() < statusDeadline {
            statusSignIns = (service.status()["catalog"] as? [String: Any])?["signIns"] as? [[String: Any]] ?? []
            if statusSignIns.count != 4 { settle(0.05) }
        }
        try check(statusSignIns.map { $0["id"] as? String ?? "" } == signIns(initial).map { $0["id"] as? String ?? "" })
        try check(same(statusSignIns.first?["start"], ["ssoSession": "empty"]))

        // Nothing is checked while every sign-in is signed out, however long ago.
        service.runAccessCheckPass(now: Date().timeIntervalSince1970 + 7200)
        settle()
        try check(calls().isEmpty && (try request("aws.catalog")["sourceChecks"] as? [String: Any])?.isEmpty == true)

        // Signing in to a session that has no profiles. Its browser sign-in
        // sees a private configuration holding that session and nothing else.
        let delay = root.appendingPathComponent("signin-delay"), started = root.appendingPathComponent("signin-started")
        try Data().write(to: delay)
        let emptyStart = try request("aws.signIn.start", ["ssoSession": "empty"])
        try check(emptyStart["accepted"] as? Bool == true && UUID(uuidString: emptyStart["signInAttempt"] as? String ?? "") != nil)
        try check(try waitForFile(started))
        let during = try request("aws.catalog")
        try check(signIn(during, "empty")["state"] as? String == "signingIn" && during["signInProfile"] as? String == emptyID)
        try check(during["signInAttempt"] as? String == emptyStart["signInAttempt"] as? String && signIn(during, "team")["state"] as? String == "signedOut")
        // The configuration is not edited underneath a browser sign-in.
        try check((try request("aws.signIn.save", ["name": "blocked", "startURL": "https://blocked.awsapps.com/start", "region": "us-east-1"])["error"] as? String)?.contains("Complete or cancel") == true)
        try check((try request("aws.signIn.start", ["ssoSession": "team"])["error"] as? String)?.contains("already open") == true)
        let emptySignedIn = try waitFor { signIn($0, "empty")["state"] as? String == "signedIn" }
        try files.removeItem(at: delay); try files.removeItem(at: started)
        let emptyAfter = signIn(emptySignedIn, "empty")
        let emptyStartTime = emptyAfter["signedInAt"] as? Double ?? 0
        try check(abs(emptyStartTime - Date().timeIntervalSince1970) < 30 && emptyAfter["expectedEnd"] as? Double == emptyStartTime + SharedAWSSessionRecord.defaultDuration)
        try check(emptyAfter["endIsEstimate"] as? Bool == true && emptyAfter["canRestart"] as? Bool == false && (emptyAfter["profileIds"] as? [String])?.isEmpty == true)
        try check(emptySignedIn["signInProfile"] as? String == "" && (emptySignedIn["sources"] as? [String])?.isEmpty == true)
        let emptyLogin = calls()
        try check(emptyLogin.count == 1 && emptyLogin[0]["operation"] as? String == "sso" && emptyLogin[0]["session"] as? String == "empty")
        try check(emptyLogin[0]["config"] as? String == "[sso-session empty]\nsso_start_url = https://empty.awsapps.com/start\nsso_region = us-west-2\nsso_registration_scopes = sso:account:access\n")
        try check(try text() == original)
        // Restarting a session needs one of its profiles to end the old one.
        try check((try request("aws.signIn.start", ["ssoSession": "empty", "restart": true])["error"] as? String)?.contains("Add a profile") == true)
        for invalid in [["ssoSession": "missing"], ["ssoSession": "empty", "profileId": alpha], ["ssoSession": 7], ["ssoSession": "empty", "enroll": "yes"]] as [[String: Any]] {
            try check(try request("aws.signIn.start", invalid)["error"] != nil)
        }
        // Its length can be set like any other session's.
        try check(signIn(try request("aws.session.configure", ["ssoSessionId": emptyID, "duration": 7200]), "empty")["expectedEnd"] as? Double == emptyStartTime + 7200)

        // Signing in to a session by name checks its profiles once and
        // shares none of them.
        try check(try request("aws.signIn.start", ["ssoSession": "team"])["accepted"] as? Bool == true)
        let teamChecked = try waitFor { state($0, alpha) == "ready" }
        try check(signIn(teamChecked, "team")["state"] as? String == "signedIn" && signIn(teamChecked, "team")["canRestart"] as? Bool == true)
        try check((teamChecked["sources"] as? [String])?.isEmpty == true && (teamChecked["accounts"] as? [[String: Any]])?.isEmpty == true && (teamChecked["installed"] as? [[String: Any]])?.isEmpty == true)
        try check(exports("alpha") == 1 && (try text()) == original)
        // Profiles of sign-ins that are still signed out were left alone.
        settle()
        let afterTeam = try request("aws.catalog")
        try check(state(afterTeam, legacy) == nil && state(afterTeam, web) == nil && exports("legacy") == 0 && exports("web") == 0)

        // The hourly recheck. A fresh result is not repeated, an hour-old one
        // is, and a signed-out sign-in's profiles are never checked.
        let firstCheck = checkedAt(afterTeam, alpha) ?? 0
        service.runAccessCheckPass(now: Date().timeIntervalSince1970 + 300)
        settle()
        try check(exports("alpha") == 1 && checkedAt(try request("aws.catalog"), alpha) == firstCheck)
        // Credentials that are about to expire, or have (the fixture's last
        // 10 minutes, a console login's 15), do not bring the check forward.
        for later in [500.0, 590, 900, 3500] {
            service.runAccessCheckPass(now: Date().timeIntervalSince1970 + later)
        }
        settle()
        try check(exports("alpha") == 1 && checkedAt(try request("aws.catalog"), alpha) == firstCheck)
        service.runAccessCheckPass(now: Date().timeIntervalSince1970 + SharedAWSService.accessRecheckInterval + 1)
        let rechecked = try waitFor { state($0, alpha) == "ready" && (checkedAt($0, alpha) ?? 0) > firstCheck }
        try check(exports("alpha") == 2 && exports("legacy") == 0 && exports("web") == 0)
        try check((rechecked["sources"] as? [String])?.isEmpty == true && state(rechecked, legacy) == nil && state(rechecked, web) == nil)

        // A sign-in made outside TerminalDB is noticed, and its profiles are
        // checked once without sharing them.
        let ssoCache = root.appendingPathComponent(".aws/sso/cache")
        func cacheFile(_ key: String) -> URL {
            ssoCache.appendingPathComponent(Insecure.SHA1.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
        }
        func writeToken(_ key: String, url: String, expires: Double = 3600, access: String = "tdb-test-sso-token",
                        refresh: String = "tdb-test-refresh-token", region: String = "us-east-1", registered: Bool = false, registration: Double = 86_400) throws {
            var value: [String: Any] = ["accessToken": access, "refreshToken": refresh, "startUrl": url,
                                        "region": region, "expiresAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(expires))]
            if registered {
                value["clientId"] = "tdb-test-client"; value["clientSecret"] = "tdb-test-client-secret"
                value["registrationExpiresAt"] = ISO8601DateFormatter().string(from: Date().addingTimeInterval(registration))
            }
            try JSONSerialization.data(withJSONObject: value).write(to: cacheFile(key))
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cacheFile(key).path)
        }
        try writeToken("https://legacy.awsapps.com/start", url: "https://legacy.awsapps.com/start")
        let external = try waitFor { state($0, legacy) == "ready" }
        try check(signIn(external, "legacy.awsapps.com")["state"] as? String == "signedIn" && (external["sources"] as? [String])?.isEmpty == true)
        try check(exports("legacy") == 1 && signIn(external, "legacy.awsapps.com")["signedInAt"] == nil)

        // A check that finds the session ended marks the sign-in signed out,
        // and nothing is checked again until someone signs in.
        let failure = root.appendingPathComponent("check-failure")
        try Data("auth".utf8).write(to: failure)
        service.runAccessCheckPass(now: Date().timeIntervalSince1970 + SharedAWSService.accessRecheckInterval + 1)
        let ended = try waitFor { state($0, alpha) == "signInRequired" && state($0, legacy) == "signInRequired" }
        try check(signIn(ended, "team")["state"] as? String == "signedOut" && signIn(ended, "legacy.awsapps.com")["state"] as? String == "signedOut")
        try files.removeItem(at: failure)
        let endedExports = exports("alpha") + exports("legacy")
        service.runAccessCheckPass(now: Date().timeIntervalSince1970 + 3 * SharedAWSService.accessRecheckInterval)
        settle()
        try check(exports("alpha") + exports("legacy") == endedExports)
        try check(try request("aws.signIn.start", ["ssoSession": "team"])["accepted"] as? Bool == true)
        _ = try waitFor { state($0, alpha) == "ready" && signIn($0, "team")["state"] as? String == "signedIn" }

        // An existing console-login profile signs in without being shared.
        try check(try request("aws.signIn.start", ["profileId": web, "enroll": false])["accepted"] as? Bool == true)
        let webSignedIn = try waitFor { signIn($0, "web")["state"] as? String == "signedIn" && state($0, web) == "ready" }
        try check((webSignedIn["sources"] as? [String])?.isEmpty == true && abs((signIn(webSignedIn, "web")["signedInAt"] as? Double ?? 0) - Date().timeIntervalSince1970) < 30)
        let webStart = signIn(webSignedIn, "web")["signedInAt"] as? Double ?? 0
        try check(signIn(webSignedIn, "web")["expectedEnd"] as? Double == webStart + 43_200 && signIn(webSignedIn, "web")["endIsEstimate"] as? Bool == true)
        try check(signIn(webSignedIn, "web")["endedAt"] == nil && signIn(webSignedIn, "web")["durationSource"] as? String == "default")
        try check(try secretFree(webSignedIn) && text() == original)
        // The status cache every window reads carries the console estimate.
        var statusWeb: [String: Any] = [:]
        let statusWebDeadline = Date().addingTimeInterval(5)
        while statusWeb["expectedEnd"] == nil && Date() < statusWebDeadline {
            statusWeb = ((service.status()["catalog"] as? [String: Any])?["signIns"] as? [[String: Any]] ?? []).first { $0["id"] as? String == web } ?? [:]
            if statusWeb["expectedEnd"] == nil { settle(0.05) }
        }
        try check(statusWeb["expectedEnd"] as? Double == webStart + 43_200 && statusWeb["signedInAt"] as? Double == webStart && statusWeb["endIsEstimate"] as? Bool == true)
        try check(statusWeb["duration"] as? Double == 43_200 && statusWeb["durationSource"] as? String == "default" && statusWeb["canConfigure"] as? Bool == true)

        // Its length is set and reset like an SSO session's, by sign-in id.
        let webCustom = signIn(try request("aws.session.configure", ["ssoSessionId": web, "duration": 7200]), "web")
        try check(webCustom["duration"] as? Double == 7200 && webCustom["durationSource"] as? String == "custom" && webCustom["expectedEnd"] as? Double == webStart + 7200)
        for invalid in [60, 7_776_001, "7200", true] as [Any] {
            try check(try request("aws.session.configure", ["ssoSessionId": web, "duration": invalid])["error"] != nil)
        }
        try check(try request("aws.session.configure", ["ssoSessionId": String(repeating: "0", count: 64), "duration": 7200])["error"] != nil)
        try check(signIn(try request("aws.session.configure", ["sessionId": web, "duration": 900]), "web")["expectedEnd"] as? Double == webStart + 900)
        try check(signIn(try request("aws.session.configure", ["ssoSessionId": web, "duration": 7_776_000]), "web")["duration"] as? Double == 7_776_000)
        _ = try request("aws.session.configure", ["ssoSessionId": web, "duration": 7200])
        // AWS refusing the sign-in ends it. A chosen length is never replaced
        // by a learned one.
        let loginCache = root.appendingPathComponent(".aws/login/cache/" + SHA256.hash(data: Data("arn:aws:iam::123456789012:user/synthetic-web".utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
        try check(files.fileExists(atPath: loginCache.path))
        func refuseWeb() throws -> [String: Any] {
            try Data("auth".utf8).write(to: failure)
            defer { try? files.removeItem(at: failure) }
            try check(try request("aws.check", ["profileId": web, "manual": true])["accepted"] as? Bool == true)
            return signIn(try waitFor { state($0, web) == "signInRequired" }, "web")
        }
        func signInWeb() throws -> [String: Any] {
            try check(try request("aws.signIn.start", ["profileId": web, "enroll": false])["accepted"] as? Bool == true)
            return signIn(try waitFor { signIn($0, "web")["state"] as? String == "signedIn" && state($0, web) == "ready" }, "web")
        }
        let webEnded = try refuseWeb()
        try check(webEnded["state"] as? String == "signedOut" && abs((webEnded["endedAt"] as? Double ?? 0) - Date().timeIntervalSince1970) < 30)
        try check(webEnded["duration"] as? Double == 7200 && webEnded["durationSource"] as? String == "custom" && webEnded["signedInAt"] as? Double == webStart)
        // Signed out, it is not checked again on its own.
        let endedWebExports = exports("web")
        service.runAccessCheckPass(now: Date().timeIntervalSince1970 + 3 * SharedAWSService.accessRecheckInterval)
        settle()
        try check(exports("web") == endedWebExports)
        // `aws login` run in a terminal is noticed from the login cache. The
        // new sign-in is timed from when that file was written.
        settle(0.05)
        let loginBytes = try Data(contentsOf: loginCache)
        try loginBytes.write(to: loginCache)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: loginCache.path)
        let webExternal = signIn(try waitFor { signIn($0, "web")["state"] as? String == "signedIn" && state($0, web) == "ready" }, "web")
        let externalStart = webExternal["signedInAt"] as? Double ?? 0
        let written = ((try files.attributesOfItem(atPath: loginCache.path))[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        try check(abs(externalStart - written) < 0.01 && externalStart > (webEnded["endedAt"] as? Double ?? .infinity) && webExternal["endedAt"] == nil)
        try check(webExternal["expectedEnd"] as? Double == externalStart + 7200 && exports("web") == endedWebExports + 1)
        try check((try request("aws.catalog")["sources"] as? [String])?.isEmpty == true)
        // Resetting to automatic means 12 hours for a console sign-in.
        for reset in [["ssoSessionId": web], ["ssoSessionId": web, "duration": 0], ["ssoSessionId": web, "duration": NSNull()]] as [[String: Any]] {
            _ = try request("aws.session.configure", ["ssoSessionId": web, "duration": 3600])
            let automatic = signIn(try request("aws.session.configure", reset), "web")
            try check(automatic["duration"] as? Double == 43_200 && automatic["durationSource"] as? String == "default" && automatic["expectedEnd"] as? Double == externalStart + 43_200)
        }
        // The write time of the cache can be later than the real sign-in, so
        // a sign-in noticed this way teaches nothing about the length.
        let externalEnded = try refuseWeb()
        try check(externalEnded["state"] as? String == "signedOut" && externalEnded["duration"] as? Double == 43_200 && externalEnded["durationSource"] as? String == "default")
        // A deliberate sign-out (the login cache is gone) teaches nothing either.
        let timed = try signInWeb()
        try check((timed["signedInAt"] as? Double ?? 0) > externalStart && timed["endedAt"] == nil && timed["expectedEnd"] as? Double == (timed["signedInAt"] as? Double ?? 0) + 43_200)
        try files.removeItem(at: loginCache)
        let loggedOut = try refuseWeb()
        try check(loggedOut["state"] as? String == "signedOut" && loggedOut["endedAt"] != nil && loggedOut["duration"] as? Double == 43_200 && loggedOut["durationSource"] as? String == "default")
        // A sign-in timed here and then refused by AWS early shortens the
        // estimate, in whole 15 minute steps.
        // Under AWS's 15 minute minimum, nothing is learned.
        _ = try signInWeb()
        let revokedWeb = try refuseWeb()
        try check(revokedWeb["duration"] as? Double == 43_200 && revokedWeb["durationSource"] as? String == "default" && revokedWeb["endedAt"] != nil)
        let relearn = try signInWeb()
        service.ageSignInForTesting(web, by: 30_000)
        let learned = try refuseWeb()
        try check(learned["duration"] as? Double == 29_700 && learned["durationSource"] as? String == "learned")
        try check(learned["expectedEnd"] as? Double == (relearn["signedInAt"] as? Double ?? 0) - 30_000 + 29_700 && learned["endedAt"] != nil)
        // An end at under half the estimate is a one-off until it repeats.
        _ = try signInWeb()
        service.ageSignInForTesting(web, by: 2_000)
        try check(try refuseWeb()["duration"] as? Double == 29_700)
        _ = try signInWeb()
        service.ageSignInForTesting(web, by: 5_000)
        let repeated = try refuseWeb()
        try check(repeated["duration"] as? Double == 4_500 && repeated["durationSource"] as? String == "learned")
        // The SSO sessions were not touched by any of this.
        let afterConsoleTiming = try request("aws.catalog")
        try check(signIn(afterConsoleTiming, "team")["duration"] as? Double == signIn(webSignedIn, "team")["duration"] as? Double && signIn(afterConsoleTiming, "team")["durationSource"] as? String == signIn(webSignedIn, "team")["durationSource"] as? String)
        try check(signIn(afterConsoleTiming, "team")["signedInAt"] as? Double == signIn(webSignedIn, "team")["signedInAt"] as? Double && signIn(afterConsoleTiming, "team")["state"] as? String == "signedIn")
        try check(signIn(afterConsoleTiming, "empty")["duration"] as? Double == 7200 && signIn(afterConsoleTiming, "empty")["durationSource"] as? String == "custom")
        _ = try request("aws.session.configure", ["ssoSessionId": web])
        let webAgain = try signInWeb()
        try check(webAgain["duration"] as? Double == 43_200 && webAgain["durationSource"] as? String == "default" && (try secretFree(try request("aws.catalog"))) && (try text()) == original)

        // A sign-in that AWS CLI could still renew after its estimated end
        // has outlived the estimate, which grows in whole 15 minute steps.
        func writeTime(_ url: URL) -> Double { ((try? files.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0 }
        func grown(_ start: Double, _ evidence: Double) -> Double { (floor((evidence - start) / 900) + 1) * 900 }
        service.ageSignInForTesting(web, by: 50_000)
        let outlivedWeb = signIn(try request("aws.catalog"), "web")
        let agedWebStart = outlivedWeb["signedInAt"] as? Double ?? 0
        try check(abs(agedWebStart - ((webAgain["signedInAt"] as? Double ?? 0) - 50_000)) < 0.01 && outlivedWeb["state"] as? String == "signedIn" && outlivedWeb["endedAt"] == nil)
        try check(outlivedWeb["duration"] as? Double == grown(agedWebStart, writeTime(loginCache)) && outlivedWeb["duration"] as? Double == 50_400 && outlivedWeb["durationSource"] as? String == "learned")
        try check(outlivedWeb["expectedEnd"] as? Double == agedWebStart + 50_400 && agedWebStart + 50_400 > Date().timeIntervalSince1970)
        // A length the user chose is never replaced: the sign-in simply
        // stays signed in past it.
        let outlivedCustom = signIn(try request("aws.session.configure", ["ssoSessionId": web, "duration": 7200]), "web")
        try check(outlivedCustom["duration"] as? Double == 7200 && outlivedCustom["durationSource"] as? String == "custom" && outlivedCustom["state"] as? String == "signedIn")
        try check(outlivedCustom["expectedEnd"] as? Double == agedWebStart + 7200 && signIn(try request("aws.catalog"), "web")["duration"] as? Double == 7200)
        // Back on automatic, the same evidence counts again.
        let outlivedAutomatic = signIn(try request("aws.session.configure", ["ssoSessionId": web]), "web")
        try check(outlivedAutomatic["duration"] as? Double == 50_400 && outlivedAutomatic["durationSource"] as? String == "learned")
        // Nothing is learned from a sign-in that has not passed its estimate.
        service.ageSignInForTesting(web, by: -50_000)
        let unagedWeb = signIn(try request("aws.session.configure", ["ssoSessionId": web]), "web")
        try check(unagedWeb["duration"] as? Double == 43_200 && unagedWeb["durationSource"] as? String == "default" && unagedWeb["signedInAt"] as? Double == webAgain["signedInAt"] as? Double)
        // The same for an SSO session, from its token cache. An expired
        // token proves nothing, whenever its file was written.
        let teamTimed = signIn(try request("aws.catalog"), "team")
        let teamLength = teamTimed["duration"] as? Double ?? 0, teamStarted = teamTimed["signedInAt"] as? Double ?? 0
        try check(teamLength >= 900 && teamStarted > 0 && teamTimed["durationSource"] as? String != "custom")
        try writeToken("team", url: "https://example.awsapps.com/start", expires: -60, registered: true)
        service.ageSignInForTesting(teamID, by: teamLength + 2000)
        let teamStale = signIn(try request("aws.catalog"), "team")
        try check(teamStale["duration"] as? Double == teamLength && teamStale["durationSource"] as? String == teamTimed["durationSource"] as? String && teamStale["state"] as? String == "signedIn")
        try check(abs((teamStale["signedInAt"] as? Double ?? 0) - (teamStarted - teamLength - 2000)) < 0.01)
        try writeToken("team", url: "https://example.awsapps.com/start")
        let teamOutlived = signIn(try request("aws.catalog"), "team")
        let agedTeamStart = teamStale["signedInAt"] as? Double ?? 0
        try check(teamOutlived["duration"] as? Double == grown(agedTeamStart, writeTime(cacheFile("team"))) && (teamOutlived["duration"] as? Double ?? 0) > teamLength + 1000)
        try check(teamOutlived["durationSource"] as? String == "learned" && teamOutlived["state"] as? String == "signedIn" && (teamOutlived["expectedEnd"] as? Double ?? 0) > Date().timeIntervalSince1970)
        // The longest length AWS allows bounds it.
        service.ageSignInForTesting(teamID, by: 8_000_000)
        try check(signIn(try request("aws.catalog"), "team")["duration"] as? Double == SharedAWSSessionRecord.maximumDuration)
        service.ageSignInForTesting(teamID, by: -(8_000_000 + teamLength + 2000))
        let teamRestored = signIn(try request("aws.session.configure", ["ssoSessionId": teamID]), "team")
        try check(teamRestored["duration"] as? Double == SharedAWSSessionRecord.defaultDuration && teamRestored["durationSource"] as? String == "default" && abs((teamRestored["signedInAt"] as? Double ?? 0) - teamStarted) < 0.01)

        // A session's end shows as soon as its own cache file says so,
        // without a check and without asking AWS. A token that is about to
        // expire and has nothing to renew it ends the sign-in when it does.
        func statusSignIn(_ id: String) -> [String: Any] {
            ((service.status()["catalog"] as? [String: Any])?["signIns"] as? [[String: Any]] ?? []).first { $0["id"] as? String == id } ?? [:]
        }
        func waitStatus(_ id: String, _ state: String, line: UInt = #line) throws {
            let deadline = Date().addingTimeInterval(8)
            while statusSignIn(id)["state"] as? String != state && Date() < deadline { settle(0.05) }
            try check(statusSignIn(id)["state"] as? String == state, line: line)
        }
        func portalCalls() -> Int { String(decoding: (try? Data(contentsOf: root.appendingPathComponent("portal-calls.jsonl"))) ?? Data(), as: UTF8.self).split(separator: "\n").count }
        let teamSignedInAt = teamRestored["signedInAt"] as? Double ?? 0
        try writeToken("team", url: "https://example.awsapps.com/start", expires: 2)
        try check(signIn(try request("aws.catalog"), "team")["state"] as? String == "signedIn")
        try waitStatus(teamID, "signedIn")
        let quietCalls = calls().count, quietPortal = portalCalls()
        let expiring = Date()
        try waitStatus(teamID, "signedOut")
        try check(Date().timeIntervalSince(expiring) < 6 && calls().count == quietCalls && portalCalls() == quietPortal)
        let locallyEnded = signIn(try request("aws.catalog"), "team")
        try check(locallyEnded["state"] as? String == "signedOut" && locallyEnded["signedInAt"] as? Double == teamSignedInAt)
        try check((locallyEnded["endedAt"] as? Double ?? 0) > teamSignedInAt && (locallyEnded["endedAt"] as? Double ?? .infinity) <= Date().timeIntervalSince1970)
        // Nothing about its length is learned from that.
        try check(locallyEnded["duration"] as? Double == SharedAWSSessionRecord.defaultDuration && locallyEnded["durationSource"] as? String == "default")
        // An expired token that AWS CLI can still renew is signed in. One
        // whose client registration has expired too is not.
        settle(0.05)
        try writeToken("team", url: "https://example.awsapps.com/start", expires: -60, registered: true, registration: -10)
        try check(signIn(try request("aws.catalog"), "team")["state"] as? String == "signedOut")
        // Signing in again in a terminal is noticed from the same file.
        settle(0.05)
        try writeToken("team", url: "https://example.awsapps.com/start")
        let teamBack = signIn(try waitFor { signIn($0, "team")["state"] as? String == "signedIn" && state($0, alpha) == "ready" }, "team")
        try check(abs((teamBack["signedInAt"] as? Double ?? 0) - writeTime(cacheFile("team"))) < 0.01 && teamBack["endedAt"] == nil)
        try waitStatus(teamID, "signedIn")
        // A sign-in without profiles ends and comes back the same way.
        let emptyBefore = signIn(try request("aws.catalog"), "empty")
        try writeToken("empty", url: "https://empty.awsapps.com/start", expires: -60, region: "us-west-2")
        let emptyEnded = signIn(try request("aws.catalog"), "empty")
        try check(emptyEnded["state"] as? String == "signedOut" && (emptyBefore["signedInAt"] == nil || emptyEnded["endedAt"] != nil))
        settle(0.05)
        try writeToken("empty", url: "https://empty.awsapps.com/start", region: "us-west-2")
        let emptyBack = signIn(try request("aws.catalog"), "empty")
        try check(emptyBack["state"] as? String == "signedIn" && emptyBack["endedAt"] == nil)
        try check(emptyBefore["signedInAt"] == nil || abs((emptyBack["signedInAt"] as? Double ?? 0) - writeTime(cacheFile("empty"))) < 0.01)
        // A console sign-in: expired credentials and nothing to renew them.
        let loginBefore = try Data(contentsOf: loginCache)
        var loginFields = (try JSONSerialization.jsonObject(with: loginBefore) as? [String: Any]) ?? [:]
        var loginAccess = loginFields["accessToken"] as? [String: Any] ?? [:]
        loginAccess["expiresAt"] = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60))
        loginFields["accessToken"] = loginAccess
        try JSONSerialization.data(withJSONObject: loginFields).write(to: loginCache)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: loginCache.path)
        try check(signIn(try request("aws.catalog"), "web")["state"] as? String == "signedIn")
        loginFields["refreshToken"] = nil
        try JSONSerialization.data(withJSONObject: loginFields).write(to: loginCache)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: loginCache.path)
        let webLocallyEnded = signIn(try request("aws.catalog"), "web")
        try check(webLocallyEnded["state"] as? String == "signedOut" && webLocallyEnded["endedAt"] != nil && webLocallyEnded["durationSource"] as? String == "default")
        try waitStatus(web, "signedOut")
        settle(0.05)
        try loginBefore.write(to: loginCache)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: loginCache.path)
        let webBack = signIn(try waitFor { signIn($0, "web")["state"] as? String == "signedIn" && state($0, web) == "ready" }, "web")
        try check(webBack["endedAt"] == nil && abs((webBack["signedInAt"] as? Double ?? 0) - writeTime(loginCache)) < 0.01)
        _ = try signInWeb()

        // Accounts and roles of a sign-in, from a loopback stand-in for the
        // access portal that accepts only the fixture's cached token.
        let portalScript = root.appendingPathComponent("portal.py")
        let portalProgram = """
        import sys,json,http.server,urllib.parse
        from pathlib import Path
        root=Path(sys.argv[1])
        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self,*arguments): pass
            def reply(self,code,value):
                body=json.dumps(value).encode()
                self.send_response(code); self.send_header('Content-Type','application/json'); self.send_header('Content-Length',str(len(body))); self.end_headers(); self.wfile.write(body)
            def do_POST(self):
                try: body=json.loads(self.rfile.read(int(self.headers.get('Content-Length','0'))))
                except Exception: body={}
                known=body.get('refreshToken')=='tdb-test-refresh-token' and body.get('clientId')=='tdb-test-client' and body.get('clientSecret')=='tdb-test-client-secret'
                with (root/'portal-calls.jsonl').open('a') as output:
                    output.write(json.dumps({'path':self.path,'grant':body.get('grantType'),'known':known,'fields':sorted(body.keys())})+'\\n')
                if self.path!='/token' or body.get('grantType')!='refresh_token': return self.reply(400,{'error':'invalid_request'})
                if not known: return self.reply(400,{'error':'invalid_grant','error_description':'synthetic refusal'})
                self.reply(200,{'accessToken':'tdb-test-sso-token','expiresIn':3600,'refreshToken':'tdb-test-refresh-token','tokenType':'Bearer'})
            def do_GET(self):
                url=urllib.parse.urlparse(self.path); query=dict(urllib.parse.parse_qsl(url.query))
                authorized=self.headers.get('x-amz-sso_bearer_token')=='tdb-test-sso-token'
                with (root/'portal-calls.jsonl').open('a') as output:
                    output.write(json.dumps({'path':url.path,'query':query,'authorized':authorized,'cookie':self.headers.get('Cookie') is not None})+'\\n')
                if not authorized: return self.reply(401,{'message':'Session token not found or invalid'})
                if url.path=='/assignment/accounts':
                    if 'next_token' not in query: return self.reply(200,{'accountList':[{'accountId':'222222222222','accountName':'Staging','emailAddress':'staging@example.invalid'}],'nextToken':'page two+more'})
                    if query['next_token']!='page two+more': return self.reply(400,{})
                    return self.reply(200,{'accountList':[{'accountId':'123456789012','accountName':'Development','emailAddress':'development@example.invalid'}]})
                if url.path=='/assignment/roles':
                    if (root/'throttle-roles').exists() and query.get('account_id')=='222222222222':
                        self.send_response(429); self.send_header('Retry-After','0'); self.send_header('Content-Length','0'); self.end_headers(); return
                    roles={'123456789012':['ReadOnly','Developer'],'222222222222':['Audit']}.get(query.get('account_id'),[])
                    return self.reply(200,{'roleList':[{'roleName':role,'accountId':query.get('account_id')} for role in roles]})
                self.reply(404,{})
        server=http.server.ThreadingHTTPServer(('127.0.0.1',0),Handler)
        (root/'portal-port').write_text(str(server.server_address[1]))
        server.serve_forever()
        """
        try Data(portalProgram.utf8).write(to: portalScript)
        let portal = Process()
        portal.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        portal.arguments = [portalScript.path, root.path]
        portal.standardOutput = FileHandle.nullDevice; portal.standardError = FileHandle.nullDevice
        try portal.run()
        defer { if portal.isRunning { portal.terminate() } }
        try check(try waitForFile(root.appendingPathComponent("portal-port")))
        let endpoint = root.appendingPathComponent("aws-fixture/portal-endpoint")
        // Without the fixture's endpoint file there is nowhere to ask.
        try check(try request("aws.sso.directory", ["id": teamID])["code"] as? String == "signInRequired")
        try Data(("http://127.0.0.1:" + (try String(contentsOf: root.appendingPathComponent("portal-port"), encoding: .utf8))).utf8).write(to: endpoint)
        let directory = try request("aws.sso.directory", ["id": teamID])
        let expectedAccounts: [[String: Any]] = [
            ["accountId": "123456789012", "accountName": "Development", "email": "development@example.invalid", "roles": ["Developer", "ReadOnly"], "rolesIncomplete": false],
            ["accountId": "222222222222", "accountName": "Staging", "email": "staging@example.invalid", "roles": ["Audit"], "rolesIncomplete": false]]
        try check(NSArray(array: directory["accounts"] as? [[String: Any]] ?? []).isEqual(to: expectedAccounts))
        try check(NSArray(array: directory["existing"] as? [[String: Any]] ?? []).isEqual(to: [["accountId": "123456789012", "roleName": "ReadOnly", "profileName": "alpha"]]))
        try check(directory["truncated"] as? Bool == false && directory["error"] == nil && Set(directory.keys) == ["accounts", "existing", "truncated"])
        try check(try secretFree(directory))
        let portalCalls = String(decoding: try Data(contentsOf: root.appendingPathComponent("portal-calls.jsonl")), as: UTF8.self).split(separator: "\n")
            .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        try check(portalCalls.count == 4 && portalCalls.allSatisfy { $0["authorized"] as? Bool == true && $0["cookie"] as? Bool == false })
        try check(portalCalls.allSatisfy { ($0["query"] as? [String: String])?["max_result"] == "100" })
        try check(!String(decoding: try Data(contentsOf: root.appendingPathComponent("portal-calls.jsonl")), as: UTF8.self).contains("tdb-test"))
        // A legacy sign-in lists through its own cached token and reports
        // its own profiles as already added.
        let legacyListing = try request("aws.sso.directory", ["id": legacyID])
        try check((legacyListing["accounts"] as? [[String: Any]])?.count == 2)
        try check(NSArray(array: legacyListing["existing"] as? [[String: Any]] ?? []).isEqual(to: [["accountId": "123456789012", "roleName": "Legacy", "profileName": "legacy"]]))
        try check(try request("aws.sso.directory", ["id": String(repeating: "0", count: 64)])["error"] != nil)
        try check(try request("aws.sso.directory", ["id": "team"])["error"] != nil)
        // AWS throttling one account's roles leaves the rest of the list,
        // with that account marked.
        try Data().write(to: root.appendingPathComponent("throttle-roles"))
        let throttledListing = try request("aws.sso.directory", ["id": teamID])
        try files.removeItem(at: root.appendingPathComponent("throttle-roles"))
        var throttledAccounts = expectedAccounts
        throttledAccounts[1]["roles"] = [String](); throttledAccounts[1]["rolesIncomplete"] = true
        try check(throttledListing["error"] == nil && throttledListing["truncated"] as? Bool == true)
        try check(NSArray(array: throttledListing["accounts"] as? [[String: Any]] ?? []).isEqual(to: throttledAccounts))
        // An expired access token is renewed with the session's refresh
        // token, as AWS CLI would, even though the fixture's AWS CLI holds
        // usable role credentials and would never refresh it. A signed-in
        // user is not sent back to the browser.
        func portalLog() -> [[String: Any]] {
            String(decoding: (try? Data(contentsOf: root.appendingPathComponent("portal-calls.jsonl"))) ?? Data(), as: UTF8.self).split(separator: "\n")
                .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        }
        try writeToken("team", url: "https://example.awsapps.com/start", expires: -60, access: "tdb-test-expired-token", registered: true)
        let exportsBeforeListing = calls().count
        let renewedListing = try request("aws.sso.directory", ["id": teamID])
        try check(renewedListing["error"] == nil && NSArray(array: renewedListing["accounts"] as? [[String: Any]] ?? []).isEqual(to: expectedAccounts))
        try check(calls().count == exportsBeforeListing && (try secretFree(renewedListing)))
        let tokenCalls = portalLog().filter { $0["path"] as? String == "/token" }
        try check(tokenCalls.count == 1 && tokenCalls[0]["known"] as? Bool == true && tokenCalls[0]["fields"] as? [String] == ["clientId", "clientSecret", "grantType", "refreshToken"])
        let renewedCache = (try JSONSerialization.jsonObject(with: Data(contentsOf: cacheFile("team"))) as? [String: Any]) ?? [:]
        try check(renewedCache["accessToken"] as? String == "tdb-test-sso-token" && renewedCache["clientId"] as? String == "tdb-test-client" && renewedCache["startUrl"] as? String == "https://example.awsapps.com/start")
        try check((ISO8601DateFormatter().date(from: renewedCache["expiresAt"] as? String ?? "")?.timeIntervalSinceNow ?? 0) > 3000)
        try check((try files.attributesOfItem(atPath: cacheFile("team").path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try check(signIn(try request("aws.catalog"), "team")["state"] as? String == "signedIn")
        // A sign-in with no profiles yet is renewed the same way.
        try writeToken("empty", url: "https://empty.awsapps.com/start", expires: -60, access: "tdb-test-expired-token", region: "us-west-2", registered: true)
        let emptyListing = try request("aws.sso.directory", ["id": emptyID])
        try check((emptyListing["accounts"] as? [[String: Any]])?.count == 2 && (emptyListing["existing"] as? [[String: Any]])?.isEmpty == true)
        // AWS refusing the refresh token means the session is over. Without
        // a client registration there is nothing to renew with.
        try writeToken("empty", url: "https://empty.awsapps.com/start", expires: -60, access: "tdb-test-expired-token", refresh: "tdb-test-refresh-revoked", region: "us-west-2", registered: true)
        try check(try request("aws.sso.directory", ["id": emptyID])["code"] as? String == "signInRequired")
        try check(portalLog().filter { $0["path"] as? String == "/token" }.last?["known"] as? Bool == false)
        let tokenCallsBefore = portalLog().count
        try writeToken("empty", url: "https://empty.awsapps.com/start", expires: -60, access: "tdb-test-expired-token", region: "us-west-2")
        try check(try request("aws.sso.directory", ["id": emptyID])["code"] as? String == "signInRequired" && portalLog().count == tokenCallsBefore)
        try check(!String(decoding: try Data(contentsOf: root.appendingPathComponent("portal-calls.jsonl")), as: UTF8.self).contains("tdb-test"))
        // A token the portal refuses also asks for a sign-in.
        try writeToken("empty", url: "https://empty.awsapps.com/start", access: "tdb-test-sso-token-revoked", region: "us-west-2")
        let refusedListing = try request("aws.sso.directory", ["id": emptyID])
        try check(refusedListing["code"] as? String == "signInRequired" && refusedListing["accounts"] == nil && (try secretFree(refusedListing)))
        // No portal reachable is a connection problem, not a sign-in problem.
        portal.terminate(); portal.waitUntilExit()
        let unreachable = try request("aws.sso.directory", ["id": teamID])
        try check(unreachable["code"] as? String == "network" && unreachable["error"] as? String == "AWS could not be reached. Check your connection and try again.")
        try files.removeItem(at: endpoint)
        try check(try text() == original)

        // Adding a sign-in. A pasted portal URL is tidied, never trusted.
        let saved = try request("aws.signIn.save", ["name": " fresh ", "startURL": "https://fresh.awsapps.com/start#/", "region": "EU-West-1 "])
        let freshID = saved["signInId"] as? String ?? ""
        let fresh = signIn(saved, "fresh")
        try check(saved["error"] == nil && freshID.count == 64 && fresh["id"] as? String == freshID && titles(saved) == ["empty", "fresh", "legacy.awsapps.com", "team", "web"])
        try check(fresh["startURL"] as? String == "https://fresh.awsapps.com/start" && fresh["region"] as? String == "eu-west-1" && fresh["state"] as? String == "signedOut")
        try check(same(fresh["start"], ["ssoSession": "fresh"]) && (fresh["profileIds"] as? [String])?.isEmpty == true)
        let withFresh = original + "\n[sso-session fresh]\nsso_start_url = https://fresh.awsapps.com/start\nsso_region = eu-west-1\nsso_registration_scopes = sso:account:access\n"
        try check(try text() == withFresh)
        for (payload, expected) in [(["name": "fresh", "startURL": "https://other.awsapps.com/start", "region": "us-east-1"], "already exists"),
                                    (["name": "insecure", "startURL": "http://fresh.awsapps.com/start", "region": "us-east-1"], "https://"),
                                    (["name": "bad]name", "startURL": "https://fresh.awsapps.com/start", "region": "us-east-1"], "square brackets"),
                                    (["name": "region", "startURL": "https://fresh.awsapps.com/start", "region": "not a region"], "Region"),
                                    (["name": "inject", "startURL": "https://fresh.awsapps.com/start\ncredential_process = /tmp/x", "region": "us-east-1"], "https://"),
                                    (["name": "partial", "region": "us-east-1"], "Enter a name")] as [([String: Any], String)] {
            try check((try request("aws.signIn.save", payload)["error"] as? String)?.contains(expected) == true)
        }
        try check(try text() == withFresh)

        // Adding profiles from chosen accounts and roles. Each is checked
        // once, because its sign-in is signed in, and none is shared.
        let added = try request("aws.profile.add", ["signInId": teamID, "profiles": [
            ["name": "team-dev", "accountId": "123456789012", "roleName": "Developer", "region": "US-East-2"],
            ["name": "staging audit", "accountId": "222222222222", "roleName": "Audit"]]])
        let addedIDs = profileIDs(added)
        guard let teamDev = addedIDs["team-dev"], let staging = addedIDs["staging audit"] else { throw PeerFailure("The synthetic AWS profiles were not added.") }
        try check(added["error"] == nil && signIn(added, "team")["profileIds"] as? [String] == [alpha, teamDev, staging].sorted())
        let withProfiles = withFresh + "\n[profile team-dev]\nsso_session = team\nsso_account_id = 123456789012\nsso_role_name = Developer\nregion = us-east-2\n" +
            "\n[profile staging audit]\nsso_session = team\nsso_account_id = 222222222222\nsso_role_name = Audit\n"
        try check(try text() == withProfiles)
        let addedChecked = try waitFor { state($0, teamDev) == "ready" && state($0, staging) == "ready" }
        try check((addedChecked["sources"] as? [String])?.isEmpty == true && (addedChecked["accounts"] as? [[String: Any]])?.isEmpty == true)
        try check(exports("team-dev") == 1 && exports("staging audit") == 1)
        // A legacy sign-in gets profiles written its own way.
        let legacyAdded = try request("aws.profile.add", ["signInId": legacyID, "profiles": [["name": "legacy-two", "accountId": "333333333333", "roleName": "Reader"]]])
        try check(legacyAdded["error"] == nil && (signIn(legacyAdded, "legacy.awsapps.com")["profileIds"] as? [String])?.count == 2)
        try check(try text().hasSuffix("\n[profile legacy-two]\nsso_start_url = https://legacy.awsapps.com/start\nsso_region = us-east-1\nsso_account_id = 333333333333\nsso_role_name = Reader\n"))
        let withLegacyTwo = try text()
        for (payload, expected) in [(["signInId": teamID, "profiles": [["name": "alpha", "accountId": "123456789012", "roleName": "Other"]]], "already exists"),
                                    (["signInId": teamID, "profiles": [["name": "static-fixture", "accountId": "123456789012", "roleName": "Other"]]], "already exists"),
                                    (["signInId": teamID, "profiles": [["name": "short", "accountId": "1234", "roleName": "Other"]]], "12 digit"),
                                    (["signInId": teamID, "profiles": [["name": "role", "accountId": "123456789012", "roleName": "Other\ncredential_process = /tmp/x"]]], "role name"),
                                    (["signInId": teamID, "profiles": [["name": "twice", "accountId": "123456789012", "roleName": "A"], ["name": "twice", "accountId": "123456789012", "roleName": "B"]]], "own name"),
                                    (["signInId": teamID, "profiles": [[String: Any]]()], "at least one"),
                                    (["signInId": web, "profiles": [["name": "console-member", "accountId": "123456789012", "roleName": "Other"]]], "SSO sign-in"),
                                    (["signInId": String(repeating: "0", count: 64), "profiles": [["name": "orphan", "accountId": "123456789012", "roleName": "Other"]]], "SSO sign-in")] as [([String: Any], String)] {
            try check((try request("aws.profile.add", payload)["error"] as? String)?.contains(expected) == true)
        }
        try check(try text() == withLegacyTwo)

        // Editing a profile. A rename or a Region change keeps what the
        // profile is; a different account or role makes it another profile.
        let renamed = try request("aws.profile.update", ["profileId": teamDev, "name": "team-dev", "changes": ["name": "team developer", "region": "us-west-1"]])
        try check(renamed["error"] == nil && profileIDs(renamed)["team developer"] == teamDev && profileIDs(renamed)["team-dev"] == nil)
        try check(try text().contains("\n[profile team developer]\nsso_session = team\nsso_account_id = 123456789012\nsso_role_name = Developer\nregion = us-west-1\n"))
        try check((try request("aws.profile.update", ["profileId": teamDev, "name": "team-dev", "changes": ["region": "us-east-1"]])["error"] as? String)?.contains("changed in your AWS configuration") == true)
        try check((try request("aws.profile.update", ["profileId": teamDev, "name": "team developer", "changes": ["name": "alpha"]])["error"] as? String)?.contains("already exists") == true)
        try check(try request("aws.profile.update", ["profileId": teamDev, "name": "team developer", "changes": ["credential_process": "/tmp/x"]])["error"] != nil)
        try check(try request("aws.profile.update", ["profileId": teamDev, "name": "team developer", "changes": ["region": 7]])["error"] != nil)
        try check((try request("aws.profile.update", ["profileId": web, "name": "web", "changes": ["accountId": "111111111111"]])["error"] as? String)?.contains("console sign-in") == true)
        let webRenamed = try request("aws.profile.update", ["profileId": web, "name": "web", "changes": ["name": "web console", "region": "eu-west-1"]])
        try check(profileIDs(webRenamed)["web console"] == web && signIn(webRenamed, "web console")["state"] as? String == "signedIn")
        // Automatic checks never keep the user from signing in. They leave a
        // job free, and when the user's own checks have taken the rest, a
        // sign-in takes the place of an automatic check, which runs later.
        let exportDelay = root.appendingPathComponent("export-delay")
        // Checks that earlier steps set off finish first.
        var quietSince = Date(), quietCount = calls().count
        let quietDeadline = Date().addingTimeInterval(10)
        while Date().timeIntervalSince(quietSince) < 1 && Date() < quietDeadline {
            settle(0.05)
            if calls().count != quietCount { quietCount = calls().count; quietSince = Date() }
        }
        try Data("3".utf8).write(to: exportDelay)
        let callsBeforePass = calls().count
        let passStarted = Date().timeIntervalSince1970
        service.runAccessCheckPass(now: passStarted + 2 * SharedAWSService.accessRecheckInterval)
        let passDeadline = Date().addingTimeInterval(5)
        while calls().count < callsBeforePass + 2 && Date() < passDeadline { settle(0.02) }
        settle(0.2)
        // Two automatic checks at a time, however many are waiting.
        let automatic = calls().dropFirst(callsBeforePass).compactMap { $0["profile"] as? String }
        try check(automatic.count == 2 && Set(automatic).count == 2)
        let busy = try request("aws.catalog")
        let idle = profileIDs(busy).filter { !automatic.contains($0.key) && ["team developer", "staging audit", "legacy", "legacy-two", "alpha"].contains($0.key) }.sorted { $0.key < $1.key }
        try check(idle.count >= 2)
        for (_, id) in idle.prefix(2) { try check(try request("aws.check", ["profileId": id, "manual": true])["accepted"] as? Bool == true) }
        // Every job is now taken. A third manual check has to wait, but a
        // sign-in does not.
        if idle.count > 2 { try check(try request("aws.check", ["profileId": idle[2].value, "manual": true])["error"] != nil) }
        let preempting = try request("aws.signIn.start", ["ssoSession": "empty"])
        try check(preempting["error"] == nil && preempting["accepted"] as? Bool == true)
        _ = try waitFor { $0["signInAttempt"] as? String == "" && signIn($0, "empty")["state"] as? String == "signedIn" }
        try files.removeItem(at: exportDelay)
        try? files.removeItem(at: root.appendingPathComponent("export-started"))
        // The check that made room is run again, with the rest of the queue.
        func exportsSincePass(_ name: String) -> Int { calls().dropFirst(callsBeforePass).filter { $0["operation"] as? String == "configure" && $0["profile"] as? String == name }.count }
        let caughtUp = try waitFor { catalog in
            automatic.reduce(0) { $0 + exportsSincePass($1) } >= 3 && (automatic + idle.prefix(2).map(\.key)).allSatisfy { name in
                profileIDs(catalog)[name].map { state(catalog, $0) == "ready" && (checkedAt(catalog, $0) ?? 0) >= passStarted } == true
            }
        }
        try check(automatic.contains { exportsSincePass($0) >= 2 } && (caughtUp["sources"] as? [String])?.isEmpty == true)

        // Sharing follows a rename, and stops before the profile comes to
        // mean a different role.
        try check(try request("aws.source.enable", ["profileId": alpha])["error"] == nil)
        let shared = try waitFor { state($0, alpha) == "ready" && ($0["accounts"] as? [[String: Any]])?.count == 1 }
        try check(shared["sources"] as? [String] == [alpha] && same(signIn(shared, "team")["start"], ["ssoSession": "team"]))
        let sourceRenamed = try request("aws.profile.update", ["profileId": alpha, "name": "alpha", "changes": ["name": "alpha main"]])
        try check(sourceRenamed["error"] == nil && sourceRenamed["sources"] as? [String] == [alpha] && profileIDs(sourceRenamed)["alpha main"] == alpha)
        let stillShared = try waitFor { state($0, alpha) == "ready" && ($0["accounts"] as? [[String: Any]])?.first?["available"] as? Bool == true }
        try check(stillShared["sources"] as? [String] == [alpha])
        // Signing in again through a profile that already shares renews what
        // it shares, whether or not the request asks to start sharing. A
        // profile that does not share is never enrolled by it.
        func sharedExpiry(_ catalog: [String: Any]) -> Double { (catalog["accounts"] as? [[String: Any]])?.first?["expires"] as? Double ?? 0 }
        let exportsBeforeSignIn = exports("alpha main")
        try check(try request("aws.signIn.start", ["profileId": alpha, "enroll": false])["accepted"] as? Bool == true)
        let renewedShare = try waitFor { $0["signInProfile"] as? String == "" && exports("alpha main") > exportsBeforeSignIn && state($0, alpha) == "ready" && ($0["accounts"] as? [[String: Any]])?.first?["available"] as? Bool == true }
        try check(renewedShare["sources"] as? [String] == [alpha] && sharedExpiry(renewedShare) >= sharedExpiry(stillShared) && sharedExpiry(renewedShare) > Date().timeIntervalSince1970)
        let exportsBeforeOther = exports("alpha main")
        try check(try request("aws.signIn.start", ["profileId": teamDev, "enroll": false])["accepted"] as? Bool == true)
        let otherSignedIn = try waitFor { $0["signInProfile"] as? String == "" && exports("alpha main") > exportsBeforeOther && state($0, alpha) == "ready" && state($0, teamDev) == "ready" }
        try check(otherSignedIn["sources"] as? [String] == [alpha] && (otherSignedIn["accounts"] as? [[String: Any]])?.count == 1)

        // An edit that cannot be made leaves sharing exactly as it was. It
        // is checked before sharing is stopped, not after.
        func stillSharing(line: UInt = #line) throws {
            let catalog = try request("aws.catalog")
            try check(catalog["sources"] as? [String] == [alpha] && (catalog["accounts"] as? [[String: Any]])?.count == 1 && profileIDs(catalog)["alpha main"] == alpha, line: line)
            try check((catalog["accounts"] as? [[String: Any]])?.first?["available"] as? Bool == true && state(catalog, alpha) == "ready", line: line)
        }
        let beforeRefusedEdits = try text()
        let nameTaken = try request("aws.profile.update", ["profileId": alpha, "name": "alpha main", "changes": ["name": "legacy", "roleName": "Operator"]])
        try check((nameTaken["error"] as? String)?.contains("already exists") == true)
        try stillSharing()
        let sessionTaken = try request("aws.signIn.save", ["id": teamID, "name": "empty", "startURL": "https://elsewhere.awsapps.com/start", "region": "us-east-1"])
        try check((sessionTaken["error"] as? String)?.contains("already exists") == true)
        try stillSharing()
        // A sign-in that another section of the file still uses is not deleted.
        try Data((beforeRefusedEdits + "\n[default]\nsso_session = team\nsso_account_id = 123456789012\nsso_role_name = Shadowed\n\n[profile default]\nregion = us-east-1\n").utf8).write(to: config)
        let stillUsed = try request("aws.signIn.delete", ["id": teamID, "deleteProfiles": true])
        try check((stillUsed["error"] as? String)?.contains("still uses this sign-in") == true)
        try Data(beforeRefusedEdits.utf8).write(to: config)
        try stillSharing()
        // When the write itself fails after sharing stopped, sharing starts again.
        service.failConfigWritesForTesting(true)
        let unwritten = try request("aws.profile.update", ["profileId": alpha, "name": "alpha main", "changes": ["roleName": "Operator"]])
        let unwrittenDelete = try request("aws.profile.delete", ["profileId": alpha, "name": "alpha main"])
        let unwrittenSave = try request("aws.signIn.save", ["id": teamID, "name": "team", "startURL": "https://elsewhere.awsapps.com/start", "region": "us-east-1"])
        service.failConfigWritesForTesting(false)
        try check(unwritten["error"] != nil && unwrittenDelete["error"] != nil && unwrittenSave["error"] != nil && (try text()) == beforeRefusedEdits)
        let restoredShare = try waitFor { state($0, alpha) == "ready" && ($0["accounts"] as? [[String: Any]])?.first?["available"] as? Bool == true }
        try check(restoredShare["sources"] as? [String] == [alpha] && (try secretFree(restoredShare)))
        try stillSharing()
        let repointed = try request("aws.profile.update", ["profileId": alpha, "name": "alpha main", "changes": ["roleName": "Operator"]])
        let operatorID = profileIDs(repointed)["alpha main"] ?? ""
        try check(repointed["error"] == nil && operatorID.count == 64 && operatorID != alpha)
        try check((repointed["sources"] as? [String])?.isEmpty == true && (repointed["accounts"] as? [[String: Any]])?.isEmpty == true)
        let repointedChecked = try waitFor { state($0, operatorID) == "ready" }
        try check((repointedChecked["sources"] as? [String])?.isEmpty == true && state(repointedChecked, alpha) == nil)
        try check(try text().hasPrefix(untouched + "[profile alpha main]\nsso_session = team\nsso_account_id = 123456789012\nsso_role_name = Operator\nregion = us-east-1\n\n[profile legacy]\n"))

        // Deleting a profile. A shared one stops sharing first.
        try check(try request("aws.source.enable", ["profileId": staging])["error"] == nil)
        _ = try waitFor { state($0, staging) == "ready" && ($0["accounts"] as? [[String: Any]])?.count == 1 }
        try check((try request("aws.profile.delete", ["profileId": teamDev, "name": "staging audit"])["error"] as? String)?.contains("changed in your AWS configuration") == true)
        let deleted = try request("aws.profile.delete", ["profileId": staging, "name": "staging audit"])
        try check(deleted["error"] == nil && profileIDs(deleted)["staging audit"] == nil && (deleted["sources"] as? [String])?.isEmpty == true && (deleted["accounts"] as? [[String: Any]])?.isEmpty == true)
        try check(!(try text()).contains("staging audit") && state(deleted, staging) == nil)
        try check(try request("aws.profile.delete", ["profileId": staging, "name": "staging audit"])["error"] != nil)
        try check(try request("aws.profile.delete", ["profileId": staging, "name": "static-fixture"])["error"] != nil)
        try check(try text().hasPrefix(untouched))

        // Editing a sign-in. A rename keeps it signed in and keeps what was
        // learned about its length; its profiles follow.
        let teamBefore = signIn(try request("aws.catalog"), "team")
        let teamRenamed = try request("aws.signIn.save", ["id": teamID, "name": "team renamed", "startURL": "https://example.awsapps.com/start", "region": "us-east-1"])
        let renamedID = teamRenamed["signInId"] as? String ?? ""
        let renamedEntry = signIn(teamRenamed, "team renamed")
        try check(teamRenamed["error"] == nil && renamedID.count == 64 && renamedID != teamID && renamedEntry["id"] as? String == renamedID && signIn(teamRenamed, "team").isEmpty)
        try check(renamedEntry["state"] as? String == "signedIn" && renamedEntry["signedInAt"] as? Double == teamBefore["signedInAt"] as? Double && teamBefore["signedInAt"] != nil)
        try check(renamedEntry["profileIds"] as? [String] == [operatorID, teamDev].sorted() && same(renamedEntry["start"], ["ssoSession": "team renamed"]))
        try check(try text().contains("[sso-session team renamed]\nsso_start_url = https://example.awsapps.com/start\nsso_region = us-east-1\n") && !(try text()).contains("sso_session = team\n"))
        try check(files.fileExists(atPath: cacheFile("team renamed").path) && !files.fileExists(atPath: cacheFile("team").path))
        // A legacy sign-in becomes a named one in place.
        let converted = try request("aws.signIn.save", ["id": legacyID, "name": "legacy named", "startURL": "https://legacy.awsapps.com/start", "region": "us-east-1"])
        let convertedEntry = signIn(converted, "legacy named")
        try check(converted["error"] == nil && convertedEntry["id"] as? String == converted["signInId"] as? String && (convertedEntry["profileIds"] as? [String])?.contains(legacy) == true)
        try check(same(convertedEntry["start"], ["ssoSession": "legacy named"]) && !(try text()).contains("sso_start_url = https://legacy.awsapps.com/start\nsso_region = us-east-1\nsso_account_id"))
        try check(profileIDs(converted)["legacy"] == legacy && profileIDs(converted)["legacy-two"] != nil)
        // Pointing a sign-in at another portal makes its profiles different
        // profiles, so it is signed out and nothing stale is reported.
        let moved = try request("aws.signIn.save", ["id": freshID, "name": "fresh", "startURL": "https://moved.awsapps.com/start", "region": "us-east-2"])
        try check(moved["error"] == nil && moved["signInId"] as? String != freshID && signIn(moved, "fresh")["startURL"] as? String == "https://moved.awsapps.com/start")
        try check((try request("aws.signIn.save", ["id": freshID, "name": "fresh", "startURL": "https://moved.awsapps.com/start", "region": "us-east-2"])["error"] as? String)?.contains("no longer in your AWS configuration") == true)
        try check((try request("aws.signIn.save", ["id": renamedID, "name": "empty", "startURL": "https://example.awsapps.com/start", "region": "us-east-1"])["error"] as? String)?.contains("already exists") == true)
        try check(try request("aws.signIn.save", ["id": web, "name": "web-session", "startURL": "https://example.awsapps.com/start", "region": "us-east-1"])["error"] != nil)
        try check(try text().hasPrefix(untouched))
        // A signed-in sign-in pointed at another Region or portal is signed
        // out: the old session is not a session there. What the last sign-in
        // said is not left standing either.
        try check(try request("aws.signIn.start", ["ssoSession": "fresh"])["accepted"] as? Bool == true)
        let freshSignedIn = try waitFor { $0["signInAttempt"] as? String == "" && signIn($0, "fresh")["state"] as? String == "signedIn" }
        try check((freshSignedIn["phase"] as? String)?.hasPrefix("SSO session signed in.") == true && freshSignedIn["phaseNeedsAttention"] as? Bool == false)
        try check((try request("aws.catalog")["phase"] as? String)?.hasPrefix("SSO session signed in.") == true)
        let regionChanged = try request("aws.signIn.save", ["id": moved["signInId"] as? String ?? "", "name": "fresh", "startURL": "https://moved.awsapps.com/start", "region": "us-west-1"])
        try check(regionChanged["error"] == nil && signIn(regionChanged, "fresh")["state"] as? String == "signedOut" && signIn(regionChanged, "fresh")["region"] as? String == "us-west-1")
        try check(regionChanged["phase"] as? String == "" && regionChanged["phaseNeedsAttention"] as? Bool == false)
        try check(signIn(regionChanged, "fresh")["signedInAt"] == nil && regionChanged["phase"] as? String == "" && files.fileExists(atPath: cacheFile("fresh").path))
        try check(same(signIn(regionChanged, "fresh")["start"], ["ssoSession": "fresh"]))
        try check(try request("aws.signIn.start", ["ssoSession": "fresh"])["accepted"] as? Bool == true)
        let beforeFreshAgain = Date().timeIntervalSince1970
        let freshAgain = try waitFor { $0["signInAttempt"] as? String == "" && signIn($0, "fresh")["state"] as? String == "signedIn" }
        try check((freshAgain["phase"] as? String)?.hasPrefix("SSO session signed in.") == true)
        // Signing in after the change is a new session with a start and an
        // estimated end, although the old token file was still there.
        func timedFromNow(_ entry: [String: Any], since: Double, line: UInt = #line) throws {
            let start = entry["signedInAt"] as? Double ?? 0
            try check(start >= since && start <= Date().timeIntervalSince1970 && entry["endedAt"] == nil, line: line)
            try check(entry["expectedEnd"] as? Double == start + (entry["duration"] as? Double ?? -1) && entry["duration"] as? Double == SharedAWSSessionRecord.defaultDuration, line: line)
        }
        try timedFromNow(signIn(freshAgain, "fresh"), since: beforeFreshAgain)
        var statusFresh: [String: Any] = [:]
        let statusFreshDeadline = Date().addingTimeInterval(5)
        while statusFresh["expectedEnd"] == nil && Date() < statusFreshDeadline {
            statusFresh = ((service.status()["catalog"] as? [String: Any])?["signIns"] as? [[String: Any]] ?? []).first { $0["name"] as? String == "fresh" } ?? [:]
            if statusFresh["expectedEnd"] == nil { settle(0.05) }
        }
        try check(statusFresh["expectedEnd"] as? Double == signIn(freshAgain, "fresh")["expectedEnd"] as? Double && statusFresh["state"] as? String == "signedIn")
        // Signing in again during that session reuses it: the start stays.
        try check(try request("aws.signIn.start", ["ssoSession": "fresh"])["accepted"] as? Bool == true)
        let freshReused = try waitFor { $0["signInAttempt"] as? String == "" && signIn($0, "fresh")["state"] as? String == "signedIn" }
        try check(signIn(freshReused, "fresh")["signedInAt"] as? Double == signIn(freshAgain, "fresh")["signedInAt"] as? Double)
        // A rename keeps the session and its start.
        let freshRenamed = try request("aws.signIn.save", ["id": regionChanged["signInId"] as? String ?? "", "name": "fresh renamed", "startURL": "https://moved.awsapps.com/start", "region": "us-west-1"])
        try check(freshRenamed["error"] == nil && signIn(freshRenamed, "fresh renamed")["state"] as? String == "signedIn" && signIn(freshRenamed, "fresh renamed")["signedInAt"] as? Double == signIn(freshAgain, "fresh")["signedInAt"] as? Double)
        let freshNamedBack = try request("aws.signIn.save", ["id": freshRenamed["signInId"] as? String ?? "", "name": "fresh", "startURL": "https://moved.awsapps.com/start", "region": "us-west-1"])
        try check(freshNamedBack["signInId"] as? String == regionChanged["signInId"] as? String && signIn(freshNamedBack, "fresh")["signedInAt"] as? Double == signIn(freshAgain, "fresh")["signedInAt"] as? Double)
        // A reply to an edit carries the rebuilt status, and the service's
        // own write does not make that status stale again afterwards.
        try check(service.status()["state"] as? String == "ready")
        service.watchStatusForTesting()
        try check(service.status()["state"] as? String == "ready" && ((service.status()["catalog"] as? [String: Any])?["signIns"] as? [[String: Any]] ?? []).contains { $0["name"] as? String == "fresh" })
        // A sign-in whose estimated end has passed, with nothing yet saying
        // that it ended, may or may not still be alive. Signing in from there
        // times the session from now. The token that sign-in wrote does not
        // say the session before outlived its estimate, so the length stays.
        func signInPastEstimate(_ title: String, line: UInt = #line) throws -> (before: [String: Any], after: [String: Any]) {
            let entry = signIn(try request("aws.catalog"), title)
            let key = entry["id"] as? String ?? "", length = entry["duration"] as? Double ?? 0
            try check(length >= 900 && entry["state"] as? String == "signedIn" && entry["signedInAt"] != nil, line: line)
            // The token was last written before the estimated end.
            try files.setAttributes([.modificationDate: Date().addingTimeInterval(-2000)], ofItemAtPath: cacheFile(title).path)
            service.ageSignInForTesting(key, by: length + 1000 - (Date().timeIntervalSince1970 - (entry["signedInAt"] as? Double ?? 0)))
            let passed = signIn(try request("aws.catalog"), title)
            try check(passed["state"] as? String == "signedIn" && passed["endedAt"] == nil && (passed["expectedEnd"] as? Double ?? .infinity) < Date().timeIntervalSince1970, line: line)
            try check(passed["duration"] as? Double == length && passed["durationSource"] as? String == entry["durationSource"] as? String, line: line)
            settle(0.05)
            let since = Date().timeIntervalSince1970
            try check(try request("aws.signIn.start", ["ssoSession": title])["accepted"] as? Bool == true, line: line)
            let done = try waitFor { $0["signInAttempt"] as? String == "" && (signIn($0, title)["signedInAt"] as? Double ?? 0) >= since }
            let after = signIn(done, title), start = after["signedInAt"] as? Double ?? 0
            try check(after["state"] as? String == "signedIn" && start >= since && start <= Date().timeIntervalSince1970 && after["endedAt"] == nil, line: line)
            try check(after["duration"] as? Double == length && after["durationSource"] as? String == entry["durationSource"] as? String && after["expectedEnd"] as? Double == start + length, line: line)
            // Later status rebuilds see the new token and still learn nothing.
            let again = signIn(try request("aws.catalog"), title)
            try check(again["duration"] as? Double == length && again["durationSource"] as? String == entry["durationSource"] as? String && again["signedInAt"] as? Double == start, line: line)
            return (passed, after)
        }
        let pastDefault = try signInPastEstimate("fresh")
        try check(pastDefault.after["duration"] as? Double == SharedAWSSessionRecord.defaultDuration && pastDefault.after["durationSource"] as? String == "default")
        // The same from a length that was learned earlier.
        let freshKey = pastDefault.after["id"] as? String ?? ""
        service.ageSignInForTesting(freshKey, by: SharedAWSSessionRecord.defaultDuration + 1000)
        let freshLearned = signIn(try request("aws.catalog"), "fresh")
        try check(freshLearned["durationSource"] as? String == "learned" && freshLearned["duration"] as? Double == SharedAWSSessionRecord.defaultDuration + 1800)
        let pastLearned = try signInPastEstimate("fresh")
        try check(pastLearned.after["duration"] as? Double == SharedAWSSessionRecord.defaultDuration + 1800 && pastLearned.after["durationSource"] as? String == "learned")
        try check(signIn(try request("aws.session.configure", ["ssoSessionId": freshKey]), "fresh")["durationSource"] as? String == "default")
        // A sign-in first seen already signed in has no known start. Signing
        // in through TerminalDB gives it one, timed from then.
        let unknownSaved = try request("aws.signIn.save", ["name": "seen late", "startURL": "https://late.awsapps.com/start", "region": "us-east-1"])
        try writeToken("seen late", url: "https://late.awsapps.com/start")
        let seenLate = signIn(try request("aws.catalog"), "seen late")
        try check(unknownSaved["error"] == nil && seenLate["state"] as? String == "signedIn" && seenLate["signedInAt"] == nil && seenLate["expectedEnd"] == nil)
        settle(0.05)
        let beforeLate = Date().timeIntervalSince1970
        try check(try request("aws.signIn.start", ["ssoSession": "seen late"])["accepted"] as? Bool == true)
        try timedFromNow(signIn(try waitFor { $0["signInAttempt"] as? String == "" && signIn($0, "seen late")["signedInAt"] != nil }, "seen late"), since: beforeLate)
        // An expired token that could not be renewed was not a session to reuse.
        let lateStart = signIn(try request("aws.catalog"), "seen late")["signedInAt"] as? Double ?? 0
        try writeToken("seen late", url: "https://late.awsapps.com/start", expires: -60)
        settle(0.05)
        try check(try request("aws.signIn.start", ["ssoSession": "seen late"])["accepted"] as? Bool == true)
        let lateAgain = signIn(try waitFor { $0["signInAttempt"] as? String == "" && signIn($0, "seen late")["state"] as? String == "signedIn" }, "seen late")
        try check((lateAgain["signedInAt"] as? Double ?? 0) > lateStart && lateAgain["endedAt"] == nil)
        // A sign-in that fails says what is kept only when something is.
        // This one has no profiles and nothing cached.
        try Data("1".utf8).write(to: root.appendingPathComponent("signin-fail"))
        try check(try request("aws.signIn.start", ["ssoSession": "seen late"])["accepted"] as? Bool == true)
        let lateFailed = try waitFor { $0["signInAttempt"] as? String == "" && ($0["phase"] as? String)?.contains("did not finish") == true }
        try check(lateFailed["phase"] as? String == "AWS sign-in did not finish. Try Sign In again.")
        // The service says that this sentence is a problem. No window
        // has to read its words. The cached status says the same.
        try check(lateFailed["phaseNeedsAttention"] as? Bool == true)
        var statusPhase: [String: Any] = [:]
        let statusPhaseDeadline = Date().addingTimeInterval(5)
        while statusPhase["phaseNeedsAttention"] as? Bool != true && Date() < statusPhaseDeadline {
            statusPhase = service.status()["catalog"] as? [String: Any] ?? [:]
            if statusPhase["phaseNeedsAttention"] as? Bool != true { settle(0.05) }
        }
        try check(statusPhase["phaseNeedsAttention"] as? Bool == true && statusPhase["phase"] as? String == lateFailed["phase"] as? String)
        try check(signIn(lateFailed, "seen late")["signedInAt"] as? Double == lateAgain["signedInAt"] as? Double)
        // A profile with access already issued keeps it, and is told so.
        let holder = profileIDs(lateFailed).first { state(lateFailed, $0.value) == "ready" && $0.key != "web console" }
        try check(holder != nil)
        try check(try request("aws.signIn.start", ["profileId": holder?.value ?? "", "enroll": false])["accepted"] as? Bool == true)
        let holderFailed = try waitFor { $0["signInAttempt"] as? String == "" && ($0["phase"] as? String)?.contains("did not finish") == true && $0["phase"] as? String != lateFailed["phase"] as? String }
        try check(holderFailed["phase"] as? String == "AWS sign-in did not finish. Try Sign In again. Existing cached profile access is kept until it expires.")
        try check(holderFailed["phaseNeedsAttention"] as? Bool == true)
        try files.removeItem(at: root.appendingPathComponent("signin-fail"))
        try check(try request("aws.signIn.delete", ["id": unknownSaved["signInId"] as? String ?? ""])["error"] == nil)
        let urlChanged = try request("aws.signIn.save", ["id": regionChanged["signInId"] as? String ?? "", "name": "fresh", "startURL": "https://moved-again.awsapps.com/start", "region": "us-west-1"])
        try check(urlChanged["error"] == nil && signIn(urlChanged, "fresh")["state"] as? String == "signedOut")
        // The sentence about a sign-in goes when that sign-in ends.
        try check(try request("aws.signIn.start", ["ssoSession": "fresh"])["accepted"] as? Bool == true)
        _ = try waitFor { $0["signInAttempt"] as? String == "" && signIn($0, "fresh")["state"] as? String == "signedIn" && ($0["phase"] as? String)?.hasPrefix("SSO session signed in.") == true }
        try writeToken("fresh", url: "https://moved-again.awsapps.com/start", expires: -60, region: "us-west-1")
        let freshEnded = try request("aws.catalog")
        try check(signIn(freshEnded, "fresh")["state"] as? String == "signedOut" && freshEnded["phase"] as? String == "")
        try check(try text().hasPrefix(untouched))

        // A new console-login profile. The browser sign-in happens against a
        // private file; the profile reaches the configuration only afterwards.
        let beforeConsole = try text()
        try Data().write(to: delay)
        let consoleStart = try request("aws.console.add", ["name": " console new ", "region": "US-East-2"])
        try check(consoleStart["accepted"] as? Bool == true && consoleStart["profileName"] as? String == "console new" && UUID(uuidString: consoleStart["signInAttempt"] as? String ?? "") != nil)
        try check(try waitForFile(started))
        let consoleDuring = try request("aws.catalog")
        let pending = consoleDuring["pendingSignIn"] as? [String: Any] ?? [:]
        try check(pending["kind"] as? String == "console" && pending["name"] as? String == "console new" && pending["attempt"] as? String == consoleStart["signInAttempt"] as? String)
        // Waiting on the browser is progress, not a problem.
        try check((consoleDuring["phase"] as? String)?.hasPrefix("Complete AWS sign-in in your browser") == true && consoleDuring["phaseNeedsAttention"] as? Bool == false)
        try check(pending["id"] as? String == consoleDuring["signInProfile"] as? String && (pending["id"] as? String)?.count == 64 && pending.count == 4)
        try check(try text() == beforeConsole && profileIDs(consoleDuring)["console new"] == nil && (try pendingFiles()).count == 1)
        // It is listed with the other sign-ins while the browser is open, so
        // every window can show it. There is no profile yet, nothing to
        // start, and nothing to edit.
        func pendingEntries(_ catalog: [String: Any]) -> [[String: Any]] { signIns(catalog).filter { ($0["profileIds"] as? [String])?.isEmpty == true && $0["kind"] as? String == "console" } }
        let pendingEntry = signIn(consoleDuring, "console new")
        let expectedPending: [String: Any] = ["id": pending["id"] as? String ?? "", "kind": "console", "name": "console new", "detail": "", "startURL": "", "region": "",
                                              "profileIds": [String](), "state": "signingIn", "endIsEstimate": true, "duration": 43_200.0, "durationSource": "default",
                                              "canRestart": false, "canConfigure": false, "editable": false, "start": [String: Any]()]
        try check(NSDictionary(dictionary: pendingEntry).isEqual(to: expectedPending) && pendingEntries(consoleDuring).count == 1)
        try check(signIns(consoleDuring).filter { $0["id"] as? String == pending["id"] as? String }.count == 1)
        var statusPending: [String: Any] = [:]
        let statusPendingDeadline = Date().addingTimeInterval(5)
        while statusPending.isEmpty && Date() < statusPendingDeadline {
            statusPending = ((service.status()["catalog"] as? [String: Any])?["signIns"] as? [[String: Any]] ?? []).first { $0["id"] as? String == pending["id"] as? String } ?? [:]
            if statusPending.isEmpty { settle(0.05) }
        }
        try check(NSDictionary(dictionary: statusPending).isEqual(to: expectedPending))
        try check((try request("aws.console.add", ["name": "second", "region": "us-east-1"])["error"] as? String)?.contains("Complete or cancel") == true)
        let consoleAdded = try waitFor { profileIDs($0)["console new"] != nil }
        try files.removeItem(at: delay); try files.removeItem(at: started)
        let consoleID = profileIDs(consoleAdded)["console new"] ?? ""
        try check(try text() == beforeConsole + "\n[profile console new]\nlogin_session = arn:aws:iam::123456789012:user/synthetic-console\nregion = us-east-2\n")
        try check(consoleAdded["pendingSignIn"] == nil && consoleAdded["signInProfile"] as? String == "" && (try pendingFiles()).isEmpty)
        // Signed in, the entry is the profile's own. The pending one is gone.
        try check(pendingEntries(consoleAdded).isEmpty && signIns(consoleAdded).filter { $0["name"] as? String == "console new" }.count == 1)
        try check(!signIns(consoleAdded).contains { $0["id"] as? String == pending["id"] as? String && $0["state"] as? String == "signingIn" })
        let consoleEntry = signIn(consoleAdded, "console new")
        try check(consoleEntry["id"] as? String == consoleID && consoleEntry["kind"] as? String == "console" && consoleEntry["state"] as? String == "signedIn" && consoleEntry["detail"] as? String == "synthetic-console")
        try check(abs((consoleEntry["signedInAt"] as? Double ?? 0) - Date().timeIntervalSince1970) < 30 && consoleEntry["expectedEnd"] as? Double == (consoleEntry["signedInAt"] as? Double ?? 0) + 43_200 && consoleEntry["endIsEstimate"] as? Bool == true)
        try check(consoleEntry["canConfigure"] as? Bool == true && consoleEntry["duration"] as? Double == 43_200 && consoleEntry["durationSource"] as? String == "default")
        let consoleChecked = try waitFor { state($0, consoleID) == "ready" }
        try check((consoleChecked["sources"] as? [String])?.isEmpty == true && (try secretFree(consoleChecked)))
        let consoleCall = calls().last { $0["operation"] as? String == "login" && $0["profile"] as? String == "console new" }
        try check(consoleCall?["config"] as? String == "[profile console new]\nregion = us-east-2\n")
        // Cancelled or failed, a console sign-in leaves nothing behind.
        let afterConsole = try text()
        try Data().write(to: delay)
        let cancelled = try request("aws.console.add", ["name": "console cancelled", "region": "us-east-1"])
        try check(try waitForFile(started))
        let signInsBeforeCancel = signIns(try request("aws.catalog"))
        try check(signInsBeforeCancel.contains { $0["name"] as? String == "console cancelled" && $0["state"] as? String == "signingIn" } && signInsBeforeCancel.count == signIns(consoleAdded).count + 1)
        let cancelReply = try request("aws.signIn.cancel", ["signInAttempt": cancelled["signInAttempt"] as? String ?? ""])
        try check(pendingEntries(try request("aws.catalog")).isEmpty)
        try check(cancelReply["accepted"] as? Bool == true)
        try files.removeItem(at: delay); try files.removeItem(at: started)
        settle(1.2)
        let afterCancel = try request("aws.catalog")
        try check(afterCancel["pendingSignIn"] == nil && afterCancel["signInProfile"] as? String == "" && profileIDs(afterCancel)["console cancelled"] == nil)
        try check(pendingEntries(afterCancel).isEmpty && titles(afterCancel) == titles(consoleAdded))
        // The note about the cancelled sign-in does not outlive the next action.
        try check(afterCancel["phase"] as? String == "AWS sign-in cancelled." && afterCancel["phaseNeedsAttention"] as? Bool == false)
        try check(try request("aws.session.configure", ["ssoSessionId": consoleID])["phase"] as? String == "")
        try check(try request("aws.catalog")["phase"] as? String == "")
        try check(try text() == afterConsole && (try pendingFiles()).isEmpty)
        try Data("1".utf8).write(to: root.appendingPathComponent("signin-fail"))
        try check(try request("aws.console.add", ["name": "console failed", "region": "us-east-1"])["accepted"] as? Bool == true)
        let afterFailure = try waitFor { $0["signInProfile"] as? String == "" }
        try check(afterFailure["phase"] as? String == "AWS sign-in did not finish. Try Sign In again." && afterFailure["phaseNeedsAttention"] as? Bool == true)
        try check(afterFailure["pendingSignIn"] == nil && pendingEntries(afterFailure).isEmpty && titles(afterFailure) == titles(consoleAdded))
        try files.removeItem(at: root.appendingPathComponent("signin-fail"))
        try check(try text() == afterConsole && (try pendingFiles()).isEmpty && profileIDs(try request("aws.catalog"))["console failed"] == nil)
        for (payload, expected) in [(["name": "console new", "region": "us-east-1"], "already exists"), (["name": "alpha main", "region": "us-east-1"], "already exists"),
                                    (["name": "static-fixture", "region": "us-east-1"], "already exists"), (["name": "bad]name", "region": "us-east-1"], "square brackets"),
                                    (["name": "no region", "region": ""], "Region"), (["name": "no region"], "Enter a profile name")] as [([String: Any], String)] {
            try check((try request("aws.console.add", payload)["error"] as? String)?.contains(expected) == true)
        }
        try check(try text() == afterConsole && (try pendingFiles()).isEmpty)
        // Deleting a console-login profile removes its sign-in entry.
        let consoleDeleted = try request("aws.profile.delete", ["profileId": consoleID, "name": "console new"])
        try check(consoleDeleted["error"] == nil && signIn(consoleDeleted, "console new").isEmpty && (try text()) == beforeConsole)

        // Removing a sign-in. Its profiles go only when asked, and a shared
        // profile stops sharing first.
        try check(try request("aws.source.enable", ["profileId": teamDev])["error"] == nil)
        _ = try waitFor { state($0, teamDev) == "ready" && ($0["accounts"] as? [[String: Any]])?.count == 1 }
        let refusedDelete = try request("aws.signIn.delete", ["id": renamedID])
        try check((refusedDelete["error"] as? String)?.contains("still has 2 profiles") == true && (try text()) == beforeConsole)
        try check(try request("aws.signIn.delete", ["id": renamedID, "deleteProfiles": "yes"])["error"] != nil)
        try check(try request("aws.signIn.delete", ["id": web])["error"] != nil)
        let teamDeleted = try request("aws.signIn.delete", ["id": renamedID, "deleteProfiles": true])
        try check(teamDeleted["error"] == nil && signIn(teamDeleted, "team renamed").isEmpty && profileIDs(teamDeleted)["alpha main"] == nil && profileIDs(teamDeleted)["team developer"] == nil)
        try check((teamDeleted["sources"] as? [String])?.isEmpty == true && (teamDeleted["accounts"] as? [[String: Any]])?.isEmpty == true && state(teamDeleted, teamDev) == nil)
        try check(!(try text()).contains("team renamed") && !(try text()).contains("alpha main") && !(try text()).contains("team developer"))
        let freshDeleted = try request("aws.signIn.delete", ["id": signIn(try request("aws.catalog"), "fresh")["id"] as? String ?? ""])
        try check(freshDeleted["error"] == nil && titles(freshDeleted) == ["empty", "legacy named", "web console"])
        try check((try request("aws.signIn.delete", ["id": renamedID, "deleteProfiles": true])["error"] as? String)?.contains("no longer in your AWS configuration") == true)
        // Everything TerminalDB did not add is still exactly as written.
        try check(try text() == untouched +
            "[profile legacy]\nsso_account_id = 123456789012\nsso_role_name = Legacy\nsso_session = legacy named\n\n" +
            "[profile web console]\nlogin_session = arn:aws:iam::123456789012:user/synthetic-web\nregion = eu-west-1\n\n" +
            "[sso-session empty]\nsso_start_url = https://empty.awsapps.com/start\nsso_region = us-west-2\n\n" +
            "[profile legacy-two]\nsso_account_id = 333333333333\nsso_role_name = Reader\nsso_session = legacy named\n\n" +
            "[sso-session legacy named]\nsso_start_url = https://legacy.awsapps.com/start\nsso_region = us-east-1\nsso_registration_scopes = sso:account:access\n")

        // A linked configuration, as dotfile managers make. Everything
        // works through the link, and the link stays a link.
        let beforeLink = try text()
        let titlesBeforeLink = titles(try request("aws.catalog"))
        let dotfiles = root.appendingPathComponent("dotfiles")
        try files.createDirectory(at: dotfiles, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let realConfig = dotfiles.appendingPathComponent("aws-config")
        try files.moveItem(at: config, to: realConfig)
        try files.createSymbolicLink(at: config, withDestinationURL: realConfig)
        func linked() -> Bool { (try? files.destinationOfSymbolicLink(atPath: config.path)) == realConfig.path }
        func statusCatalog() -> [String: Any] { service.status()["state"] as? String == "ready" ? service.status()["catalog"] as? [String: Any] ?? [:] : [:] }
        func waitWritable(_ expected: Bool, line: UInt = #line) throws {
            service.watchStatusForTesting()
            let deadline = Date().addingTimeInterval(8)
            while statusCatalog()["configWritable"] as? Bool != expected && Date() < deadline { settle(0.05) }
            try check(statusCatalog()["configWritable"] as? Bool == expected, line: line)
        }
        let throughLink = try request("aws.catalog")
        try check(throughLink["error"] == nil && throughLink["configWritable"] as? Bool == true && throughLink["configIssue"] as? String == "" && titles(throughLink) == titlesBeforeLink)
        try check(linked() && profileIDs(throughLink)["legacy"] == legacy)
        try waitWritable(true)
        let linkedSaved = try request("aws.signIn.save", ["name": "linked", "startURL": "https://linked.awsapps.com/start", "region": "us-east-1"])
        try check(linkedSaved["error"] == nil && linked() && (try String(contentsOf: realConfig, encoding: .utf8)) == beforeLink + "\n[sso-session linked]\nsso_start_url = https://linked.awsapps.com/start\nsso_region = us-east-1\nsso_registration_scopes = sso:account:access\n")
        try check(try files.contentsOfDirectory(atPath: dotfiles.path) == ["aws-config"])
        try check(try request("aws.signIn.start", ["ssoSession": "linked"])["accepted"] as? Bool == true)
        _ = try waitFor { $0["signInAttempt"] as? String == "" && signIn($0, "linked")["state"] as? String == "signedIn" }
        try check(try request("aws.check", ["profileId": legacy, "manual": true])["accepted"] as? Bool == true)
        _ = try waitFor { state($0, legacy) == "ready" && (checkedAt($0, legacy) ?? 0) > Date().timeIntervalSince1970 - 5 }
        // A change to the file the link leads to reaches the status too.
        try waitWritable(true)
        try Data((try String(contentsOf: realConfig, encoding: .utf8) + "\n[sso-session added outside]\nsso_start_url = https://outside.awsapps.com/start\nsso_region = us-east-1\n").utf8).write(to: realConfig)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: realConfig.path)
        service.watchStatusForTesting()
        let outsideDeadline = Date().addingTimeInterval(8)
        while !(statusCatalog()["signIns"] as? [[String: Any]] ?? []).contains(where: { $0["name"] as? String == "added outside" }) && Date() < outsideDeadline { settle(0.05) }
        try check((statusCatalog()["signIns"] as? [[String: Any]] ?? []).contains { $0["name"] as? String == "added outside" })
        // When the file it leads to cannot be replaced safely, reading and
        // signing in still work. The catalog and the status every window
        // reads say why editing is off, and no edit is attempted.
        let linkedBytes = try Data(contentsOf: realConfig)
        for (mode, reason) in [(0o500, "read-only"), (0o770, "not yours alone")] {
            try files.setAttributes([.posixPermissions: mode], ofItemAtPath: dotfiles.path)
            let guarded = try request("aws.catalog")
            let guardedIssue = guarded["configIssue"] as? String ?? ""
            try check(guarded["error"] == nil && guarded["configWritable"] as? Bool == false && guardedIssue.contains(reason) && !guardedIssue.contains(root.path))
            try check(titles(guarded).contains("linked") && signIns(guarded).allSatisfy { $0["editable"] as? Bool == false } && profileIDs(guarded)["legacy"] == legacy)
            try waitWritable(false)
            try check(statusCatalog()["configIssue"] as? String == guardedIssue)
            try check(try request("aws.signIn.save", ["name": "blocked", "startURL": "https://blocked.awsapps.com/start", "region": "us-east-1"])["error"] as? String == guardedIssue)
            try check(try request("aws.signIn.start", ["ssoSession": "linked"])["accepted"] as? Bool == true)
            _ = try waitFor { $0["signInAttempt"] as? String == "" && signIn($0, "linked")["state"] as? String == "signedIn" }
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dotfiles.path)
            try check(try Data(contentsOf: realConfig) == linkedBytes && linked())
            try waitWritable(true)
        }
        // A link to nothing is an empty configuration that cannot be edited.
        try files.moveItem(at: realConfig, to: dotfiles.appendingPathComponent("moved-away"))
        let dangling = try request("aws.catalog")
        try check(dangling["error"] == nil && dangling["configWritable"] as? Bool == false && (dangling["configIssue"] as? String)?.contains("does not exist") == true && linked())
        try check(try request("aws.signIn.save", ["name": "blocked", "startURL": "https://blocked.awsapps.com/start", "region": "us-east-1"])["error"] as? String == dangling["configIssue"] as? String)
        try check(!files.fileExists(atPath: realConfig.path))
        try files.moveItem(at: dotfiles.appendingPathComponent("moved-away"), to: realConfig)
        for name in ["linked", "added outside"] {
            let id = signIn(try request("aws.catalog"), name)["id"] as? String ?? ""
            try check(try request("aws.signIn.delete", ["id": id])["error"] == nil)
        }
        try check(linked() && (try String(contentsOf: realConfig, encoding: .utf8)).hasPrefix(beforeLink) && !(try String(contentsOf: realConfig, encoding: .utf8)).contains("linked"))
        try files.removeItem(at: config)
        try Data(beforeLink.utf8).write(to: config)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        try waitWritable(true)

        // A configuration that cannot be saved is reported, and every edit
        // is refused with the same explanation.
        let beforeReadOnly = try text()
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.appendingPathComponent("aws-fixture").path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appendingPathComponent("aws-fixture").path) }
        let readOnly = try request("aws.catalog")
        let issue = readOnly["configIssue"] as? String ?? ""
        try check(readOnly["configWritable"] as? Bool == false && issue.contains("read-only") && signIns(readOnly).allSatisfy { $0["editable"] as? Bool == false })
        try check(titles(readOnly) == ["empty", "legacy named", "web console"])
        for (operation, payload) in [("aws.signIn.save", ["name": "blocked", "startURL": "https://blocked.awsapps.com/start", "region": "us-east-1"]),
                                     ("aws.signIn.delete", ["id": emptyID]), ("aws.console.add", ["name": "blocked", "region": "us-east-1"]),
                                     ("aws.profile.add", ["signInId": emptyID, "profiles": [["name": "blocked", "accountId": "123456789012", "roleName": "Other"]]]),
                                     ("aws.profile.update", ["profileId": legacy, "name": "legacy", "changes": ["region": "us-east-1"]]),
                                     ("aws.profile.delete", ["profileId": legacy, "name": "legacy"])] as [(String, [String: Any])] {
            try check(try request(operation, payload)["error"] as? String == issue)
        }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appendingPathComponent("aws-fixture").path)
        try check(try text() == beforeReadOnly && (try request("aws.catalog")["configWritable"] as? Bool) == true)
        // Deleting the last sign-in without profiles leaves the rest alone.
        let emptyDeleted = try request("aws.signIn.delete", ["id": emptyID])
        try check(emptyDeleted["error"] == nil && titles(emptyDeleted) == ["legacy named", "web console"] && !(try text()).contains("[sso-session empty]"))
        try check(try secretFree(emptyDeleted))
        return count
    }
}
